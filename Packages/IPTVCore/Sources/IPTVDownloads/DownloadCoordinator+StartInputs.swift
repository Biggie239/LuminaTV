import Foundation
import IPTVModels
import IPTVSync

/// Die Eingaben eines Starts: die Quelle der Zeile und die Übersetzung eines Auflösungsfehlers in
/// den typisierten Grund an der Zeile.
///
/// Eigener Dateischnitt nach dem Muster der übrigen `DownloadCoordinator`-Erweiterungen — getrennt
/// liegt nur der Quelltext. Beides gehört zusammen, weil es dieselbe Frage aus zwei Richtungen
/// beantwortet: Was weiß dieser Start über sein Ziel, und was folgt daraus, wenn er es nicht findet.
extension DownloadCoordinator {

    /// Was die Suche nach der Quelle ergeben hat — **„gibt es nicht" und „konnte nicht nachsehen"
    /// sind zwei verschiedene Antworten.**
    enum SourceLookup {
        case found(SourceSnapshot)
        /// Die Quelle wurde gelöscht. Endgültig: Ein erneuter Versuch fände sie auch nicht.
        case missing
        /// Das Lesen selbst ist gescheitert. **Keine Aussage über die Quelle.**
        case unavailable
    }

    /// **Ein Lesefehler ist keine Antwort.**
    ///
    /// Mit `try?` wären beide Fälle dasselbe `nil` — und ein vorübergehend gescheitertes Lesen
    /// ließe den Download dauerhaft an „Quelle nicht verfügbar" scheitern, obwohl die Quelle
    /// unverändert vorhanden ist. Die Nutzerin müsste ihn von Hand erneut anstoßen, für einen
    /// Fehler, der beim nächsten Versuch verschwunden wäre.
    func source(for row: DownloadSnapshot) async -> SourceLookup {
        guard let sourceID = row.sourceID else { return .missing }
        do {
            guard let snapshot = try await sources.source(id: sourceID) else { return .missing }
            return .found(snapshot)
        } catch {
            return .unavailable
        }
    }

    /// Der Wert-Eingang für die Auflösung.
    ///
    /// `streamURL` bleibt bewusst leer: Die Zeile speichert keine Adresse (ADR 0002). Für M3U
    /// trägt stattdessen `normalizedStreamKey` die Wiedererkennung über eine frisch geladene
    /// Playlist — genau dafür liegt er an der Zeile.
    static func playableItem(for row: DownloadSnapshot) -> PlayableItem {
        PlayableItem(
            streamID: row.streamID,
            title: row.displayTitle,
            kind: row.kind,
            containerExtension: row.containerExtension,
            normalizedStreamKey: row.normalizedStreamKey,
            sourceID: row.sourceID,
            seriesTitle: row.episodeSeriesTitle
        )
    }

    /// Übersetzt einen Auflösungsfehler in den typisierten Grund an der Zeile.
    ///
    /// Der rohe Fehler wird nie weitergereicht: `URLError` trägt die gescheiterte Adresse im
    /// `userInfo`, und die kann Zugangsdaten enthalten (ADR 0002). `ResolveError` ist bereits
    /// sanitiert — mehr als seine Fälle gibt es hier deshalb nicht zu unterscheiden.
    static func failureReason(for error: any Error) -> DownloadFailureReason {
        guard let resolveError = error as? ResolveError else { return .transferFailed }
        switch resolveError {
        case .missingCredential, .invalidSource, .unsupportedKind, .channelNotFound:
            return .sourceUnavailable
        case .credentialUnavailable:
            // **Diese Zeile wird auf dem Downloadweg nicht erreicht** (B-746): `resolvedAddress`
            // fängt den Fall vorher ab und schickt die Zeile zurück in die Warteschlange, statt
            // sie scheitern zu lassen. Sie steht hier trotzdem und nicht als `default`, weil der
            // Compiler so den nächsten hinzukommenden `ResolveError`-Fall wieder erzwingt — und
            // weil ein künftiger zweiter Aufrufer sonst stillschweigend `.transferFailed`
            // bekäme. `.sourceUnavailable` ist dafür die konservative Antwort: Sie behauptet
            // nichts über die Übertragung.
            return .sourceUnavailable
        case let .network(code):
            // B-700: Dieselbe Frage wie am Transfer („lohnt ein späterer Versuch?"), deshalb
            // dieselbe Liste. Hier stand vorher eine zweite Aufzählung, der
            // `.internationalRoamingOff` fehlte — bei ausgeschaltetem Roaming beschuldigte dieser
            // Weg deshalb die Übertragung, statt den Grund zu nennen.
            //
            // Ausdrücklich NICHT `NoConnectionClassification`: Die beantwortet „ist dieses Gerät
            // offline?" und schließt einen unerreichbaren Wirt bewusst aus. Begründung an beiden
            // Typen.
            return DownloadNetworkFailureClassification.reason(for: code) ?? .transferFailed
        }
    }
}
