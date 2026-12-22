import Testing
import Foundation
import SwiftData
import IPTVModels
@testable import IPTVSync

/// B-726 PR 1: `removeAll(sourceID:)` muss die Episoden-Erinnerung mitreißen, sonst wirkt ein
/// alter Erinnerungsrest nach einer Quellen-Neuanlage in einen anderen Katalog hinein (siehe
/// Typ-Doku an `CachedSeriesEpisodeMemory`). In diesem PR schreibt noch kein Import in diese
/// Tabelle — die Zeilen werden hier deshalb absichtlich von Hand eingefügt.
@Suite struct SeriesEpisodeMemoryCleanupTests {
    /// Startet MIT Zeilen und prüft danach „leer" — ein Test, der mit leerer Tabelle beginnt,
    /// wäre auch grün, wenn niemand räumt.
    @Test func removeAllClearsSeriesEpisodeMemoryForSourceOnly() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repo = ChannelCacheRepository.make(modelContainer: container)
        let sourceA = UUID()
        try seedSource(sourceID: sourceA, in: container)
        let sourceB = UUID()
        try seedSource(sourceID: sourceB, in: container)

        let context = ModelContext(container)
        context.insert(CachedSeriesEpisodeMemory(
            sourceID: sourceA, episodeIdentity: "digest-a1", seriesKey: "s1", lastSeenAt: .now
        ))
        context.insert(CachedSeriesEpisodeMemory(
            sourceID: sourceA, episodeIdentity: "digest-a2", seriesKey: "s1", lastSeenAt: .now
        ))
        context.insert(CachedSeriesEpisodeMemory(
            sourceID: sourceB, episodeIdentity: "digest-b1", seriesKey: "s2", lastSeenAt: .now
        ))
        try context.save()

        try await repo.removeAll(sourceID: sourceA)

        let after = ModelContext(container)
        #expect(try after.fetchCount(FetchDescriptor<CachedSeriesEpisodeMemory>(
            predicate: #Predicate { $0.sourceID == sourceA }
        )) == 0)
        #expect(try after.fetchCount(FetchDescriptor<CachedSeriesEpisodeMemory>(
            predicate: #Predicate { $0.sourceID == sourceB }
        )) == 1)
    }
}
