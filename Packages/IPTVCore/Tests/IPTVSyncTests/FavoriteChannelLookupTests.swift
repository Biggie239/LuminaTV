import Testing
import Foundation
import SwiftData
import IPTVModels
@testable import IPTVSync

/// Tests für den quellübergreifenden Favoriten-Join (B-428): `favoriteChannelSnapshots` liest die
/// (kleine) Favoriten-Menge eines Kinds über die sichtbaren Quellen (B-440 „Quelle = Space" — das
/// frühere Profil-Scoping ist entfallen) und löst jeden Treffer als Punkt-Lookup gegen den
/// Kanal-Cache — Reihenfolge folgt den Favoriten (`addedAt` absteigend), fehlende Cache-Treffer
/// fallen still raus.
@Suite struct FavoriteChannelLookupTests {
    private func makeFavorite(
        streamID: String, sourceID: UUID, kind: ChannelKind, addedAt: Date
    ) -> FavoriteChannel {
        let favorite = FavoriteChannel(channelStreamID: streamID, sourceID: sourceID, kind: kind)
        favorite.addedAt = addedAt
        return favorite
    }

    @Test func ordersAcrossSourcesByAddedAtDescending() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let cache = ChannelCacheRepository.make(modelContainer: container)
        let favorites = FavoriteRepository.make(modelContainer: container)
        let sourceA = UUID()
        try seedSource(sourceID: sourceA, in: container)
        let sourceB = UUID()
        try seedSource(sourceID: sourceB, in: container)

        try await cache.replaceChannels(sourceID: sourceA, kind: .live, [
            CachedChannelDTO(streamID: "a1", name: "Das Erste", groupTitle: "DE", kind: .live)
        ])
        try await cache.replaceChannels(sourceID: sourceB, kind: .live, [
            CachedChannelDTO(streamID: "b1", name: "TF1", groupTitle: "FR", kind: .live)
        ])
        try await favorites.insertForTest(
            makeFavorite(streamID: "a1", sourceID: sourceA, kind: .live, addedAt: Date(timeIntervalSince1970: 100))
        )
        try await favorites.insertForTest(
            makeFavorite(streamID: "b1", sourceID: sourceB, kind: .live, addedAt: Date(timeIntervalSince1970: 200))
        )

        let result = try await cache.favoriteChannelSnapshots(kind: .live, sourceIDs: [sourceA, sourceB])

