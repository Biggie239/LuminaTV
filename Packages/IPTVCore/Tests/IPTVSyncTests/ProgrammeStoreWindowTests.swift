import Testing
import Foundation
import SwiftData
import IPTVEPG
import IPTVModels
@testable import IPTVSync

/// Die Rasterabfrage `ProgrammeStore.programmes(lookups:sourceID:window:)` (B-878 B2).
///
/// Alle Zeiten fest (keine Wanduhr, B-887); Ergebnisse werden nach Schlüssel verglichen, nie nach
/// einer nicht zugesagten Reihenfolge.
@Suite struct ProgrammeStoreWindowTests {

    // MARK: - Fenster

    @Test func windowBoundariesAreHalfOpen() async throws {
        let fx = try WindowFixture()
        let (sourceID, store) = (fx.sourceID, fx.store)
        try await fx.insert(.init(id: "a", title: "Endet am Anfang", from: -60, to: 0, sourceID: sourceID))
        try await fx.insert(.init(id: "a", title: "Drin", from: 0, to: 60, sourceID: sourceID))
        try await fx.insert(.init(id: "a", title: "Ragt hinein", from: 90, to: 150, sourceID: sourceID))
        try await fx.insert(.init(id: "a", title: "Beginnt am Ende", from: 120, to: 180, sourceID: sourceID))
        let key = fx.lookup("a")
        let result = try await store.programmes(
            lookups: [key], sourceID: sourceID, window: fx.at(0)..<fx.at(120), resolvingAt: fx.at(10)
        )
        #expect(fx.titles(result.lanes[key]) == ["Drin", "Ragt hinein"])
    }

    @Test func rowsAreSortedByStart() async throws {
        let fx = try WindowFixture()
        let (sourceID, store) = (fx.sourceID, fx.store)
        try await fx.insert(.init(id: "a", title: "C", from: 120, to: 150, sourceID: sourceID))
        try await fx.insert(.init(id: "a", title: "A", from: 0, to: 60, sourceID: sourceID))
        try await fx.insert(.init(id: "a", title: "B", from: 60, to: 120, sourceID: sourceID))
        let key = fx.lookup("a")
        let result = try await store.programmes(
            lookups: [key], sourceID: sourceID, window: fx.at(0)..<fx.at(200), resolvingAt: fx.at(10)
        )
        #expect(fx.titles(result.lanes[key]) == ["A", "B", "C"])
    }

    @Test func otherSourcesAreSeparatedAndLegacyRowsCountForEverySource() async throws {
        let fx = try WindowFixture()
        let (sourceID, store) = (fx.sourceID, fx.store)
        let foreign = UUID()
        try await fx.insert(.init(id: "a", title: "Eigene", from: 0, to: 60, sourceID: sourceID))
        try await fx.insert(.init(id: "a", title: "Fremde", from: 60, to: 120, sourceID: foreign))
        try await fx.insert(.init(id: "a", title: "Altbestand", from: 120, to: 180, sourceID: nil))
        let key = fx.lookup("a")
        let result = try await store.programmes(
            lookups: [key], sourceID: sourceID, window: fx.at(0)..<fx.at(240), resolvingAt: fx.at(10)
        )
        #expect(fx.titles(result.lanes[key]) == ["Eigene", "Altbestand"])
    }

    @Test func theFetchLimitCapsRowsPerLookup() async throws {
        let fx = try WindowFixture()
        let (sourceID, store) = (fx.sourceID, fx.store)
        // 1-Stunden-Fenster: Deckel = 12 + 8 = 20; es liegen 30 Fünf-Minuten-Zeilen darin.
        for index in 0..<30 {
            try await fx.insert(.init(id: "a", title: "P\(index)", from: Double(index) * 2, to: Double(index) * 2 + 2, sourceID: sourceID))
        }
        let key = fx.lookup("a")
        let result = try await store.programmes(
            lookups: [key], sourceID: sourceID, window: fx.at(0)..<fx.at(60), resolvingAt: fx.at(1)
        )
        #expect(result.lanes[key]?.count == 20)
        // Der Deckel schneidet vom Ende her ab.
        #expect(result.lanes[key]?.first?.title == "P0")
    }

    @Test func everyRequestedLookupIsInTheResultEvenWithoutData() async throws {
        let fx = try WindowFixture()
        let (sourceID, store) = (fx.sourceID, fx.store)
        try await fx.insert(.init(id: "a", title: "A", from: 0, to: 60, sourceID: sourceID))
        let known = fx.lookup("a")
        let unknown = fx.lookup("ohne-daten", name: "Unbekannt")
        let result = try await store.programmes(
            lookups: [known, unknown], sourceID: sourceID, window: fx.at(0)..<fx.at(120), resolvingAt: fx.at(10)
        )
        #expect(result.lanes.count == 2)
        #expect(result.lanes[unknown] == [])
        #expect(fx.titles(result.lanes[known]) == ["A"])
    }

    // MARK: - Deckel je Aufruf

    @Test func thirtyTwoLookupsAreAllowedAndThirtyThreeThrow() async throws {
        let fx = try WindowFixture()
        let (sourceID, store) = (fx.sourceID, fx.store)
        let lookups = (0..<33).map { fx.lookup("id-\($0)", name: "Sender \($0)") }
        let window = fx.at(0)..<fx.at(120)
        let ok = try await store.programmes(
            lookups: Array(lookups.prefix(32)), sourceID: sourceID, window: window, resolvingAt: fx.at(10)
        )
        #expect(ok.lanes.count == 32)
        await #expect(throws: ProgrammeWindowError.tooManyLookups(limit: 32, requested: 33)) {
            _ = try await store.programmes(
                lookups: lookups, sourceID: sourceID, window: window, resolvingAt: fx.at(10)
            )
        }
    }

    @Test func duplicateLookupsCountOnce() async throws {
        let fx = try WindowFixture()
        let (sourceID, store) = (fx.sourceID, fx.store)
        let key = fx.lookup("a")
        let result = try await store.programmes(
            lookups: Array(repeating: key, count: 40), sourceID: sourceID,
            window: fx.at(0)..<fx.at(60), resolvingAt: fx.at(10)
        )
        #expect(result.lanes.count == 1)
    }

    // MARK: - Generation

    @Test func theActiveGenerationComesBackWithTheRead() async throws {
        let fx = try WindowFixture()
        let (container, sourceID) = (fx.container, fx.sourceID)
        let cache = ChannelCacheRepository.make(modelContainer: container)
        try await cache.replaceProgrammes(sourceID: sourceID, [
            CachedProgrammeDTO(channelTvgID: "a", title: "A", start: fx.at(0), stop: fx.at(60))
        ])
        let store = fx.store
        let key = fx.lookup("a")
        let result = try await store.programmes(
            lookups: [key], sourceID: sourceID, window: fx.at(-10)..<fx.at(100), resolvingAt: fx.at(10)
        )
        let marker = try ProgrammeFetch.activeGeneration(sourceID: sourceID, in: ModelContext(container))
        #expect(result.generation != nil)
        #expect(result.generation == marker)
        #expect(fx.titles(result.lanes[key]) == ["A"])
    }

    @Test func aSourceThatNeverSwappedReportsNoGeneration() async throws {
        let fx = try WindowFixture()
        let (sourceID, store) = (fx.sourceID, fx.store)
        let result = try await store.programmes(
            lookups: [fx.lookup("a")], sourceID: sourceID, window: fx.at(0)..<fx.at(60), resolvingAt: fx.at(10)
        )
        #expect(result.generation == nil)
    }
}
