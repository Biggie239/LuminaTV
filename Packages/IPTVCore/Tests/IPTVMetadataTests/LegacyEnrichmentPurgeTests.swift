import Foundation
import SwiftData
import Testing
import IPTVModels
import IPTVSync
@testable import IPTVMetadata

/// Der Aufräumlauf der Alt-Caches (B-822 PR 6; seit B-902 PR 8 vier Tabellen: TMDB 1.1 und TheTVDB
/// 1.2–1.4): Die Zeilen sind danach weg, ein zweiter Lauf ist harmlos, die TMDB-Tabellen von 2.0 bleiben
/// unberührt, und ein laufender Reset sperrt ihn.
@Suite struct LegacyEnrichmentPurgeTests {
    private func makeContainer() throws -> ModelContainer {
        try ModelContainerFactory.makeInMemoryContainer()
    }

    /// Legt Alt-Zeilen in allen vier Alt-Tabellen an und, daneben, Zeilen der TMDB-Tabellen von 2.0, die
    /// nie berührt werden dürfen. `tvdbTitles`/`tvdbSeasons` füllen die TheTVDB-Tabellen.
    private func seed(
        _ container: ModelContainer, titles: Int, seasons: Int,
        tvdbTitles: Int = 0, tvdbSeasons: Int = 0, neighbours: Bool = true
    ) throws {
        let context = ModelContext(container)
        for index in 0..<titles {
            context.insert(CachedEnrichment(tmdbID: index + 1, mediaTypeRawValue: "movie", plot: "Alt \(index)"))
        }
        for index in 0..<seasons {
            context.insert(CachedSeasonEnrichment(tmdbID: index + 1, seasonNumber: 1))
        }
        for index in 0..<tvdbTitles {
            context.insert(CachedTitleEnrichment(tvdbID: index + 1, mediaTypeRawValue: "movie", plotDeu: "Alt \(index)"))
        }
        for index in 0..<tvdbSeasons {
            context.insert(CachedSeasonTitleEnrichment(tvdbID: index + 1, seasonNumber: 1))
        }
        if neighbours {
            context.insert(CachedTMDBTitle(tmdbID: 603, mediaTypeRawValue: "movie", searchKey: "movie|matrix"))
            context.insert(CachedTMDBTitle(tmdbID: 604, mediaTypeRawValue: "movie", searchKey: "movie|matrix2"))
            context.insert(CachedTMDBSeason(tmdbID: 1396, seasonNumber: 1, contentLanguageRawValue: "de-DE"))
        }
        try context.save()
    }

    private func count<Row: PersistentModel>(_ type: Row.Type, in container: ModelContainer) throws -> Int {
        try ModelContext(container).fetchCount(FetchDescriptor<Row>())
    }

    @Test func removesEveryRowOfAllFourLegacyTables() async throws {
        let container = try makeContainer()
        try seed(container, titles: 7, seasons: 4, tvdbTitles: 5, tvdbSeasons: 3)

        let outcome = try await LegacyEnrichmentPurge(modelContainer: container).run()

        #expect(outcome == .init(deletedRows: 19, reachedPageLimit: false))
        #expect(try count(CachedEnrichment.self, in: container) == 0)
        #expect(try count(CachedSeasonEnrichment.self, in: container) == 0)
        #expect(try count(CachedTitleEnrichment.self, in: container) == 0)
        #expect(try count(CachedSeasonTitleEnrichment.self, in: container) == 0)
    }

    @Test func aSecondRunIsHarmless() async throws {
        let container = try makeContainer()
        try seed(container, titles: 5, seasons: 2, tvdbTitles: 2, tvdbSeasons: 1)
        let purge = LegacyEnrichmentPurge(modelContainer: container)

        try await purge.run()
        let second = try await purge.run()

        #expect(second == .init(deletedRows: 0, reachedPageLimit: false))
        #expect(try count(CachedTMDBTitle.self, in: container) == 2)
    }

    @Test func anEmptyStoreIsNoWork() async throws {
        let container = try makeContainer()

        let outcome = try await LegacyEnrichmentPurge(modelContainer: container).run()

        #expect(outcome == .init(deletedRows: 0, reachedPageLimit: false))
    }

