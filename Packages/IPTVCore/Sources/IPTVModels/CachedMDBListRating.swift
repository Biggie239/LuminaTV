import Foundation
import SwiftData

/// Lokaler Zwischenspeicher der MDBList-Wertungen (B-909, Plan Abschnitt 4 und 5) — **nicht
/// verdrahtet** bis PR 3. Dieselben Regeln wie `CachedTMDBTitle`: nie über CloudKit synchronisiert
/// (Regel 3), reiner Lesecache, jederzeit neu befüllbar, am Ende von `localTypes`.
///
/// **Eine Zeile je Werk** (`tmdbID`, Medienart): Film 603 und Serie 603 sind getrennte Nummernräume.
/// Das indizierte Feld `workKey` („movie:603“) ist die Adresse der Zeile; `tmdbID` und
/// `mediaTypeRawValue` stehen nur zur Lesbarkeit daneben.
///
/// **Die Nutzlast ist versioniert:** `payload` hält die kodierten `ExternalRatings` (nur die vier
/// Wertungen, nie die ganze MDBList-Antwort), `payloadVersion` die Fassung der Kodierung. Eine
/// unbekannte Fassung oder kaputte Daten zählen beim Lesen als „nicht vorhanden“.
///
/// **`isUnknown`:** MDBList kennt den Titel nicht (`404`, kostet trotzdem einen Abruf). Dann ist
/// `payload` leer; die Zeile verhindert Wiederholungen bis zum Ablauf ihrer kürzeren Frist.
@Model
public final class CachedMDBListRating {
    #Index<CachedMDBListRating>([\.workKey], [\.fetchedAt])

    /// `"<mediaTypeRawValue>:<tmdbID>"` — siehe `workKey(tmdbID:mediaTypeRawValue:)`.
    public var workKey: String = ""
    public var tmdbID: Int = 0
    /// `"movie"` / `"tv"` (`TitleMediaType.rawValue`) — `#Predicate` kann keine Enums vergleichen.
    public var mediaTypeRawValue: String = ""
    /// Kodierte `ExternalRatings`; leer bei `isUnknown`.
    public var payload: Data?
    public var payloadVersion: Int = 0
    /// MDBList kennt den Titel nicht.
    public var isUnknown: Bool = false
    public var fetchedAt: Date = Date()

    public init(
        tmdbID: Int = 0,
        mediaTypeRawValue: String = "",
        payload: Data? = nil,
        payloadVersion: Int = 0,
        isUnknown: Bool = false,
        fetchedAt: Date = Date()
    ) {
        self.workKey = Self.workKey(tmdbID: tmdbID, mediaTypeRawValue: mediaTypeRawValue)
        self.tmdbID = tmdbID
        self.mediaTypeRawValue = mediaTypeRawValue
        self.payload = payload
        self.payloadVersion = payloadVersion
        self.isUnknown = isUnknown
        self.fetchedAt = fetchedAt
    }

    public static func workKey(tmdbID: Int, mediaTypeRawValue: String) -> String {
        "\(mediaTypeRawValue):\(tmdbID)"
    }
}
