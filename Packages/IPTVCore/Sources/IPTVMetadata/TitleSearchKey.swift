import Foundation
import IPTVModels

/// Gemeinsamer Suchschlüssel der Anreicherung (B-433, Konsolidierung): Format-Invariante
/// an EINEM Ort — `TMDBLookup` (Schreiben beim Cachen), `CardArtworkLoader` und der App-seitige
/// `RailArtworkStore` (Lesen) MÜSSEN identisch normalisieren, sonst cachen sie aneinander vorbei.
public enum TitleSearchKey {
    /// `nil` für leere/nur-Tag-Titel (kein sinnvoller Suchbegriff).
    public static func make(title: String, mediaType: TitleMediaType, year: Int?) -> String? {
        let cleanedTitle = TitleSanitizer.cleaned(title)
        guard !cleanedTitle.isEmpty else { return nil }
        let searchYear = year ?? TitleSanitizer.yearHint(title)
        return "\(mediaType.rawValue)|\(cleanedTitle.lowercased())|\(searchYear.map(String.init) ?? "-")"
    }

    /// Das Ergebnis von `parse(_:)` — bereits bereinigter, kleingeschriebener Titel plus Jahr
    /// (`nil` für den `-`-Platzhalter „kein Jahr bekannt").
    public struct Parsed: Sendable, Equatable {
        public let mediaType: TitleMediaType
        public let cleanedTitle: String
        public let year: Int?

        public init(mediaType: TitleMediaType, cleanedTitle: String, year: Int?) {
            self.mediaType = mediaType
            self.cleanedTitle = cleanedTitle
            self.year = year
        }
    }

    /// Umkehrung von `make(title:mediaType:year:)` (B-780) — übersetzt eine gecachte
    /// `searchKey`/`alternateSearchKey`-Zeichenkette zurück in ihre Bestandteile. `nil` bei einem
    /// Format, das nicht von `make` stammen kann (unbekannte Medienart, fehlendes Trennzeichen,
    /// leerer Titel-Anteil).
    public static func parse(_ key: String) -> Parsed? {
        let parts = key.split(separator: "|", maxSplits: 2, omittingEmptySubsequences: false)
        guard parts.count == 3, let mediaType = TitleMediaType(rawValue: String(parts[0])) else {
            return nil
        }
        let cleanedTitle = String(parts[1])
        guard !cleanedTitle.isEmpty else { return nil }
        let yearPart = String(parts[2])
        return Parsed(mediaType: mediaType, cleanedTitle: cleanedTitle, year: yearPart == "-" ? nil : Int(yearPart))
    }
}
