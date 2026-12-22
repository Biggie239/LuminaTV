import Foundation
import SwiftData

/// Lokaler Cache für TheTVDB-**Folgen**-Texte der Versionen 1.2 bis 1.4, eine Zeile je abgerufener
/// Staffel (B-822, Plan 3.7). **Seit B-902 PR 8 ohne Schreiber und Leser:** Der Typ bleibt im Schema
/// (Regel 5), den Inhalt räumt `LegacyEnrichmentPurge`; 2.0 nutzt `CachedTMDBSeason`. Die Regeln waren: nie über
/// CloudKit (Regel 3), 30 Tage, je Inhaltssprache getrennt, nur erfolgreiche Abrufe.
///
/// Die Staffel ist die Zeile, nicht die Folge (Begründung an `CachedSeasonEnrichment`): Treffer
/// heißt, die Zeile existiert, die Sprache passt und sie ist nicht abgelaufen — ob sie viele,
/// wenige oder keine Texte trägt, ist derselbe Fall.
@Model
public final class CachedSeasonTitleEnrichment {
    #Index<CachedSeasonTitleEnrichment>([\.tvdbID, \.seasonNumber])

    /// TheTVDB-Kennung der **Serie**.
    public var tvdbID: Int = 0
    public var seasonNumber: Int = 0
    /// `[SeasonEpisodePlotPayload]` als JSON; wird immer komplett gelesen und ersetzt.
    public var payload: Data = Data()
    /// Aufbau der Nutzlast. Beginnt bei 1; eine Zeile mit anderer Version gilt als abgelaufen.
    public var payloadVersion: Int = 1
    public var contentLanguageRawValue: String = ""
    public var fetchedAt: Date = Date()

    public static let currentPayloadVersion = 1

    public init(
        tvdbID: Int = 0,
        seasonNumber: Int = 0,
        payload: Data = Data(),
        contentLanguageRawValue: String = "",
        fetchedAt: Date = Date(),
        payloadVersion: Int = CachedSeasonTitleEnrichment.currentPayloadVersion
    ) {
        self.tvdbID = tvdbID
        self.seasonNumber = seasonNumber
        self.payload = payload
        self.contentLanguageRawValue = contentLanguageRawValue
        self.fetchedAt = fetchedAt
        self.payloadVersion = payloadVersion
    }
}
