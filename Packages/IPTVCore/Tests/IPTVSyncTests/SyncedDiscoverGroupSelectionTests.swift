import Foundation
import SwiftData
import Testing
import IPTVModels
@testable import IPTVSync

@Suite struct SyncedDiscoverGroupSelectionTests {
    @Test func payloadRoundTripPreservesOrderAndNilBucket() throws {
        let changedAt = Date(timeIntervalSince1970: 1_800_000_000)
        let data = try SyncedDiscoverGroupSelectionPayload.encode(
            groupTitles: ["Drama", nil, "Komödie"], changedAt: changedAt
        )

        let decoded = try #require(SyncedDiscoverGroupSelectionPayload.decode(data))
        #expect(decoded.groupTitles == ["Drama", nil, "Komödie"])
        #expect(decoded.changedAt == changedAt)
    }

    @Test func payloadRoundTripPreservesIntentionalEmptySelection() throws {
        let data = try SyncedDiscoverGroupSelectionPayload.encode(
            groupTitles: [], changedAt: Date(timeIntervalSince1970: 1)
        )

        #expect(try #require(SyncedDiscoverGroupSelectionPayload.decode(data)).groupTitles.isEmpty)
    }

    @Test func unsupportedPayloadVersionIsNotDecodedAsCurrentSelection() throws {
        let future = Data(#"{"version":99,"entries":["Drama"],"changedAt":1}"#.utf8)

        #expect(SyncedDiscoverGroupSelectionPayload.decode(future) == nil)
    }

    @Test func repositoryKeepsFilmAndSeriesSelectionsSeparate() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let sources = SourceRepository.make(modelContainer: container)
        let sourceID = try await sources.add(kind: .xtream, displayName: "A")
        let repository = DiscoverGroupSelectionRepository.make(modelContainer: container)

        try await repository.setList(["Action", "Drama"], sourceID: sourceID, kind: .vod)
        try await repository.setList(["Krimi"], sourceID: sourceID, kind: .series)

        #expect(try await repository.storedList(
            sourceID: sourceID, kind: .vod, legacy: .unset
        ) == .selected(groupTitles: ["Action", "Drama"]))
        #expect(try await repository.storedList(
            sourceID: sourceID, kind: .series, legacy: .unset
        ) == .selected(groupTitles: ["Krimi"]))
    }

    @Test func legacySelectionStaysReadOnlyUntilTheUserChangesIt() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let sources = SourceRepository.make(modelContainer: container)
        let sourceID = try await sources.add(kind: .xtream, displayName: "A")
        let repository = DiscoverGroupSelectionRepository.make(modelContainer: container)

        let local = try await repository.storedList(
            sourceID: sourceID,
            kind: .vod,
            legacy: .selected(groupTitles: ["Lokal", "Zweite"])
        )
        #expect(try #require(try await sources.source(
            id: sourceID
        )).discoverVODSelectionData == nil)
        try await repository.setList(["Cloud"], sourceID: sourceID, kind: .vod)
        let authoritative = try await repository.storedList(
            sourceID: sourceID,
            kind: .vod,
            legacy: .selected(groupTitles: ["Veraltet"])
        )

        #expect(local == .selected(groupTitles: ["Lokal", "Zweite"]))
        #expect(authoritative == .selected(groupTitles: ["Cloud"]))
    }

    @Test func unsetLegacyStateDoesNotCreateACloudSelection() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let sources = SourceRepository.make(modelContainer: container)
        let sourceID = try await sources.add(kind: .xtream, displayName: "A")
        let repository = DiscoverGroupSelectionRepository.make(modelContainer: container)

        #expect(try await repository.storedList(
            sourceID: sourceID, kind: .vod, legacy: .unset
        ) == .unset)
        #expect(try #require(try await sources.source(id: sourceID)).discoverVODSelectionData == nil)
    }

    @Test func repositoryCanonicalizesBeforeWriting() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let sources = SourceRepository.make(modelContainer: container)
        let sourceID = try await sources.add(kind: .xtream, displayName: "A")
        let repository = DiscoverGroupSelectionRepository.make(modelContainer: container)

        try await repository.setList(
            ["A", "A", nil, "B", "C"], sourceID: sourceID, kind: .vod
        )

        #expect(try await repository.storedList(
            sourceID: sourceID, kind: .vod, legacy: .unset
        ) == .selected(groupTitles: ["A", nil, "B"]))
    }

    @Test func catalogFallbackNeverCreatesACloudSelection() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let sources = SourceRepository.make(modelContainer: container)
        let sourceID = try await sources.add(kind: .xtream, displayName: "A")
        let repository = DiscoverGroupSelectionRepository.make(modelContainer: container)

        #expect(try await repository.storedList(
            sourceID: sourceID, kind: .vod, legacy: .unset
        ) == .unset)
        #expect(try #require(try await sources.source(
            id: sourceID
        )).discoverVODSelectionData == nil)
    }

    @Test func resetRefusalRollsBackSelectionMutation() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let sources = SourceRepository.make(modelContainer: container)
        let sourceID = try await sources.add(kind: .xtream, displayName: "A")
        let repository = DiscoverGroupSelectionRepository.make(modelContainer: container)
        let gate = ActivityQuiesce()
        gate.engage()

        await ActivityQuiesce.$current.withValue(gate) {
            await #expect(throws: ActivityQuiesced.self) {
                try await repository.setList(["Abgelehnt"], sourceID: sourceID, kind: .vod)
            }
        }

        #expect(try #require(try await sources.source(id: sourceID)).discoverVODSelectionData == nil)
    }

    @Test func unsupportedPayloadIsNotOverwrittenByLegacyReadThrough() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let sourceID = UUID()
        let future = Data(#"{"version":99,"entries":["Zukunft"],"changedAt":1}"#.utf8)
        let context = ModelContext(container)
        let source = Source(kind: .xtream, displayName: "A")
        source.id = sourceID
        source.discoverVODSelectionData = future
        context.insert(source)
        try context.save()
        let repository = DiscoverGroupSelectionRepository.make(modelContainer: container)

        #expect(try await repository.storedList(
            sourceID: sourceID, kind: .vod,
            legacy: .selected(groupTitles: ["Fallback"])
        ) == .selected(groupTitles: []))

        #expect(try #require(try await SourceRepository.make(
            modelContainer: container
        ).source(id: sourceID)).discoverVODSelectionData == future)
    }

    @Test func delayedCloudPayloadWinsOverReadOnlyLegacySelection() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let sources = SourceRepository.make(modelContainer: container)
        let sourceID = try await sources.add(kind: .xtream, displayName: "A")
        let repository = DiscoverGroupSelectionRepository.make(modelContainer: container)
        let legacy = DiscoverGroupSelectionListState.selected(groupTitles: ["Lokal alt"])

        let beforeImport = try await repository.storedList(
            sourceID: sourceID, kind: .vod, legacy: legacy
        )
        #expect(beforeImport == legacy)
        #expect(try #require(try await sources.source(
            id: sourceID
        )).discoverVODSelectionData == nil)

        let remote = try SyncedDiscoverGroupSelectionPayload.encode(
            groupTitles: ["Cloud aktuell"], changedAt: Date(timeIntervalSince1970: 42)
        )
        let context = ModelContext(container)
        let source = try #require(try context.fetch(FetchDescriptor<Source>(
            predicate: #Predicate { $0.id == sourceID }
        )).first)
        source.discoverVODSelectionData = remote
        try context.save()

        let afterImport = try await repository.storedList(
            sourceID: sourceID, kind: .vod, legacy: legacy
        )
        #expect(afterImport == .selected(groupTitles: ["Cloud aktuell"]))
        #expect(try #require(try await sources.source(
            id: sourceID
        )).discoverVODSelectionData == remote)
    }

    @Test func listStateAndRepositoryShareUnknownPayloadHandling() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let sourceID = UUID()
        let future = Data(#"{"version":99,"entries":["Zukunft"],"changedAt":1}"#.utf8)
        let context = ModelContext(container)
        let source = Source(kind: .xtream, displayName: "A")
        source.id = sourceID
        source.discoverVODSelectionData = future
        context.insert(source)
        try context.save()

        let fromPayload = SyncedDiscoverGroupSelectionPayload.listState(from: future)
        let fromRepository = try await DiscoverGroupSelectionRepository.make(
            modelContainer: container
        ).storedList(
            sourceID: sourceID, kind: .vod, legacy: .selected(groupTitles: ["Fallback"])
        )

        #expect(fromPayload == .selected(groupTitles: []))
        #expect(fromRepository == fromPayload)
    }

    @Test func listLoaderNeverWritesACatalogFallback() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let sources = SourceRepository.make(modelContainer: container)
        let sourceID = try await sources.add(kind: .xtream, displayName: "A")
        let cache = ChannelCacheRepository.make(modelContainer: container)
        try await cache.replaceChannels(sourceID: sourceID, kind: .vod, [
            CachedChannelDTO(streamID: "v1", name: "Film", groupTitle: "Drama", kind: .vod),
        ])

        let loader = DiscoverGroupSelectionListLoader { id, kind in
            try await cache.groups(sourceIDs: [id], kind: kind, locks: .off)
        }
        let loaded = await loader.load(sourceID: sourceID, kind: .vod)

        guard case .content(let groups) = loaded else {
            Issue.record("expected groups, got \(loaded)")
            return
        }
        #expect(groups.contains(where: { $0.groupTitle == "Drama" }))
        #expect(try #require(try await sources.source(id: sourceID)).discoverVODSelectionData == nil)
    }

    @Test func encodedEmptyCloudListWinsOverFilledLegacyFallback() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let sources = SourceRepository.make(modelContainer: container)
        let sourceID = try await sources.add(kind: .xtream, displayName: "A")
        let repository = DiscoverGroupSelectionRepository.make(modelContainer: container)
        let empty = try SyncedDiscoverGroupSelectionPayload.encode(
            groupTitles: [], changedAt: Date(timeIntervalSince1970: 7)
        )
        let context = ModelContext(container)
        let source = try #require(try context.fetch(FetchDescriptor<Source>(
            predicate: #Predicate { $0.id == sourceID }
        )).first)
        source.discoverVODSelectionData = empty
        try context.save()

        let legacy = DiscoverGroupSelectionListState.selected(groupTitles: ["Lokal voll"])
        #expect(try await repository.storedList(
            sourceID: sourceID, kind: .vod, legacy: legacy
        ) == .selected(groupTitles: []))
        #expect(try #require(try await sources.source(id: sourceID)).discoverVODSelectionData == empty)
    }

    @Test func laterSetListReplacesThePreviousCompleteBlob() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let sources = SourceRepository.make(modelContainer: container)
        let sourceID = try await sources.add(kind: .xtream, displayName: "A")
        let repository = DiscoverGroupSelectionRepository.make(modelContainer: container)

        try await repository.setList(
            ["Erste"], sourceID: sourceID, kind: .vod,
            changedAt: Date(timeIntervalSince1970: 1)
        )
        try await repository.setList(
            ["Zweite", "Dritte"], sourceID: sourceID, kind: .vod,
            changedAt: Date(timeIntervalSince1970: 2)
        )

        #expect(try await repository.storedList(
            sourceID: sourceID, kind: .vod, legacy: .unset
        ) == .selected(groupTitles: ["Zweite", "Dritte"]))
    }

}