        #expect(result.map(\.streamID) == ["b1", "a1"])
    }

    @Test func filtersToVisibleSources() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let cache = ChannelCacheRepository.make(modelContainer: container)
        let favorites = FavoriteRepository.make(modelContainer: container)
        let visible = UUID()
        let hidden = UUID()
        try seedSource(sourceID: visible, in: container)
        try seedSource(sourceID: hidden, in: container)

        try await cache.replaceChannels(sourceID: visible, kind: .live, [
            CachedChannelDTO(streamID: "v1", name: "Sichtbar", groupTitle: nil, kind: .live)
        ])
        try await cache.replaceChannels(sourceID: hidden, kind: .live, [
            CachedChannelDTO(streamID: "h1", name: "Versteckt", groupTitle: nil, kind: .live)
        ])
        try await favorites.insertForTest(
            makeFavorite(streamID: "v1", sourceID: visible, kind: .live, addedAt: Date(timeIntervalSince1970: 1))
        )
        try await favorites.insertForTest(
            makeFavorite(streamID: "h1", sourceID: hidden, kind: .live, addedAt: Date(timeIntervalSince1970: 2))
        )

        let result = try await cache.favoriteChannelSnapshots(kind: .live, sourceIDs: [visible])

        #expect(result.map(\.streamID) == ["v1"])
    }

    @Test func skipsFavoritesWithoutCacheHit() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let cache = ChannelCacheRepository.make(modelContainer: container)
        let favorites = FavoriteRepository.make(modelContainer: container)
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)

        try await cache.replaceChannels(sourceID: sourceID, kind: .live, [
            CachedChannelDTO(streamID: "vorhanden", name: "Da", groupTitle: nil, kind: .live)
        ])
        try await favorites.insertForTest(
            makeFavorite(
                streamID: "vorhanden", sourceID: sourceID, kind: .live, addedAt: Date(timeIntervalSince1970: 1)
            )
        )
        try await favorites.insertForTest(
            makeFavorite(
                streamID: "geloescht", sourceID: sourceID, kind: .live, addedAt: Date(timeIntervalSince1970: 2)
            )
        )

        let result = try await cache.favoriteChannelSnapshots(kind: .live, sourceIDs: [sourceID])

        #expect(result.map(\.streamID) == ["vorhanden"])
    }

    @Test func separatesKindsWithSameStreamID() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let cache = ChannelCacheRepository.make(modelContainer: container)
        let favorites = FavoriteRepository.make(modelContainer: container)
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)

        // Xtream-Nummernkreise: Kanal 42 (live) und Film 42 (vod) koexistieren.
        try await cache.replaceChannels(sourceID: sourceID, kind: .live, [
            CachedChannelDTO(streamID: "42", name: "Kanal 42", groupTitle: nil, kind: .live)
        ])
        try await cache.replaceChannels(sourceID: sourceID, kind: .vod, [
            CachedChannelDTO(streamID: "42", name: "Film 42", groupTitle: nil, kind: .vod)
        ])
        try await favorites.insertForTest(
            makeFavorite(streamID: "42", sourceID: sourceID, kind: .vod, addedAt: Date(timeIntervalSince1970: 1))
        )

        let live = try await cache.favoriteChannelSnapshots(kind: .live, sourceIDs: [sourceID])
        let vod = try await cache.favoriteChannelSnapshots(kind: .vod, sourceIDs: [sourceID])

        #expect(live.isEmpty)
        #expect(vod.map(\.name) == ["Film 42"])
    }

    @Test func deduplicatesCloudKitDuplicateFavorites() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let cache = ChannelCacheRepository.make(modelContainer: container)
        let favorites = FavoriteRepository.make(modelContainer: container)
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)

        try await cache.replaceChannels(sourceID: sourceID, kind: .live, [
            CachedChannelDTO(streamID: "dup", name: "Doppelt", groupTitle: nil, kind: .live)
        ])
        try await favorites.insertForTest(
            makeFavorite(streamID: "dup", sourceID: sourceID, kind: .live, addedAt: Date(timeIntervalSince1970: 1))
        )
        try await favorites.insertForTest(
            makeFavorite(streamID: "dup", sourceID: sourceID, kind: .live, addedAt: Date(timeIntervalSince1970: 2))
        )

        let result = try await cache.favoriteChannelSnapshots(kind: .live, sourceIDs: [sourceID])

        #expect(result.count == 1)
    }

    @Test func capsResolvableFavoritesAtLimitAcrossChunkBoundary() async throws {
        // B-472: mehr als der Deckel (500) auflösbare Favoriten müssen
        // GENAU 500 zurückgeben — der jüngste (addedAt absteigend) ist dabei, der älteste fällt
        // über den Deckel. Sichert die blockweise Auflösung: die Deckelung greift auch über die
        // 500er-Chunk-Grenze hinweg (Reihenfolge erhalten, DB-Arbeit gedeckelt).
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let cache = ChannelCacheRepository.make(modelContainer: container)
        let favorites = FavoriteRepository.make(modelContainer: container)
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)

        let count = 520
        let dtos = (0..<count).map {
            CachedChannelDTO(streamID: "f\($0)", name: "Kanal \($0)", groupTitle: nil, kind: .live)
        }
        try await cache.replaceChannels(sourceID: sourceID, kind: .live, dtos)
        for index in 0..<count {
            try await favorites.insertForTest(
                makeFavorite(
                    streamID: "f\(index)", sourceID: sourceID, kind: .live,
                    addedAt: Date(timeIntervalSince1970: Double(index))
                )
            )
        }

        let result = try await cache.favoriteChannelSnapshots(kind: .live, sourceIDs: [sourceID])
        let streamIDs = Set(result.map(\.streamID))

        #expect(result.count == 500)
        #expect(streamIDs.contains("f519")) // jüngster (addedAt = 519)
        #expect(!streamIDs.contains("f0")) // ältester fällt über den Deckel
    }
}
