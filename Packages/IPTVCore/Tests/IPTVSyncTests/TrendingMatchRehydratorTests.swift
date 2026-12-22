import Foundation
import SwiftData
import Testing
import IPTVModels
@testable import IPTVSync

/// `TrendingMatchRehydrator` (B-826): baut den gespeicherten Abgleich aus Kennungen wieder auf.
@Suite("TrendingMatchRehydrator")
@MainActor
struct TrendingMatchRehydratorTests {
    private let vodGeneration = UUID()
    private let seriesGeneration = UUID()

    private struct Bed {
        let container: ModelContainer
        let sourceID: UUID
    }

    private func makeBed(
        vod: UUID?, series: UUID?, xtream: Bool = true
    ) throws -> Bed {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let sourceID = UUID()
        let context = container.mainContext
        let source = Source(kind: xtream ? .xtream : .m3uURL, displayName: "Test")
        source.id = sourceID
        context.insert(source)
        let meta = CachedSourceMeta(sourceID: sourceID, lastRefreshedAt: .now)
        meta.setActiveChannelGeneration(vod, for: .vod)
        meta.setActiveChannelGeneration(series, for: .series)
        context.insert(meta)
        try context.save()
        return Bed(container: container, sourceID: sourceID)
    }

    private func insertChannel(
        _ bed: Bed, _ streamID: String, name: String, kind: ChannelKind, group: String? = nil,
        generation: UUID?, importOrder: Int = 0
    ) throws {
        bed.container.mainContext.insert(CachedChannel(
            streamID: streamID, name: name, groupTitle: group, kind: kind, sourceID: bed.sourceID,
            importOrder: importOrder, generation: generation
        ))
        try bed.container.mainContext.save()
    }

    private func insertSeries(
        _ bed: Bed, key: String, title: String, group: String?, generation: UUID?
    ) throws {
        bed.container.mainContext.insert(CachedSeries(
            sourceID: bed.sourceID, groupTitle: group, seriesKey: key, displayTitle: title,
            generation: generation
        ))
        try bed.container.mainContext.save()
    }

    private func rehydrate(
        _ record: TrendingMatchRecord, _ bed: Bed, vod: UUID?, series: UUID?
    ) async throws -> TrendingMatchRehydration? {
        try await TrendingMatchRehydrator.rehydrate(
            record, sourceID: bed.sourceID, movieGeneration: vod, seriesGeneration: series,
            modelContainer: bed.container
        )
    }

    /// Die Ordnung nach der Wiederherstellung ist die des frischen Abgleichs. Kennung X steht in
    /// zwei Gruppen auf den Positionen 0 und 10, Y dazwischen auf 5; gespeichert wird `[X, Y]`.
    @Test func rehydrierungFolgtDerPlaylistWieDerFrischeAbgleich() async throws {
        let bed = try makeBed(vod: vodGeneration, series: seriesGeneration, xtream: false)
        try insertChannel(bed, "Y", name: "Film (2020)", kind: .vod, group: "G5", generation: vodGeneration, importOrder: 5)
        try insertChannel(bed, "X", name: "Film (2020)", kind: .vod, group: "G10", generation: vodGeneration, importOrder: 10)
        try insertChannel(bed, "X", name: "Film (2020)", kind: .vod, group: "G0", generation: vodGeneration, importOrder: 0)
        let fresh = CachedChannelLookup.channels(
            in: bed.container.mainContext, uniqueStreamIDs: ["X", "Y"], sourceID: bed.sourceID, kind: .vod,
            activeGeneration: vodGeneration
        ).map { CachedChannelSnapshot(copying: $0) }
        let record = TrendingMatchRecord(movies: [.init(tmdbID: 1, streamIDs: ["X", "Y"])], series: [])

        let result = try #require(try await rehydrate(record, bed, vod: vodGeneration, series: seriesGeneration))

        guard case .movie(let films) = result.movies[1] else {
            Issue.record("Erwartete .movie")
            return
        }
        #expect(fresh.map(\.groupTitle) == ["G0", "G5", "G10"])
        #expect(films.map(\.groupTitle) == fresh.map(\.groupTitle), "dieselbe Folge wie der frische Abgleich")
        #expect(films.map(\.streamID) == ["X", "Y", "X"])
    }

