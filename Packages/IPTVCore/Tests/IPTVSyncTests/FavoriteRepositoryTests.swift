import Testing
import Foundation
import SwiftData
import IPTVModels
@testable import IPTVSync

@Suite struct FavoriteRepositoryTests {
    @Test func toggleOnInsertsEntryWithAddedAt() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repo = FavoriteRepository.make(modelContainer: container)
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)
        let before = Date()

        let isFavorite = try await repo.toggle(channelStreamID: "1", sourceID: sourceID, kind: .live)

        #expect(isFavorite)
        #expect(try await repo.isFavorite(channelStreamID: "1", sourceID: sourceID, kind: .live))
        let stored = try await repo.favorite(channelStreamID: "1", sourceID: sourceID, kind: .live)
        #expect(try #require(stored).addedAt >= before)
    }

    @Test func favoriteReturnsNilWhenNotFavorited() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repo = FavoriteRepository.make(modelContainer: container)

        #expect(try await repo.favorite(channelStreamID: "1", sourceID: UUID(), kind: .live) == nil)
    }

    @Test func toggleOffRemovesEntry() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repo = FavoriteRepository.make(modelContainer: container)
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)

        try await repo.toggle(channelStreamID: "1", sourceID: sourceID, kind: .live)
        let isFavorite = try await repo.toggle(channelStreamID: "1", sourceID: sourceID, kind: .live)

        #expect(!isFavorite)
        #expect(try await !repo.isFavorite(channelStreamID: "1", sourceID: sourceID, kind: .live))
    }

    @Test func toggleIdempotencyChainOnOffOn() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repo = FavoriteRepository.make(modelContainer: container)
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)

        let firstOn = try await repo.toggle(channelStreamID: "1", sourceID: sourceID, kind: .live)
        let off = try await repo.toggle(channelStreamID: "1", sourceID: sourceID, kind: .live)
        let secondOn = try await repo.toggle(channelStreamID: "1", sourceID: sourceID, kind: .live)

        #expect(firstOn)
        #expect(!off)
        #expect(secondOn)
        #expect(try await repo.isFavorite(channelStreamID: "1", sourceID: sourceID, kind: .live))
    }

    @Test func toggleCleansUpDuplicateEntriesInOneCall() async throws {
        // CloudKit kann auf dem synced Modell Duplikate erzeugen (kein @Attribute(.unique)
        // erlaubt, Regel 5) — zwei manuell eingefügte gleiche Einträge müssen von EINEM
        // toggle-Aufruf vollständig geräumt werden.
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repo = FavoriteRepository.make(modelContainer: container)
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)

        try await repo.insertForTest(FavoriteChannel(channelStreamID: "1", sourceID: sourceID, kind: .live))
        try await repo.insertForTest(FavoriteChannel(channelStreamID: "1", sourceID: sourceID, kind: .live))
        #expect(try await repo.matchCount(channelStreamID: "1", sourceID: sourceID, kind: .live) == 2)

        let isFavorite = try await repo.toggle(channelStreamID: "1", sourceID: sourceID, kind: .live)

        #expect(!isFavorite)
        #expect(try await repo.matchCount(channelStreamID: "1", sourceID: sourceID, kind: .live) == 0)
    }

    @Test func favoriteIsScopedToSource() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repo = FavoriteRepository.make(modelContainer: container)
        let sourceA = UUID()
        try seedSource(sourceID: sourceA, in: container)
        let sourceB = UUID()
        try seedSource(sourceID: sourceB, in: container)

        try await repo.toggle(channelStreamID: "1", sourceID: sourceA, kind: .live)

        #expect(try await repo.isFavorite(channelStreamID: "1", sourceID: sourceA, kind: .live))
        #expect(try await !repo.isFavorite(channelStreamID: "1", sourceID: sourceB, kind: .live))
    }

    @Test func favoriteIsScopedToKind() async throws {
        // Xtream vergibt Live-/VOD-/Serien-IDs in GETRENNTEN Nummernkreisen — Kanal 42, Film 42
        // und Serie 42 koexistieren in einer Quelle. Ein Favorit auf dem Live-Kanal darf Film/
        // Serie nicht mit-bestirnen, ein Entfernen sie nicht mit-räumen.
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repo = FavoriteRepository.make(modelContainer: container)
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)

        try await repo.toggle(channelStreamID: "42", sourceID: sourceID, kind: .live)
        try await repo.toggle(channelStreamID: "42", sourceID: sourceID, kind: .vod)

        #expect(try await repo.isFavorite(channelStreamID: "42", sourceID: sourceID, kind: .live))
        #expect(try await repo.isFavorite(channelStreamID: "42", sourceID: sourceID, kind: .vod))
        #expect(try await !repo.isFavorite(channelStreamID: "42", sourceID: sourceID, kind: .series))

        // Entfernen trifft nur den einen Kind — der andere bleibt Favorit.
        try await repo.toggle(channelStreamID: "42", sourceID: sourceID, kind: .live)
        #expect(try await !repo.isFavorite(channelStreamID: "42", sourceID: sourceID, kind: .live))
        #expect(try await repo.isFavorite(channelStreamID: "42", sourceID: sourceID, kind: .vod))
    }
}
