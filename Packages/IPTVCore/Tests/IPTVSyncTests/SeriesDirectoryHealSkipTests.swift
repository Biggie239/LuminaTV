import Testing
import Foundation
import SwiftData
import IPTVModels
@testable import IPTVSync

@Suite struct SeriesDirectoryHealSkipTests {
    @Test func seriesSkippingHealLeavesLegacyStoreUntouched() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let cache = ChannelCacheRepository.make(modelContainer: container)
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)

        let context = ModelContext(container)
        context.insert(CachedChannel(
            streamID: "1", name: "Legacy S01 E01", logoURL: nil,
            groupTitle: "Serien", kind: .series, sourceID: sourceID,
            normalizedStreamKey: "legacy",
            seriesKey: nil, seasonNumber: nil, episodeNumber: nil, importOrder: 0
        ))
        context.insert(CachedChannel(
            streamID: "2", name: "Legacy S01 E02", logoURL: nil,
            groupTitle: "Serien", kind: .series, sourceID: sourceID,
            normalizedStreamKey: "legacy",
            seriesKey: nil, seasonNumber: nil, episodeNumber: nil, importOrder: 1
        ))
        try context.save()

        #expect(try await cache.needsSeriesDirectoryHeal(sourceID: sourceID))

        let skipped = try await cache.series(
            sourceID: sourceID, groupTitle: "Serien", limit: 10
        )
        #expect(skipped.isEmpty)
        #expect(try await cache.needsSeriesDirectoryHeal(sourceID: sourceID))

        try await cache.healSeriesDirectoryIfNeeded(sourceIDs: [sourceID])
        #expect(try await cache.needsSeriesDirectoryHeal(sourceID: sourceID) == false)

        let healed = try await cache.series(
            sourceID: sourceID, groupTitle: "Serien", limit: 10
        )
        #expect(healed.count == 1)
        #expect(healed[0].displayTitle == "Legacy")
    }

    /// B-615 — die Zusage dieses PRs: **Kein Lesepfad heilt nebenbei.** Vorher boten
    /// `series(...)` und `favoriteSeriesSnapshots(...)` einen `healIfNeeded`-Schalter mit Default
    /// `true` an; kein Produktions-Aufrufer nahm ihn je an, aber die Signatur lud dazu ein, und
    /// der so gestartete Voll-Scan umging den watchdog-sicheren Coordinator.
    ///
    /// Der Test greift an der Signatur vorbei nicht mehr — er prüft die **Nachbedingung**: Nach
    /// beliebigen Leseaufrufen ist der Heilbedarf unverändert. Ein wieder eingebauter
    /// Heil-Aufruf in einem Lesepfad lässt ihn fallen, egal wie er heißt.
    @Test func noReadPathHealsOnItsOwn() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let cache = ChannelCacheRepository.make(modelContainer: container)
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)

        let context = ModelContext(container)
        context.insert(CachedChannel(
            streamID: "w1", name: "Show S01 E01", logoURL: nil,
            groupTitle: "Serien Top", kind: .series, sourceID: sourceID,
            normalizedStreamKey: "show",
            seriesKey: nil, seasonNumber: nil, episodeNumber: nil, importOrder: 0
        ))
        context.insert(FavoriteChannel(
            channelStreamID: "w1", sourceID: sourceID, kind: .series,
            seriesKey: "show", seriesGroupTitle: "Serien Top"
        ))
        try context.save()

        #expect(try await cache.needsSeriesDirectoryHeal(sourceID: sourceID))
        _ = try await cache.series(sourceID: sourceID, groupTitle: "Serien Top", limit: 10)
        _ = try await cache.favoriteSeriesSnapshots(sourceIDs: [sourceID])
        #expect(try await cache.needsSeriesDirectoryHeal(sourceID: sourceID), "Lesen heilt nicht")

        // Nur der ausdrückliche Auftrag heilt.
        try await cache.healSeriesDirectoryIfNeeded(sourceIDs: [sourceID])
        #expect(try await cache.needsSeriesDirectoryHeal(sourceID: sourceID) == false)
    }
}
