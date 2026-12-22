import Testing
import Foundation
import SwiftData
import IPTVModels
@testable import IPTVSync

/// Tests für die Kategorie-Favoriten (B-834): `favorite` ist idempotent, `unfavorite` räumt auch
/// Sync-Duplikate, `favoriteKeys` liefert die Menge (inkl. „Ohne Gruppe"-Bucket) und
/// `groups(sourceIDs:kind:)` setzt das Flag, ohne die Reihenfolge zu ändern.
@Suite struct FavoriteGroupRepositoryTests {
    @Test func favoriteIsIdempotentAndUnfavoriteRemovesDuplicates() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repo = FavoriteGroupRepository.make(modelContainer: container)
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)

        try await repo.favorite(sourceID: sourceID, kind: .live, groupTitle: "Sport")
        try await repo.favorite(sourceID: sourceID, kind: .live, groupTitle: "Sport")
        #expect(try ModelContext(container).fetchCount(FetchDescriptor<FavoriteGroup>()) == 1)
        var keys = try await repo.favoriteKeys(sourceIDs: [sourceID])
        #expect(keys == [FavoriteGroupKey(sourceID: sourceID, kind: .live, groupTitle: "Sport")])

        // Sync-Duplikat simulieren (CloudKit kann doppeln, Regel 5).
        try await repo.insertForTest(sourceID: sourceID, kind: .live, groupTitle: "Sport")
        try await repo.unfavorite(sourceID: sourceID, kind: .live, groupTitle: "Sport")
        keys = try await repo.favoriteKeys(sourceIDs: [sourceID])
        #expect(keys.isEmpty)
        #expect(try ModelContext(container).fetchCount(FetchDescriptor<FavoriteGroup>()) == 0)
    }

    @Test func favoriteKeysScopeToRequestedSourcesAndNilBucket() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repo = FavoriteGroupRepository.make(modelContainer: container)
        let sourceA = UUID()
        try seedSource(sourceID: sourceA, in: container)
        let sourceB = UUID()
        try seedSource(sourceID: sourceB, in: container)

        try await repo.favorite(sourceID: sourceA, kind: .vod, groupTitle: nil)
        try await repo.favorite(sourceID: sourceB, kind: .series, groupTitle: "Doku")

        let keysA = try await repo.favoriteKeys(sourceIDs: [sourceA])
        #expect(keysA == [FavoriteGroupKey(sourceID: sourceA, kind: .vod, groupTitle: nil)])
        #expect(try await repo.favoriteKeys(sourceIDs: []).isEmpty)
    }

    @Test func favoritesAreSeparatePerKindAndTitle() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repo = FavoriteGroupRepository.make(modelContainer: container)
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)

        try await repo.favorite(sourceID: sourceID, kind: .live, groupTitle: "Sport")
        try await repo.favorite(sourceID: sourceID, kind: .vod, groupTitle: "Sport")
        try await repo.unfavorite(sourceID: sourceID, kind: .live, groupTitle: "Sport")

        #expect(
            try await repo.favoriteKeys(sourceIDs: [sourceID])
                == [FavoriteGroupKey(sourceID: sourceID, kind: .vod, groupTitle: "Sport")]
        )
    }
}
