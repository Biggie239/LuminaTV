import Testing
import Foundation
import SwiftData
import IPTVModels
@testable import IPTVSync

/// Lesepfad der Kategorie-Favoriten (B-834): Flag ohne Reihenfolgeänderung, stabile Partition,
/// Ausblenden gewinnt.
@Suite struct ChannelGroupFavoritesTests {
    private func seed() async throws -> (ModelContainer, UUID) {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let cache = ChannelCacheRepository.make(modelContainer: container)
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)
        try await cache.replaceChannels(sourceID: sourceID, kind: .live, [
            CachedChannelDTO(streamID: "l1", name: "Eins", groupTitle: "Alpha", kind: .live),
            CachedChannelDTO(streamID: "l2", name: "Zwei", groupTitle: "Beta", kind: .live),
            CachedChannelDTO(streamID: "l3", name: "Drei", groupTitle: "Gamma", kind: .live),
            CachedChannelDTO(streamID: "l4", name: "Lose", groupTitle: nil, kind: .live)
        ])
        return (container, sourceID)
    }

    @Test func flagIsSetWithoutChangingTheAlphabeticalOrder() async throws {
        let (container, sourceID) = try await seed()
        let cache = ChannelCacheRepository.make(modelContainer: container)
        let favorites = FavoriteGroupRepository.make(modelContainer: container)
        try await favorites.favorite(sourceID: sourceID, kind: .live, groupTitle: "Gamma")

        let groups = try await cache.groups(sourceIDs: [sourceID], kind: .live, locks: .off)
        #expect(groups.map(\.groupTitle) == [nil, "Alpha", "Beta", "Gamma"])
        #expect(groups.map(\.isFavorite) == [false, false, false, true])
    }

    @Test func favoritesFirstIsAStablePartition() async throws {
        let (container, sourceID) = try await seed()
        let cache = ChannelCacheRepository.make(modelContainer: container)
        let favorites = FavoriteGroupRepository.make(modelContainer: container)
        try await favorites.favorite(sourceID: sourceID, kind: .live, groupTitle: nil)
        try await favorites.favorite(sourceID: sourceID, kind: .live, groupTitle: "Gamma")

        let groups = try await cache.groups(sourceIDs: [sourceID], kind: .live, locks: .off)
        let sorted = ChannelCacheRepository.favoritesFirst(groups)
        #expect(sorted.map(\.groupTitle) == [nil, "Gamma", "Alpha", "Beta"])
        #expect(sorted.map(\.isFavorite) == [true, true, false, false])
    }

    @Test func aHiddenFavoriteIsGoneAndReturnsStarredAfterUnhide() async throws {
        let (container, sourceID) = try await seed()
        let cache = ChannelCacheRepository.make(modelContainer: container)
        let favorites = FavoriteGroupRepository.make(modelContainer: container)
        let hidden = HiddenGroupRepository.make(modelContainer: container)
        try await favorites.favorite(sourceID: sourceID, kind: .live, groupTitle: "Beta")
        try await hidden.hide(sourceID: sourceID, kind: .live, groupTitle: "Beta")

        var groups = try await cache.groups(sourceIDs: [sourceID], kind: .live, locks: .off)
        #expect(!groups.contains { $0.groupTitle == "Beta" })

        try await hidden.unhide(sourceID: sourceID, kind: .live, groupTitle: "Beta")
        groups = try await cache.groups(sourceIDs: [sourceID], kind: .live, locks: .off)
        #expect(groups.first { $0.groupTitle == "Beta" }?.isFavorite == true)
    }

    @Test func recordIDsAreScopedToKindAndSources() async throws {
        let (container, sourceID) = try await seed()
        let cache = ChannelCacheRepository.make(modelContainer: container)
        let favorites = FavoriteGroupRepository.make(modelContainer: container)
        try await favorites.favorite(sourceID: sourceID, kind: .live, groupTitle: "Beta")
        try await favorites.favorite(sourceID: sourceID, kind: .vod, groupTitle: "Beta")

        #expect(try await cache.favoriteGroupRecordIDs(kind: .live, sourceIDs: [sourceID]).count == 1)
        #expect(try await cache.favoriteGroupRecordIDs(kind: .live, sourceIDs: [UUID()]).isEmpty)
        #expect(try await cache.favoriteGroupRecordIDs(kind: .series, sourceIDs: [sourceID]).isEmpty)
    }
}