    @Test func xtreamFilmUndSerieKommenAusDenKennungenZurueck() async throws {
        let bed = try makeBed(vod: vodGeneration, series: seriesGeneration)
        // Playlist-Reihenfolge (B-934): „v2“ steht vor „v1“.
        try insertChannel(bed, "v1", name: "Avatar (2009) 4K", kind: .vod, generation: vodGeneration, importOrder: 1)
        try insertChannel(bed, "v2", name: "Avatar (2009) FHD", kind: .vod, generation: vodGeneration, importOrder: 0)
        try insertChannel(bed, "s1", name: "Dark", kind: .series, generation: seriesGeneration)
        let record = TrendingMatchRecord(
            movies: [.init(tmdbID: 7, streamIDs: ["v2", "v1"])],
            series: [.init(tmdbID: 3, streamIDs: ["s1"], directory: [])]
        )

        let result = try #require(try await rehydrate(record, bed, vod: vodGeneration, series: seriesGeneration))

        guard case .movie(let films) = result.movies[7] else {
            Issue.record("Erwartete .movie, bekam \(String(describing: result.movies[7]))")
            return
        }
        #expect(films.map(\.streamID) == ["v2", "v1"], "Playlist-Reihenfolge, nicht die der Datei")
        guard case .xtreamSeries(let serien) = result.series[3] else {
            Issue.record("Erwartete .xtreamSeries, bekam \(String(describing: result.series[3]))")
            return
        }
        #expect(serien.map(\.name) == ["Dark"])
    }

    @Test func m3uSerienInZweiGruppenWerdenUeberDieIdentitaetGefunden() async throws {
        let bed = try makeBed(vod: nil, series: seriesGeneration, xtream: false)
        try insertSeries(bed, key: "dark", title: "Dark (DE)", group: "DE", generation: seriesGeneration)
        try insertSeries(bed, key: "dark", title: "Dark (EN)", group: "EN", generation: seriesGeneration)
        try insertSeries(bed, key: "dark", title: "Dark ohne Gruppe", group: nil, generation: seriesGeneration)
        let record = TrendingMatchRecord(movies: [], series: [.init(tmdbID: 3, streamIDs: [], directory: [
            .init(groupTitle: "EN", seriesKey: "dark"), .init(groupTitle: "DE", seriesKey: "dark"),
            .init(groupTitle: nil, seriesKey: "dark")
        ])])

        let result = try #require(try await rehydrate(record, bed, vod: nil, series: seriesGeneration))

        guard case .m3uSeries(let serien) = result.series[3] else {
            Issue.record("Erwartete .m3uSeries, bekam \(String(describing: result.series[3]))")
            return
        }
        #expect(serien.map(\.displayTitle) == ["Dark (EN)", "Dark (DE)", "Dark ohne Gruppe"])
    }

    @Test func eineAbweichendeFilmGenerationLiefertNil() async throws {
        let bed = try makeBed(vod: vodGeneration, series: seriesGeneration)
        try insertChannel(bed, "v1", name: "Avatar (2009)", kind: .vod, generation: vodGeneration)
        let record = TrendingMatchRecord(movies: [.init(tmdbID: 7, streamIDs: ["v1"])], series: [])

        #expect(try await rehydrate(record, bed, vod: UUID(), series: seriesGeneration) == nil)
    }

    @Test func eineAbweichendeSerienGenerationLiefertNil() async throws {
        let bed = try makeBed(vod: vodGeneration, series: seriesGeneration)
        let record = TrendingMatchRecord(movies: [], series: [])

        #expect(try await rehydrate(record, bed, vod: vodGeneration, series: UUID()) == nil)
    }

    @Test func eineVerschwundeneZeileLaesstNurDiesenTreffAusfallen() async throws {
        let bed = try makeBed(vod: vodGeneration, series: seriesGeneration)
        try insertChannel(bed, "v1", name: "Avatar (2009)", kind: .vod, generation: vodGeneration)
        let record = TrendingMatchRecord(
            movies: [.init(tmdbID: 7, streamIDs: ["v1"]), .init(tmdbID: 8, streamIDs: ["weg"])],
            series: []
        )

        let result = try #require(try await rehydrate(record, bed, vod: vodGeneration, series: seriesGeneration))

        #expect(result.movies.keys.sorted() == [7], "die fehlende Zeile gilt als Nicht-Treffer")
    }

    @Test func zeilenEinerAnderenGenerationWerdenNichtMaterialisiert() async throws {
        let bed = try makeBed(vod: vodGeneration, series: seriesGeneration)
        try insertChannel(bed, "v1", name: "ALT", kind: .vod, generation: UUID())
        try insertChannel(bed, "v1", name: "SICHTBAR", kind: .vod, generation: vodGeneration)
        let record = TrendingMatchRecord(movies: [.init(tmdbID: 7, streamIDs: ["v1"])], series: [])

        let result = try #require(try await rehydrate(record, bed, vod: vodGeneration, series: seriesGeneration))

        guard case .movie(let films) = result.movies[7] else {
            Issue.record("Erwartete .movie")
            return
        }
        #expect(films.map(\.name) == ["SICHTBAR"])
    }

    @Test func dieFassungenWerdenAufDenDeckelBegrenzt() async throws {
        let bed = try makeBed(vod: vodGeneration, series: seriesGeneration)
        let ids = (0..<30).map { "v\($0)" }
        for id in ids { try insertChannel(bed, id, name: "Film \(id)", kind: .vod, generation: vodGeneration) }
        let record = TrendingMatchRecord(movies: [.init(tmdbID: 7, streamIDs: ids)], series: [])

        let result = try #require(try await rehydrate(record, bed, vod: vodGeneration, series: seriesGeneration))

        guard case .movie(let films) = result.movies[7] else {
            Issue.record("Erwartete .movie")
            return
        }
        #expect(films.count == TrendingCatalogMatcher.maxResolvedVersions)
    }

