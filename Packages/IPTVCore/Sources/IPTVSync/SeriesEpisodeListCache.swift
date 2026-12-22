import Foundation
import SwiftData
import IPTVModels
import IPTVProviders

/// Eine gespeicherte Folgenliste samt Zeitpunkt, an dem sie vom Anbieter kam.
public struct StoredSeriesEpisodeList: Sendable, Equatable {
    public let info: XtreamSeriesInfo
    public let fetchedAt: Date
}

/// Treffer von `episodeImage`: die Serie, in deren Liste die Folge steht, und ihr Bild, falls der
/// Anbieter eines liefert (B-857).
public struct StoredEpisodeImage: Sendable, Equatable {
    public let seriesID: String
    public let imageURL: String?

    public init(seriesID: String, imageURL: String?) {
        self.seriesID = seriesID
        self.imageURL = imageURL
    }
}

/// Alles, was „Weiterschauen" zu einer gespeicherten Folge braucht — **in einem Durchgang gelesen** (eine
/// Dekodierung der Liste): die Serie, das Anbieterbild, Staffel- und Folgennummer und die TMDB-Kennung **des
/// Anbieters** aus der gespeicherten Serienzeile (B-902 PR 5b). Alle Felder gehören zur selben Anbieterfolge.
public struct StoredEpisodeHit: Sendable, Equatable {
    public let seriesID: String
    public let imageURL: String?
    public let seasonNumber: Int?
    public let episodeNumber: Int?
    public let providerTMDBID: Int?

    public init(
        seriesID: String, imageURL: String?, seasonNumber: Int?, episodeNumber: Int?, providerTMDBID: Int?
    ) {
        self.seriesID = seriesID
        self.imageURL = imageURL
        self.seasonNumber = seasonNumber
        self.episodeNumber = episodeNumber
        self.providerTMDBID = providerTMDBID
    }
}

