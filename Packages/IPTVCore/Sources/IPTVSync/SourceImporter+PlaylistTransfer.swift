import Foundation
import IPTVProviders

/// **Der Playlist-Abruf des M3U-Imports** (B-744) — ausgelagert, weil `SourceImporter.swift` sonst
/// über die Zeilengrenze läuft. Dieselbe Aufteilung wie bei `SourceImporter+Xtream` und
/// `SourceImporter+M3UEPG`.
///
/// Die beiden Funktionen sind bewusst modulweit sichtbar statt `private`: Eine Erweiterung in
/// einer anderen Datei erreicht `private` nicht. Muster wie `fetch(_:)` im Haupttyp, das aus
/// demselben Grund keinen Zugriffsmodifikator trägt.
extension SourceImporter {
    /// **Der Playlist-Abruf: über die Hintergrund-Naht, wenn eine gesetzt ist — sonst wie bisher**
    /// (B-744).
    ///
    /// Ohne Naht ist dies buchstäblich der alte Aufruf; das ist die Zusage, an der tvOS und alle
    /// Tests hängen. Mit Naht kommt statt eines Speicherblocks eine **Datei** zurück, weil eine
    /// Hintergrund-Übertragung gar nichts anderes liefern kann.
    ///
    /// Die Fehlerübersetzung bleibt hier und nicht in der Naht: `ImportError` ist die Sprache des
    /// Importeurs, `PlaylistTransferError` die des Transports. Beide tragen ausschließlich den
    /// sanitierten Code (ADR 0002), die Übersetzung kann also nichts ausplaudern.
    func loadPlaylist(sourceID: UUID, url: URL, playlistDigest: String) async throws -> Data {
        guard let playlistTransfer else { return try await fetch(url) }

        let datei: URL
        do {
            datei = try await playlistTransfer.fetchPlaylistFile(
                sourceID: sourceID, url: url, playlistDigest: playlistDigest
            )
        } catch let fehler as PlaylistTransferError {
            switch fehler.reason {
            case .network(let code):
                throw ImportError.network(code)
            case .storageUnavailable:
                // Bandbreite bezahlt, Datei verloren — und die Ursache liegt am Gerät, nicht beim
                // Anbieter. Als Netzfehler gemeldet suchte der Nutzer an der falschen Stelle.
                throw ImportError.storageUnavailable
            }
        } catch is CancellationError {
            // Ausdrücklich vor dem allgemeinen Zweig: Sonst würde ein Abbruch als Netzwerkfehler
            // weitergereicht, und der Nutzer bekäme für sein eigenes Zutun eine Fehlermeldung —
            // derselbe Vertrag wie in `fetch` (B-612 PR 3).
            throw CancellationError()
        } catch {
            if Task.isCancelled { throw CancellationError() }
            throw ImportError.network(PlaylistTransferAssessment.failureCode(for: error))
        }

        do {
            // `.mappedIfSafe`: Eine große Playlist (Testanbieter A: ~50.000 Einträge) muss nicht zusätzlich
            // als Kopie im Speicher stehen, nur weil sie über eine Datei kam.
            return try Data(contentsOf: datei, options: .mappedIfSafe)
        } catch {
            // Die Datei liegt da, ist aber nicht lesbar — sie ist beweisbar unbrauchbar und muss
            // weg, sonst liefe jeder erneute Anlauf sofort wieder in denselben Fehler.
            await playlistTransfer.discardPlaylistFile(sourceID: sourceID)
            throw ImportError.parse(error)
        }
    }

    /// Räumt die abgelegte Playlist dieser Quelle — ohne Naht ein No-op, weil es dann gar keine
    /// Ablage gibt.
    func discardStagedPlaylist(sourceID: UUID) async {
        await playlistTransfer?.discardPlaylistFile(sourceID: sourceID)
    }
}
