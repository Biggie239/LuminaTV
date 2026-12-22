import Foundation
import SwiftData
import Testing
import IPTVModels
import IPTVSync
@testable import IPTVMetadata

/// Migration und Räumlauf (B-902, Plan 6.1 und 11): Die beiden neuen Tabellen sind im Schema, und
/// der Räumlauf der Alt-Caches (1.1- und TheTVDB-Tabellen) trifft sie **nicht** — sonst leerte ein Wechsel
/// zwischen 1.4- und 2.0-Build auf demselben Gerät den neuen Bestand.
@Suite struct TMDBMigrationTests {
    private func count<Row: PersistentModel>(_ type: Row.Type, in container: ModelContainer) throws -> Int {
        try ModelContext(container).fetchCount(FetchDescriptor<Row>())
    }

    private func seed(_ container: ModelContainer) throws {
        let context = ModelContext(container)
        // Alt-Zeilen (TMDB 1.1 und TheTVDB 1.2–1.4), die der Räumlauf entfernt.
        for index in 1...4 {
            context.insert(CachedEnrichment(tmdbID: index, mediaTypeRawValue: "movie", plot: "Alt"))
        }
        context.insert(CachedSeasonEnrichment(tmdbID: 1, seasonNumber: 1))
        // Neue TMDB-Zeilen (2.0) — dieselben Nummern, damit eine Verwechslung auffiele.
        for index in 1...3 {
            let row = CachedTMDBTitle(tmdbID: index, mediaTypeRawValue: "movie", searchKey: "movie|neu\(index)")
            row.plotDeu = "Neu"
            context.insert(row)
        }
        context.insert(CachedTMDBSeason(tmdbID: 1, seasonNumber: 1, contentLanguageRawValue: "de-DE"))
        context.insert(CachedTMDBSeason(tmdbID: 1, seasonNumber: 2, contentLanguageRawValue: "de-DE"))
        context.insert(CachedTitleEnrichment(tvdbID: 1911, mediaTypeRawValue: "movie", plotDeu: "Alt"))
        context.insert(CachedSeasonTitleEnrichment(tvdbID: 81189, seasonNumber: 1))
        try context.save()
    }

    @Test func thePurgeLeavesTheNewTMDBTablesUntouched() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        try seed(container)

        let outcome = try await LegacyEnrichmentPurge(modelContainer: container).run()

        #expect(outcome == .init(deletedRows: 7, reachedPageLimit: false))
        #expect(try count(CachedEnrichment.self, in: container) == 0)
        #expect(try count(CachedSeasonEnrichment.self, in: container) == 0)
        #expect(try count(CachedTitleEnrichment.self, in: container) == 0)
        #expect(try count(CachedSeasonTitleEnrichment.self, in: container) == 0)

        let titles = try ModelContext(container).fetch(FetchDescriptor<CachedTMDBTitle>())
        #expect(Set(titles.map(\.tmdbID)) == [1, 2, 3])
        #expect(titles.allSatisfy { $0.plotDeu == "Neu" })
        #expect(try count(CachedTMDBSeason.self, in: container) == 2)
    }

    @Test func aSecondPurgeStillLeavesTheNewTablesAlone() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        try seed(container)
        let purge = LegacyEnrichmentPurge(modelContainer: container)

        try await purge.run()
        let second = try await purge.run()

        #expect(second == .init(deletedRows: 0, reachedPageLimit: false))
        #expect(try count(CachedTMDBTitle.self, in: container) == 3)
        #expect(try count(CachedTMDBSeason.self, in: container) == 2)
    }

    @Test func theNewTablesAreInTheLocalSchemaAndNotInTheSyncedOne() {
        let local = ModelContainerFactory.fullSchema.entities.map(\.name)
        #expect(local.contains("CachedTMDBTitle"))
        #expect(local.contains("CachedTMDBSeason"))

        let synced = ModelContainerFactory.syncedSchema.entities.map(\.name)
        #expect(!synced.contains("CachedTMDBTitle"), "Metadaten-Caches bleiben lokal (Regel 3).")
        #expect(!synced.contains("CachedTMDBSeason"))
    }

    @Test func theTablesAreDistinctFromTheLegacyOnes() throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let context = ModelContext(container)
        context.insert(CachedTMDBTitle(tmdbID: 7, mediaTypeRawValue: "movie"))
        try context.save()

        #expect(try count(CachedTMDBTitle.self, in: container) == 1)
        #expect(try count(CachedEnrichment.self, in: container) == 0)
        #expect(try count(CachedTitleEnrichment.self, in: container) == 0)
    }
}
