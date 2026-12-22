import Testing
import Foundation
import SwiftData
import IPTVModels
@testable import IPTVSync

/// Tests für die Ausblende-Liste der Kategorien (B-426): `hide` ist idempotent, `unhide` räumt
/// auch Sync-Duplikate, `hiddenKeys` liefert die Filter-Menge (inkl. „Ohne Gruppe"-Bucket) und
/// die zentrale Gruppen-Filterung in `groups(sourceIDs:kind:)` greift.
@Suite struct HiddenGroupRepositoryTests {
    @Test func hideIsIdempotentAndUnhideRemovesDuplicates() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repo = HiddenGroupRepository.make(modelContainer: container)
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)

        try await repo.hide(sourceID: sourceID, kind: .live, groupTitle: "Shopping")
        try await repo.hide(sourceID: sourceID, kind: .live, groupTitle: "Shopping")
        var keys = try await repo.hiddenKeys(sourceIDs: [sourceID])
        #expect(keys == [HiddenGroupKey(sourceID: sourceID, kind: .live, groupTitle: "Shopping")])

        // Sync-Duplikat simulieren (CloudKit kann doppeln, Regel 5): direkte zweite Zeile.
        try await repo.insertForTest(sourceID: sourceID, kind: .live, groupTitle: "Shopping")
        try await repo.unhide(sourceID: sourceID, kind: .live, groupTitle: "Shopping")
        keys = try await repo.hiddenKeys(sourceIDs: [sourceID])
        #expect(keys.isEmpty)
    }

    @Test func hiddenKeysScopesToRequestedSourcesAndNilBucket() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repo = HiddenGroupRepository.make(modelContainer: container)
        let sourceA = UUID()
        try seedSource(sourceID: sourceA, in: container)
        let sourceB = UUID()
        try seedSource(sourceID: sourceB, in: container)

        try await repo.hide(sourceID: sourceA, kind: .vod, groupTitle: nil)
        try await repo.hide(sourceID: sourceB, kind: .series, groupTitle: "Doku")

        let keysA = try await repo.hiddenKeys(sourceIDs: [sourceA])
        #expect(keysA == [HiddenGroupKey(sourceID: sourceA, kind: .vod, groupTitle: nil)])
    }

    @Test func groupsFilterHiddenEntries() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let cache = ChannelCacheRepository.make(modelContainer: container)
        let hidden = HiddenGroupRepository.make(modelContainer: container)
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)

        try await cache.replaceChannels(sourceID: sourceID, kind: .live, [
            CachedChannelDTO(streamID: "l1", name: "Das Erste", groupTitle: "DE", kind: .live),
            CachedChannelDTO(streamID: "l2", name: "Shop 1", groupTitle: "Shopping", kind: .live),
            CachedChannelDTO(streamID: "l3", name: "Lose", groupTitle: nil, kind: .live)
        ])

        try await hidden.hide(sourceID: sourceID, kind: .live, groupTitle: "Shopping")
        var groups = try await cache.groups(sourceIDs: [sourceID], kind: .live, locks: .off)
        #expect(groups.map(\.groupTitle) == [nil, "DE"])

        // nil-Bucket („Ohne Gruppe") ist ebenfalls ausblendbar.
        try await hidden.hide(sourceID: sourceID, kind: .live, groupTitle: nil)
        groups = try await cache.groups(sourceIDs: [sourceID], kind: .live, locks: .off)
        #expect(groups.map(\.groupTitle) == ["DE"])

        // Anderes Kind bleibt unberührt.
        try await cache.replaceChannels(sourceID: sourceID, kind: .vod, [
            CachedChannelDTO(streamID: "v1", name: "Film", groupTitle: "Shopping", kind: .vod)
        ])
        let vodGroups = try await cache.groups(sourceIDs: [sourceID], kind: .vod, locks: .off)
        #expect(vodGroups.map(\.groupTitle) == ["Shopping"])
    }

    @Test func groupsFilterSourceHiddenMarkerForEveryKind() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let cache = ChannelCacheRepository.make(modelContainer: container)
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)

        for kind in [ChannelKind.live, .vod, .series] {
            try await cache.replaceChannels(sourceID: sourceID, kind: kind, [
                CachedChannelDTO(
                    streamID: "single-\(kind.rawValue)", name: "Einzelmarker", groupTitle: "# Deutsch", kind: kind
                ),
                CachedChannelDTO(
                    streamID: "visible-\(kind.rawValue)", name: "Sichtbar", groupTitle: "Deutsch", kind: kind
                ),
                CachedChannelDTO(
                    streamID: "two-\(kind.rawValue)", name: "Ausgeblendet", groupTitle: " ## Anbieter", kind: kind
                ),
                CachedChannelDTO(
                    streamID: "many-\(kind.rawValue)", name: "Ausgeblendet", groupTitle: "#### Anbieter", kind: kind
                )
            ])

            let groups = try await cache.groups(sourceIDs: [sourceID], kind: kind, locks: .off)
            #expect(groups.map(\.groupTitle) == ["# Deutsch", "Deutsch"])
        }
    }

    @Test func searchFiltersHiddenGroups() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let cache = ChannelCacheRepository.make(modelContainer: container)
        let hidden = HiddenGroupRepository.make(modelContainer: container)
        let searcher = CatalogSearcher.make(modelContainer: container)
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)

        try await cache.replaceChannels(sourceID: sourceID, kind: .live, [
            CachedChannelDTO(streamID: "l1", name: "News One", groupTitle: "News", kind: .live),
            CachedChannelDTO(streamID: "l2", name: "News Shop", groupTitle: "Shopping", kind: .live)
        ])
        try await hidden.hide(sourceID: sourceID, kind: .live, groupTitle: "Shopping")

        let results = try await searcher.search(query: "News", visibleSourceIDs: [sourceID])
        #expect(results.live.map(\.streamID) == ["l1"])
    }

    @Test func searchFiltersSourceHiddenMarkerGroups() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let cache = ChannelCacheRepository.make(modelContainer: container)
        let searcher = CatalogSearcher.make(modelContainer: container)
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)

        try await cache.replaceChannels(sourceID: sourceID, kind: .vod, [
            CachedChannelDTO(streamID: "v1", name: "Krimi sichtbar", groupTitle: "Krimi", kind: .vod),
            CachedChannelDTO(streamID: "v2", name: "Krimi verborgen", groupTitle: "## Provider", kind: .vod),
            CachedChannelDTO(streamID: "v3", name: "Krimi verborgen", groupTitle: "#### Provider", kind: .vod)
        ])

        let results = try await searcher.search(query: "Krimi", visibleSourceIDs: [sourceID])
        #expect(results.movies.map(\.streamID) == ["v1"])
    }

    @Test func searchFoldsEmptyGroupTitleIntoHiddenNilBucket() async throws {
        // Legacy-Zeilen mit groupTitle == "" gehören zum nil-Bucket —
        // ist „Ohne Gruppe" ausgeblendet, dürfen sie auch die Suche nicht überleben.
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let cache = ChannelCacheRepository.make(modelContainer: container)
        let hidden = HiddenGroupRepository.make(modelContainer: container)
        let searcher = CatalogSearcher.make(modelContainer: container)
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)

        try await cache.replaceChannels(sourceID: sourceID, kind: .live, [
            CachedChannelDTO(streamID: "l1", name: "News Legacy", groupTitle: "", kind: .live),
            CachedChannelDTO(streamID: "l2", name: "News One", groupTitle: "News", kind: .live)
        ])
        try await hidden.hide(sourceID: sourceID, kind: .live, groupTitle: nil)

        let results = try await searcher.search(query: "News", visibleSourceIDs: [sourceID])
        #expect(results.live.map(\.streamID) == ["l2"])
    }
}
