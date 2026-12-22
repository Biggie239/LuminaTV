import Foundation
import SwiftData
import IPTVModels

/// Die aus einem gespeicherten Abgleich (`TrendingMatchRecord`) wiederhergestellten Ergebnisse,
/// je Art nach `tmdbID` — dieselbe Form, die der Abgleich selbst liefert. Titel ohne Treffer fehlen
/// (der Aufrufer liest das als `.miss`).
public struct TrendingMatchRehydration: Sendable, Equatable {
    public let movies: [Int: TrendingResolution]
    public let series: [Int: TrendingResolution]

    public init(movies: [Int: TrendingResolution], series: [Int: TrendingResolution]) {
        self.movies = movies
        self.series = series
    }
}

/// **Baut den gespeicherten Abgleich aus dem Katalog wieder auf** (B-826) — gezielte Abfragen auf
/// Kennungen statt eines Tabellen-Scans: Filme und Xtream-Serien über
/// `CachedChannelLookup.channels(…uniqueStreamIDs:…)` (Composite-Index `(sourceID, kind, streamID)`, die Generation filtert Swift nach, B-934),
/// M3U-Serien über `SeriesFetch.byIdentity` (Index-Präfix `(sourceID, generation, groupTitle)`).
/// Beide Wege sind durch die Trefferzahl begrenzt (höchstens 100 Titel mal 24 Fassungen), nie durch
/// den Katalog.
///
/// **Je Art eine Konsistenz-Klammer** (`ChannelFetch.readConsistently`, Form wie
/// `TrendingCatalogMatcher`): Sie liest die Generation und prüft sie gegen die erwartete aus dem
/// Dateischlüssel. Weicht sie ab, ist die Datei für diesen Katalog nicht mehr gültig — die Funktion
/// liefert `nil`, und der Aufrufer scannt neu. Ein Wurf (etwa `inconsistentRead` während eines
/// Imports) heißt dagegen „jetzt nicht lesbar", niemals „keine Treffer".
///
/// **Abgekoppelte Task** (Form wie `resolveMoviesOffCallerExecutor`): Der Aufrufer sitzt auf dem
/// Hauptakteur; Kontext-Erzeugung und alle Lesungen laufen in einer eigenen Task. Der Abbruch wird
/// durchgereicht.
public enum TrendingMatchRehydrator {
    public static func rehydrate(
        _ record: TrendingMatchRecord, sourceID: UUID,
        movieGeneration: UUID?, seriesGeneration: UUID?, modelContainer: ModelContainer
    ) async throws -> TrendingMatchRehydration? {
        try await rehydrate(
            record, expected: Expected(
                sourceID: sourceID, movieGeneration: movieGeneration, seriesGeneration: seriesGeneration
            ),
            modelContainer: modelContainer, fetch: nil
        )
    }

    /// Quelle und die aus dem Dateischlüssel erwarteten Generationen.
    struct Expected {
        let sourceID: UUID
        let movieGeneration: UUID?
        let seriesGeneration: UUID?
    }

    /// Wie oben; `fetch` ist ein Test-Zugang für einen eingespielten Lesefehler der Kanal-Abfrage.
    /// Ein Lesefehler wird geworfen und heißt NIE „Zeile fehlt": Der Aufrufer stellt dann nichts
    /// wieder her.
    static func rehydrate(
        _ record: TrendingMatchRecord, expected: Expected, modelContainer: ModelContainer,
        fetch: (@Sendable (FetchDescriptor<CachedChannel>) throws -> [CachedChannel])?
    ) async throws -> TrendingMatchRehydration? {
        try Task.checkCancellation()
        let reading = Task.detached(priority: .userInitiated) { () -> TrendingMatchRehydration? in
            try Task.checkCancellation()
            let context = ModelContext(modelContainer)
            guard let movies = try movies(
                record.movies, sourceID: expected.sourceID, expectedGeneration: expected.movieGeneration, in: context, fetch: fetch
            ) else { return nil }
            try Task.checkCancellation()
            guard let series = try series(
                record.series, sourceID: expected.sourceID, expectedGeneration: expected.seriesGeneration, in: context, fetch: fetch
            ) else { return nil }
            return TrendingMatchRehydration(movies: movies, series: series)
        }
        return try await withTaskCancellationHandler {
            try await reading.value
        } onCancel: {
            reading.cancel()
        }
    }

    // MARK: - Filme

    private static func movies(
        _ matches: [TrendingMatchRecord.StreamMatch], sourceID: UUID, expectedGeneration: UUID?,
        in context: ModelContext, fetch: (@Sendable (FetchDescriptor<CachedChannel>) throws -> [CachedChannel])?
    ) throws -> [Int: TrendingResolution]? {
        try ChannelFetch.readConsistently(sourceID: sourceID, kind: .vod, in: context) { generation in
            guard generation == expectedGeneration else { return nil }
            let rows = try channelRows(
                streamIDs: matches.flatMap(\.streamIDs),
                scope: .init(sourceID: sourceID, kind: .vod, activeGeneration: generation),
                in: context, fetch: fetch
            )
            var result: [Int: TrendingResolution] = [:]
            for match in matches {
                let snapshots = snapshots(for: match.streamIDs, rows: rows)
                if !snapshots.isEmpty { result[match.tmdbID] = .movie(snapshots) }
            }
            return result
        }
    }

