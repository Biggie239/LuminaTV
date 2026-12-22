import Foundation
import IPTVModels

/// **Wer eine Katalogzeile bei TMDB ist — als ein Wert, aus dem alle Schlüssel abgeleitet werden.**
///
/// Vorher hieß dreierlei „searchKey": der Platten-Schlüssel in `CachedEnrichment` (S), der
/// Schlüssel im Anzeige-Speicher der App (A, seit PR #551 S plus `#tmdb<id>`) und der Memo-Schlüssel
/// im Lader (M). Alle drei waren `String` und liefen an mehreren Stellen auseinander: Der
/// Rückwärts-Index der Startseite indizierte unter S, der Rückruf meldete A, die Bühne reichte A an
/// einen Lesepfad, der S erwartete. Jeder Fund hatte dieselbe Ursache — ein Schlüssel einer Ebene
/// wanderte unbemerkt auf eine andere.
///
/// **Darum gibt es hier genau einen Ausgangspunkt.** Die Platten-Schlüssel (`searchKey`, Kennung)
/// sind lesbar, damit Paket und Tests Zeilen gezielt anlegen können; gelesen wird die Platte
/// ausschließlich über `EnrichmentStore` mit der Identität. Der Anzeige-Schlüssel ist ein eigener
/// Typ ohne String-Zugang und kann den Platten-Cache deshalb gar nicht erreichen.
public struct EnrichmentIdentity: Hashable, Sendable {
    /// Der rohe Katalogname — aus ihm entsteht `searchKey`; die Netzsuche bereinigt ihn selbst.
    public let title: String
    public let mediaType: TitleMediaType
    /// TMDB-Kennung laut Anbieter. Im `init` normalisiert: `0` und negative Werte sind
    /// Panel-Platzhalter und gelten als „keine Kennung".
    public let providerTMDBID: Int?
    /// Der Platten-Schlüssel (`TitleSearchKey.make(… year: nil)`), unter dem `CachedEnrichment`
    /// Zeilen dieses Namens führt.
    public let searchKey: String

    /// `nil` ohne brauchbaren Suchnamen (leer oder nur Tags) — solche Karten bekommen keinen
    /// Nachschlag.
    public init?(title: String, mediaType: TitleMediaType, providerTMDBID: Int? = nil) {
        guard let searchKey = TitleSearchKey.make(title: title, mediaType: mediaType, year: nil) else {
            return nil
        }
        self.init(
            title: title, mediaType: mediaType,
            providerTMDBID: providerTMDBID.flatMap { $0 > 0 ? $0 : nil }, searchKey: searchKey
        )
    }

    private init(title: String, mediaType: TitleMediaType, providerTMDBID: Int?, searchKey: String) {
        self.title = title
        self.mediaType = mediaType
        self.providerTMDBID = providerTMDBID
        self.searchKey = searchKey
    }

    /// Unter diesem Wert liegen Poster, Wertung und Szenenbild einer Karte im Anzeige-Speicher.
    /// Ohne Kennung entspricht er dem Platten-Schlüssel, mit Kennung kommt sie hinzu: Zwei
    /// gleichnamige Titel mit verschiedenen Kennungen teilen sich sonst einen Eintrag.
    public var displayKey: EnrichmentDisplayKey {
        EnrichmentDisplayKey(rawValue: providerTMDBID.map { "\(searchKey)#tmdb\($0)" } ?? searchKey)
    }

    /// Dieselbe Karte ohne Kennung — Name und Platten-Schlüssel bleiben, nur die Kennung entfällt.
    /// Gebraucht, wenn TMDB die Kennung zurückgewiesen hat: Danach gilt für Lesen und Schreiben
    /// der Name, der Anzeige-Schlüssel der ursprünglichen Identität bleibt aber der der Karte.
    public var droppingProviderID: EnrichmentIdentity {
        EnrichmentIdentity(
            title: title, mediaType: mediaType, providerTMDBID: nil, searchKey: searchKey
        )
    }

    /// Die Kennung samt Medienart — Film 603 und Serie 603 sind verschiedene Titel.
    public struct ProviderKey: Hashable, Sendable {
        public let mediaType: TitleMediaType
        public let id: Int
    }

    /// `nil` ohne Kennung. Schlüssel für Dinge, die an der Kennung hängen und nicht am Namen
    /// (zurückgewiesene Kennungen, Fehltreffer-Memo).
    public var providerKey: ProviderKey? {
        providerTMDBID.map { ProviderKey(mediaType: mediaType, id: $0) }
    }
}

/// Der Schlüssel einer Karte im Anzeige-Speicher (`RailArtworkStore`, `StagePosterStore`).
///
/// **Bewusst kein String und ohne öffentlichen Zugang zum Rohwert** — auch nicht über die
/// Debug-Ausgabe. Er ist nur über `EnrichmentIdentity.displayKey` zu bekommen und passt in keine
/// Signatur, die einen Platten-Schlüssel erwartet. Das ist die ganze Durchsetzung der Trennung:
/// Der Compiler lehnt die Verwechslung ab, die vorher still zu leeren Karten führte.
public struct EnrichmentDisplayKey: Hashable, Sendable, CustomDebugStringConvertible {
    fileprivate let rawValue: String

    fileprivate init(rawValue: String) {
        self.rawValue = rawValue
    }

    public var debugDescription: String { "EnrichmentDisplayKey" }
}