/// Lese- und Schreibzugang zu `CachedSeriesEpisodeList` (B-823). `@ModelActor` wie
/// `ProviderDetailCache`; geschrieben wird nur bei Erfolg und über die Quellen-Schreibgrenze des
/// Repositories.
@ModelActor
public actor SeriesEpisodeListCache {
    /// Nutzerentscheid 2026-10-17: Eine ältere Liste gilt als Fehltreffer.
    public static let defaultMaxAge: TimeInterval = 30 * 24 * 60 * 60

    public static func make(modelContainer: ModelContainer) -> SeriesEpisodeListCache {
        SeriesEpisodeListCache(modelContainer: modelContainer)
    }

    /// Treffer, falls vorhanden, von gleicher `payloadVersion`, lesbar und nicht älter als
    /// `maxAge`. Alles andere ist ein Fehltreffer (`nil`); die Zeile bleibt bis zum nächsten
    /// Erfolg oder zur Verdrängung stehen.
    public func cached(
        sourceID: UUID, seriesID: String,
        maxAge: TimeInterval = SeriesEpisodeListCache.defaultMaxAge, now: Date = Date()
    ) throws -> StoredSeriesEpisodeList? {
        guard let row = try readableRow(sourceID: sourceID, seriesID: seriesID, maxAge: maxAge, now: now),
              let payload = decoded(row)
        else { return nil }
        return StoredSeriesEpisodeList(info: payload.makeInfo(), fetchedAt: row.fetchedAt)
    }

    /// Sucht eine Folge in den gespeicherten Listen dieser Serien (B-857). Es gelten dieselben
    /// Regeln wie bei `cached`. `seriesIDs` kann mehrere Fassungen desselben Titels nennen, die
    /// Folgen-Kennung entscheidet dann, zu welcher die Folge gehört.
    public func episodeImage(
        episodeID: String, sourceID: UUID, seriesIDs: [String],
        maxAge: TimeInterval = SeriesEpisodeListCache.defaultMaxAge, now: Date = Date()
    ) throws -> StoredEpisodeImage? {
        for seriesID in seriesIDs {
            guard let payload = try payload(
                sourceID: sourceID, seriesID: seriesID, maxAge: maxAge, now: now
            ) else { continue }
            let episodes = payload.seasons.lazy.flatMap(\.episodes)
            guard let episode = episodes.first(where: { $0.id.map(String.init) == episodeID }) else {
                continue
            }
            return StoredEpisodeImage(seriesID: seriesID, imageURL: episode.imageURL)
        }
        return nil
    }

    /// Die Folge samt Bild, Nummern und Anbieter-Kennung aus den gespeicherten Listen — **eine** Dekodierung je Liste,
    /// dieselben Regeln wie `episodeImage` (Reihenfolge der Serien, 30 Tage, Quelle).
    public func episodeHit(
        episodeID: String, sourceID: UUID, seriesIDs: [String],
        maxAge: TimeInterval = SeriesEpisodeListCache.defaultMaxAge, now: Date = Date()
    ) throws -> StoredEpisodeHit? {
        for seriesID in seriesIDs {
            guard let payload = try payload(
                sourceID: sourceID, seriesID: seriesID, maxAge: maxAge, now: now
            ) else { continue }
            for season in payload.seasons {
                if let episode = season.episodes.first(where: { $0.id.map(String.init) == episodeID }) {
                    return StoredEpisodeHit(
                        seriesID: seriesID, imageURL: episode.imageURL, seasonNumber: episode.season ?? season.number,
                        episodeNumber: episode.episodeNum, providerTMDBID: payload.series?.providerTMDBID
                    )
                }
            }
        }
        return nil
    }

    public func store(
        _ info: XtreamSeriesInfo, sourceID: UUID, seriesID: String, fetchedAt: Date = Date(), requestedAt: Date? = nil
    ) async throws {
        let repository = ChannelCacheRepository.make(modelContainer: modelContainer)
        let written = try await repository.storeSeriesEpisodeList(
            SeriesEpisodeListPayload(info), sourceID: sourceID, seriesID: seriesID,
            fetchedAt: fetchedAt, requestedAt: requestedAt
        )
        if written { SeriesEpisodeListEpoch.bump(); await SeriesEpisodeListSignal.shared.noteStored() }
    }

    /// Womit die Serienseite den Titel zuordnet: Name, Kennung und Jahr des Anbieters aus der gespeicherten Liste, unabhängig von
    /// deren Alter (B-972) — das Werk einer Serie ändert sich nicht mit der Frische ihrer Folgen.
    public func storedSeries(sourceID: UUID, seriesID: String) -> SeriesEpisodeListPayload.Series? {
        let list = try? payload(sourceID: sourceID, seriesID: seriesID, maxAge: .greatestFiniteMagnitude, now: Date())
        return list?.series
    }

    private func payload(
        sourceID: UUID, seriesID: String, maxAge: TimeInterval, now: Date
    ) throws -> SeriesEpisodeListPayload? {
        try readableRow(sourceID: sourceID, seriesID: seriesID, maxAge: maxAge, now: now)
            .flatMap(decoded)
    }

    private func readableRow(
        sourceID: UUID, seriesID: String, maxAge: TimeInterval, now: Date
    ) throws -> CachedSeriesEpisodeList? {
        let rows = try modelContext.fetch(FetchDescriptor<CachedSeriesEpisodeList>(
            predicate: #Predicate { $0.sourceID == sourceID && $0.seriesID == seriesID }
        ))
        guard let row = rows.max(by: { $0.fetchedAt < $1.fetchedAt }),
              row.payloadVersion == CachedSeriesEpisodeList.currentPayloadVersion,
              now.timeIntervalSince(row.fetchedAt) <= maxAge
        else { return nil }
        return row
    }

    private func decoded(_ row: CachedSeriesEpisodeList) -> SeriesEpisodeListPayload? {
        try? JSONDecoder().decode(SeriesEpisodeListPayload.self, from: row.payload)
    }
}
