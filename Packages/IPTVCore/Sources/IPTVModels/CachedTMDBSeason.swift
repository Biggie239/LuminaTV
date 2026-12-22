import Foundation
import SwiftData

/// Lokaler Cache für TMDB-**Folgen** einer Staffel (B-902, Plan 6.1) — **nicht verdrahtet** bis
/// PR 5. Eine Zeile je (Serie, Staffel, Inhaltssprache); nie über CloudKit (Regel 3), 30 Tage,
/// nur erfolgreiche Abrufe.
///
/// Die Staffel ist die Zeile, nicht die Folge (Begründung an `CachedSeasonEnrichment`): Treffer
/// heißt, die Zeile existiert, die Sprache passt und sie ist nicht abgelaufen — ob sie viele,
/// wenige oder keine Texte trägt, ist derselbe Fall.
///
/// Eigene, versionierte Nutzlast (`TMDBSeasonEpisodePayload`) statt einer stillen Erweiterung von
/// `SeasonEpisodePlotPayload`: Sie trägt zusätzlich das Folgenbild (F14, PR 5b), das aus demselben
/// Staffelabruf kommt.
@Model
public final class CachedTMDBSeason {
    #Index<CachedTMDBSeason>([\.tmdbID, \.seasonNumber])

    /// TMDB-Nummer der **Serie**.
    public var tmdbID: Int = 0
    public var seasonNumber: Int = 0
    /// `[TMDBSeasonEpisodePayload]` als JSON; wird immer komplett gelesen und ersetzt.
    public var payload: Data = Data()
    /// Aufbau der Nutzlast. Eine Zeile mit anderer Version gilt als abgelaufen (Neuabruf beim nächsten normalen
    /// Staffelbesuch). **Version 2 (B-902 PR 5b):** das Folgenbild (`stillURL`) ist Teil des Aufbaus; ältere Zeilen
    /// (Version 1, vor 5b geschrieben) werden damit einmalig erneuert und tragen danach ihre Bilder.
    public var payloadVersion: Int = 1
    public var contentLanguageRawValue: String = ""
    public var fetchedAt: Date = Date()

    public static let currentPayloadVersion = 2

    public init(
        tmdbID: Int = 0,
        seasonNumber: Int = 0,
        payload: Data = Data(),
        contentLanguageRawValue: String = "",
        fetchedAt: Date = Date(),
        payloadVersion: Int = CachedTMDBSeason.currentPayloadVersion
    ) {
        self.tmdbID = tmdbID
        self.seasonNumber = seasonNumber
        self.payload = payload
        self.contentLanguageRawValue = contentLanguageRawValue
        self.fetchedAt = fetchedAt
        self.payloadVersion = payloadVersion
    }
}

/// Ein Eintrag der Nutzlast von `CachedTMDBSeason`.
public struct TMDBSeasonEpisodePayload: Codable, Sendable, Equatable {
    public let episodeNumber: Int
    public let title: String?
    public let plot: String?
    /// Englischer Rückfall, nur gefüllt, wenn die Inhaltssprache Deutsch ist und TMDB dort für
    /// diese Folge keinen Titel beziehungsweise Text führt.
    public let fallbackTitle: String?
    public let fallbackPlot: String?
    /// Volle Adresse des Standbilds (`still_path`), oder `nil`.
    public let stillURL: String?

    public init(
        episodeNumber: Int, title: String? = nil, plot: String? = nil,
        fallbackTitle: String? = nil, fallbackPlot: String? = nil, stillURL: String? = nil
    ) {
        self.episodeNumber = episodeNumber
        self.title = title
        self.plot = plot
        self.fallbackTitle = fallbackTitle
        self.fallbackPlot = fallbackPlot
        self.stillURL = stillURL
    }
}