struct DiscoverGroupSelectionPendingTests {
    @Test func pendingStaysUntilTheQueryCatchesUp() {
        let pending = ["Action"]
        let baseline = DiscoverGroupSelectionListState.unset
        let query = DiscoverGroupSelectionListState.unset

        #expect(DiscoverGroupSelectionPending.shouldYield(
            pending: pending, query: query, baseline: baseline
        ) == false)
        #expect(DiscoverGroupSelectionPending.displayed(
            pending: pending, query: query, baseline: baseline
        ) == .selected(groupTitles: pending))
    }

    @Test func matchingQueryClearsPending() {
        let pending = ["Action"]
        let query = DiscoverGroupSelectionListState.selected(groupTitles: pending)

        #expect(DiscoverGroupSelectionPending.shouldYield(
            pending: pending, query: query, baseline: .unset
        ))
        #expect(DiscoverGroupSelectionPending.displayed(
            pending: pending, query: query, baseline: .unset
        ) == query)
    }

    @Test func aDifferentQueryAfterTheTapYieldsToCloud() {
        let pending = ["Lokal"]
        let baseline = DiscoverGroupSelectionListState.selected(groupTitles: ["Alt"])
        let query = DiscoverGroupSelectionListState.selected(groupTitles: ["Cloud"])

        #expect(DiscoverGroupSelectionPending.shouldYield(
            pending: pending, query: query, baseline: baseline
        ))
        #expect(DiscoverGroupSelectionPending.displayed(
            pending: pending, query: query, baseline: baseline
        ) == query)
    }
}