    /// Der Auftrag: „andere Tabellen bleiben unberührt". Die TMDB-Tabellen tragen die Daten von 2.0 —
    /// ein Fehlgriff hier kostete jedem Nutzer den kompletten Neuaufbau.
    @Test func otherTablesStayUntouched() async throws {
        let container = try makeContainer()
        try seed(container, titles: 3, seasons: 3, tvdbTitles: 3, tvdbSeasons: 3)

        try await LegacyEnrichmentPurge(modelContainer: container).run()

        let titles = try ModelContext(container).fetch(FetchDescriptor<CachedTMDBTitle>())
        #expect(Set(titles.map(\.tmdbID)) == [603, 604])
        #expect(try count(CachedTMDBSeason.self, in: container) == 1)
    }

    /// Der Deckel gilt gemeinsam für alle vier Tabellen und greift über Tabellengrenzen hinweg: Zwei
    /// Seiten à 5 räumen eine ganze Tabelle und beginnen die nächste; der nächste Lauf macht dort weiter.
    @Test func theSharedLimitCapsAcrossTableBoundaries() async throws {
        let container = try makeContainer()
        try seed(container, titles: 5, seasons: 0, tvdbTitles: 8, tvdbSeasons: 0, neighbours: false)
        let purge = LegacyEnrichmentPurge(modelContainer: container)

        let first = try await purge.run(pageSize: 5, maxPages: 2)

        #expect(first == .init(deletedRows: 10, reachedPageLimit: true))
        #expect(try count(CachedEnrichment.self, in: container) == 0)
        #expect(try count(CachedTitleEnrichment.self, in: container) == 3)

        let second = try await purge.run(pageSize: 5, maxPages: 2)

        #expect(second == .init(deletedRows: 3, reachedPageLimit: false))
        #expect(try count(CachedEnrichment.self, in: container) == 0)
        #expect(try count(CachedTitleEnrichment.self, in: container) == 0)
    }

    /// Gedeckelt und in Seiten: Ein Lauf räumt höchstens `maxPages × pageSize` Zeilen, der nächste
    /// macht dort weiter, und der Deckel meldet sich.
    @Test func thePageLimitCapsOneRunAndTheNextRunContinues() async throws {
        let container = try makeContainer()
        try seed(container, titles: 25, seasons: 0)
        let purge = LegacyEnrichmentPurge(modelContainer: container)

        let first = try await purge.run(pageSize: 10, maxPages: 2)

        #expect(first == .init(deletedRows: 20, reachedPageLimit: true))
        #expect(try count(CachedEnrichment.self, in: container) == 5)

        let second = try await purge.run(pageSize: 10, maxPages: 2)

        #expect(second == .init(deletedRows: 5, reachedPageLimit: false))
        #expect(try count(CachedEnrichment.self, in: container) == 0)
    }

    /// Genau am Deckel gilt der Lauf als beendet, wenn danach nichts mehr da ist? Nein: Er hat die
    /// Leere nicht beobachtet und meldet vorsichtshalber den Deckel — der nächste Start prüft nach.
    @Test func hittingTheLimitExactlyStillReportsTheLimit() async throws {
        let container = try makeContainer()
        try seed(container, titles: 20, seasons: 0, neighbours: false)

        let outcome = try await LegacyEnrichmentPurge(modelContainer: container).run(pageSize: 10, maxPages: 2)

        #expect(outcome.deletedRows == 20)
        #expect(outcome.reachedPageLimit)
        #expect(try count(CachedEnrichment.self, in: container) == 0)
    }

    /// Reset-fest: Läuft ein App-Reset, schreibt der Lauf nicht in dessen Löschung, sondern wirft —
    /// und die Seite wird zurückgerollt, sodass der nächste Lauf sie noch vorfindet.
    @Test func aRunningResetStopsThePurgeWithoutLeavingAHalfDeletedPage() async throws {
        let container = try makeContainer()
        try seed(container, titles: 6, seasons: 0, neighbours: false)
        let gate = ActivityQuiesce()
        gate.engage()

        await ActivityQuiesce.$current.withValue(gate) {
            await #expect(throws: ActivityQuiesced.self) {
                try await LegacyEnrichmentPurge(modelContainer: container).run()
            }
        }

        #expect(try count(CachedEnrichment.self, in: container) == 6)
    }

    @Test func theSamePurgeRunsWhenNoResetIsRunning() async throws {
        let container = try makeContainer()
        try seed(container, titles: 6, seasons: 0, neighbours: false)

        try await ActivityQuiesce.$current.withValue(ActivityQuiesce()) {
            try await LegacyEnrichmentPurge(modelContainer: container).run()
        }

        #expect(try count(CachedEnrichment.self, in: container) == 0)
    }
}