    // MARK: - Serien

    private static func series(
        _ matches: [TrendingMatchRecord.SeriesMatch], sourceID: UUID, expectedGeneration: UUID?,
        in context: ModelContext, fetch: (@Sendable (FetchDescriptor<CachedChannel>) throws -> [CachedChannel])?
    ) throws -> [Int: TrendingResolution]? {
        try ChannelFetch.readConsistently(sourceID: sourceID, kind: .series, in: context) { generation in
            guard generation == expectedGeneration else { return nil }
            let rows = try channelRows(
                streamIDs: matches.flatMap(\.streamIDs),
                scope: .init(sourceID: sourceID, kind: .series, activeGeneration: generation),
                in: context, fetch: fetch
            )
            var result: [Int: TrendingResolution] = [:]
            for match in matches {
                if !match.streamIDs.isEmpty {
                    let snapshots = snapshots(for: match.streamIDs, rows: rows)
                    if !snapshots.isEmpty { result[match.tmdbID] = .xtreamSeries(snapshots) }
                } else {
                    let snapshots = try directorySnapshots(
                        match.directory, sourceID: sourceID, generation: generation, in: context
                    )
                    if !snapshots.isEmpty { result[match.tmdbID] = .m3uSeries(snapshots) }
                }
            }
            return result
        }
    }

    /// Eine gezielte Abfrage je Identität; ein fehlender Eintrag zählt als nicht mehr da.
    private static func directorySnapshots(
        _ identities: [TrendingMatchRecord.DirectoryIdentity], sourceID: UUID, generation: UUID?,
        in context: ModelContext
    ) throws -> [CachedSeriesSnapshot] {
        var result: [CachedSeriesSnapshot] = []
        for identity in identities.prefix(TrendingCatalogMatcher.maxResolvedVersions) {
            let descriptor = SeriesFetch.byIdentity(
                scope: SeriesFetch.Scope(sourceID: sourceID, activeGeneration: generation),
                seriesKey: identity.seriesKey, groupTitle: identity.groupTitle
            )
            guard let row = try context.fetch(descriptor).first else { continue }
            // Dieselbe Abbildung wie `TrendingCatalogMatcher.resolveM3USeries`.
            result.append(CachedSeriesSnapshot(
                sourceID: row.sourceID, groupTitle: row.groupTitle, seriesKey: row.seriesKey,
                displayTitle: row.displayTitle, logoURL: row.logoURL, episodeCount: row.episodeCount,
                firstSeenAt: row.firstSeenAt, plot: row.plot, titleKey: row.titleKey
            ))
        }
        return result
    }

    // MARK: - Kanalzeilen

    /// Alle Zeilen aller verlangten Kennungen in EINER gechunkten Abfrage, **in Playlist-Reihenfolge** (B-934) —
    /// nicht nach Kennung gruppiert, damit Dubletten in verschiedenen Gruppen an ihrer Playlist-Position stehen
    /// wie beim frischen Abgleich (`TrendingCatalogMatcher.channelSnapshots`). Innerhalb der offenen Klammer, mit deren Generation. **Wirft bei
    /// einem Lesefehler** (`channelsThrowing`): ein verschlucktes Teilstück sähe sonst aus wie
    /// verschwundene Zeilen und würde als Wiederherstellung gemerkt.
    private static func channelRows(
        streamIDs: [String], scope: ChannelFetch.Scope,
        in context: ModelContext, fetch: (@Sendable (FetchDescriptor<CachedChannel>) throws -> [CachedChannel])?
    ) throws -> [CachedChannelSnapshot] {
        var seen = Set<String>()
        let unique = streamIDs.filter { seen.insert($0).inserted }
        guard !unique.isEmpty else { return [] }
        let rows = try CachedChannelLookup.channelsThrowing(
            in: context, uniqueStreamIDs: unique, scope: scope, fetch: fetch
        )
        return rows.map { CachedChannelSnapshot(copying: $0) }
    }

    /// Die Fassungen eines Titels in Playlist-Reihenfolge, auf die anzeigbaren gedeckelt — wie
    /// `TrendingCatalogMatcher.channelSnapshots`. Die gespeicherten Kennungen wählen nur aus.
    private static func snapshots(
        for streamIDs: [String], rows: [CachedChannelSnapshot]
    ) -> [CachedChannelSnapshot] {
        let wanted = Set(streamIDs)
        return Array(rows.filter { wanted.contains($0.streamID) }.prefix(TrendingCatalogMatcher.maxResolvedVersions))
    }
}
