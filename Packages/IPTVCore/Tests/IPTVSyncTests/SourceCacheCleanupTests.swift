import Testing
import Foundation
import SwiftData
import IPTVModels
@testable import IPTVSync

/// B-634: Bestandsinstallationen vor B-409 haben reguläre Katalogzeilen, aber noch keinen
/// lokalen Meta-Eintrag. Eine spätere CloudKit-Löschung muss auch diese Quelle entdecken.
@Suite struct SourceCacheCleanupTests {
    @Test func cacheCleanupAlsoFindsLegacyDataWithoutSourceMetadata() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let sourceID = UUID()

        let context = ModelContext(container)
        context.insert(CachedChannel(name: "Altbestand", sourceID: sourceID))
        context.insert(CachedProgramme(channelTvgID: "legacy", sourceID: sourceID))
        context.insert(CachedChannelGroup(sourceID: sourceID, groupTitle: "Altbestand"))
        context.insert(CachedSeries(sourceID: sourceID, seriesKey: "legacy", displayTitle: "Altbestand"))
        context.insert(CachedSeriesDerivation(sourceID: sourceID, version: 1))
        try context.save()

        let cache = ChannelCacheRepository.make(modelContainer: container)
        try await cache.removeCachesForDeletedSources()

        let after = ModelContext(container)
        #expect(try after.fetchCount(FetchDescriptor<CachedChannel>()) == 0)
        #expect(try after.fetchCount(FetchDescriptor<CachedProgramme>()) == 0)
        #expect(try after.fetchCount(FetchDescriptor<CachedChannelGroup>()) == 0)
        #expect(try after.fetchCount(FetchDescriptor<CachedSeries>()) == 0)
        #expect(try after.fetchCount(FetchDescriptor<CachedSeriesDerivation>()) == 0)
        #expect(try after.fetchCount(FetchDescriptor<CachedSourceMeta>()) == 0)
    }

    /// Der einmalige Altbestand-Scan darf nicht nur den heute verwaisten Fall beheben. Bleibt die
    /// Quelle zunächst sichtbar, braucht ihr Cache VOR dem Abschlussmarker eine Meta-Zeile, damit
    /// eine spätere CloudKit-Löschung ohne erneuten Vollscan zuverlässig aufräumt.
    @Test func cleanupBackfillsLegacyOwnerBeforeMarkingTheMigrationComplete() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)

        let legacy = ModelContext(container)
        legacy.insert(CachedChannel(name: "Altbestand", sourceID: sourceID))
        try legacy.save()

        let cache = ChannelCacheRepository.make(modelContainer: container)
        try await cache.removeCachesForDeletedSources()

        let afterBackfill = ModelContext(container)
        #expect(try afterBackfill.fetchCount(FetchDescriptor<CachedChannel>()) == 1)
        #expect(try afterBackfill.fetchCount(
            FetchDescriptor<CachedSourceMeta>(predicate: #Predicate { $0.sourceID == sourceID })
        ) == 1)
        #expect(try afterBackfill.fetchCount(FetchDescriptor<CacheOwnershipMigrationState>()) == 1)

        let deletion = ModelContext(container)
        let source = try #require(try deletion.fetch(FetchDescriptor<Source>(
            predicate: #Predicate { $0.id == sourceID }
        )).first)
        deletion.delete(source)
        try deletion.save()

        try await cache.removeCachesForDeletedSources()

        let afterDeletion = ModelContext(container)
        #expect(try afterDeletion.fetchCount(FetchDescriptor<CachedChannel>()) == 0)
        #expect(try afterDeletion.fetchCount(FetchDescriptor<CachedSourceMeta>()) == 0)
    }

    /// Die Altbestand-Nachpflege liest große Tabellen in Seiten. Ein Waisen-Besitzer hinter der
    /// ersten Seite muss trotz 2.000 regulärer Zeilen entdeckt werden; die feste Sortierung nach
    /// `sourceID` hält alle Zeilen einer Quelle dabei zusammen.
    @Test func cleanupFindsALegacyOrphanBeyondTheFirstPage() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let retainedID = try #require(UUID(uuidString: "00000000-0000-0000-0000-000000000001"))
        let orphanID = try #require(UUID(uuidString: "FFFFFFFF-FFFF-FFFF-FFFF-FFFFFFFFFFFF"))
        try seedSource(sourceID: retainedID, in: container)

        let context = ModelContext(container)
        for index in 0..<2_000 {
            context.insert(CachedChannel(
                streamID: "retained-\(index)", name: "Regulär \(index)", sourceID: retainedID
            ))
        }
        context.insert(CachedChannel(streamID: "orphan", name: "Waise", sourceID: orphanID))
        try context.save()

        let cache = ChannelCacheRepository.make(modelContainer: container)
        try await cache.removeCachesForDeletedSources()

        let after = ModelContext(container)
        #expect(try after.fetchCount(FetchDescriptor<CachedChannel>(
            predicate: #Predicate { $0.sourceID == retainedID }
        )) == 2_000)
        #expect(try after.fetchCount(FetchDescriptor<CachedChannel>(
            predicate: #Predicate { $0.sourceID == orphanID }
        )) == 0)
    }
}