    @Test func einLeererDatensatzErgibtEinLeeresErgebnisKeinNil() async throws {
        let bed = try makeBed(vod: vodGeneration, series: seriesGeneration)
        let result = try await rehydrate(
            TrendingMatchRecord(movies: [], series: []), bed, vod: vodGeneration, series: seriesGeneration
        )

        #expect(result == TrendingMatchRehydration(movies: [:], series: [:]))
    }

    @Test func einBereitsAbgebrochenerAufrufWirftStattNilZuMelden() async throws {
        let bed = try makeBed(vod: vodGeneration, series: seriesGeneration)
        let task = Task { () -> TrendingMatchRehydration? in
            try await rehydrate(
                TrendingMatchRecord(movies: [], series: []), bed, vod: vodGeneration, series: seriesGeneration
            )
        }
        task.cancel()

        await #expect(throws: CancellationError.self) { try await task.value }
    }

    // MARK: - Lesefehler

    private struct ReadFailure: Error {}

    /// Ein Zähler für den eingespielten Fehler: das `n`-te Teilstück scheitert.
    private final class FailingFetch: @unchecked Sendable {
        private let lock = NSLock()
        private var calls = 0
        let failingCall: Int
        private let context: ModelContext
        init(failingCall: Int, container: ModelContainer) {
            self.failingCall = failingCall
            self.context = ModelContext(container)
        }
        func run(_ descriptor: FetchDescriptor<CachedChannel>) throws -> [CachedChannel] {
            let call = lock.withLock { () -> Int in calls += 1; return calls }
            if call == failingCall { throw ReadFailure() }
            return try lock.withLock { try context.fetch(descriptor) }
        }
    }

    @Test func einLesefehlerImErstenTeilstueckWirftStattEineZeileAlsFehlendZuMelden() async throws {
        let bed = try makeBed(vod: vodGeneration, series: seriesGeneration)
        try insertChannel(bed, "v1", name: "Avatar (2009)", kind: .vod, generation: vodGeneration)
        let record = TrendingMatchRecord(movies: [.init(tmdbID: 7, streamIDs: ["v1"])], series: [])
        let failing = FailingFetch(failingCall: 1, container: bed.container)

        await #expect(throws: ReadFailure.self) {
            _ = try await TrendingMatchRehydrator.rehydrate(
                record, expected: .init(
                    sourceID: bed.sourceID, movieGeneration: vodGeneration, seriesGeneration: seriesGeneration
                ),
                modelContainer: bed.container,
                fetch: { try failing.run($0) }
            )
        }
    }

    /// Mehr als ein Teilstück (500 Kennungen je Abfrage): scheitert erst das zweite, darf das
    /// Ergebnis nicht als vollständig gelten.
    @Test func einLesefehlerInEinemSpaeterenTeilstueckWirftAuch() async throws {
        let bed = try makeBed(vod: vodGeneration, series: seriesGeneration)
        let ids = (0..<600).map { "v\($0)" }
        for id in ids { try insertChannel(bed, id, name: "Film \(id)", kind: .vod, generation: vodGeneration) }
        let records = ids.enumerated().map { TrendingMatchRecord.StreamMatch(tmdbID: $0.offset, streamIDs: [$0.element]) }
        let record = TrendingMatchRecord(movies: records, series: [])
        let failing = FailingFetch(failingCall: 2, container: bed.container)

        await #expect(throws: ReadFailure.self) {
            _ = try await TrendingMatchRehydrator.rehydrate(
                record, expected: .init(
                    sourceID: bed.sourceID, movieGeneration: vodGeneration, seriesGeneration: seriesGeneration
                ),
                modelContainer: bed.container,
                fetch: { try failing.run($0) }
            )
        }
    }

    /// Gegenprobe: ohne Fehler liefern 600 Kennungen über zwei Teilstücke alle Treffer.
    @Test func ohneFehlerLiefernZweiTeilstueckeAlleTreffer() async throws {
        let bed = try makeBed(vod: vodGeneration, series: seriesGeneration)
        let ids = (0..<600).map { "v\($0)" }
        for id in ids { try insertChannel(bed, id, name: "Film \(id)", kind: .vod, generation: vodGeneration) }
        let matches = ids.enumerated().map { TrendingMatchRecord.StreamMatch(tmdbID: $0.offset, streamIDs: [$0.element]) }

        let result = try #require(try await rehydrate(
            TrendingMatchRecord(movies: matches, series: []), bed, vod: vodGeneration, series: seriesGeneration
        ))

        #expect(result.movies.count == 600)
    }
}
