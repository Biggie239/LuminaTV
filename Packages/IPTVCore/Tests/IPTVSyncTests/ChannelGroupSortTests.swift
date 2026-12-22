import Testing
import Foundation
import SwiftData
import IPTVModels
@testable import IPTVSync

/// Sortierung der Kanal-/Titel-Fenster (`CatalogSortOrder`, B-439/B-578) — aus
/// `ChannelGroupDirectoryTests.swift` herausgelöst, als B-578 die vierte Sortierrichtung ergänzte
/// und die Datei die SwiftLint-Grenze für die Typlänge riss. Passt zur dort dokumentierten Regel
/// „eine Verantwortung pro Datei"; die Tests selbst sind unverändert übernommen.
@Suite struct ChannelGroupSortTests {
    @Test func channelsSortByNameAndRecentlyAdded() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repo = ChannelCacheRepository.make(modelContainer: container)
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)
        // Import-Reihenfolge (importOrder 0/1/2) weicht bewusst von der alphabetischen ab.
        try await repo.replaceChannels(sourceID: sourceID, kind: .vod, [
            CachedChannelDTO(streamID: "c", name: "Charlie", groupTitle: "Filme", kind: .vod),
            CachedChannelDTO(streamID: "a", name: "Alpha", groupTitle: "Filme", kind: .vod),
            CachedChannelDTO(streamID: "b", name: "Bravo", groupTitle: "Filme", kind: .vod),
        ])
        func names(_ sort: CatalogSortOrder) async throws -> [String] {
            try await repo.channels(
                sourceID: sourceID, kind: .vod, groupTitle: "Filme", limit: 10, sort: sort
            ).map(\.name)
        }
        #expect(try await names(.nameAsc) == ["Alpha", "Bravo", "Charlie"])
        #expect(try await names(.nameDesc) == ["Charlie", "Bravo", "Alpha"])
        // B-708: Ohne Datum beginnt „Neueste zuerst" beim ERSTEN Playlist-Eintrag (Charlie,
        // Position 0) — die feste Annahme lautet, dass ein Anbieter oben anhängt.
        #expect(try await names(.recentlyAdded) == ["Charlie", "Alpha", "Bravo"])
        // „Älteste zuerst" beginnt entsprechend beim letzten Eintrag. Der Name-Tie-Break bleibt in
        // beiden Richtungen aufsteigend, damit die Reihenfolge bei gleichem Zähler deterministisch
        // ist (deshalb NICHT einfach die umgedrehte Liste von oben).
        #expect(try await names(.oldestAdded) == ["Bravo", "Alpha", "Charlie"])
    }

    @Test func channelsRecentlyAddedPaginatesOverSortedWindow() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repo = ChannelCacheRepository.make(modelContainer: container)
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)
        try await repo.replaceChannels(sourceID: sourceID, kind: .vod, [
            CachedChannelDTO(streamID: "c", name: "Charlie", groupTitle: "Filme", kind: .vod),
            CachedChannelDTO(streamID: "a", name: "Alpha", groupTitle: "Filme", kind: .vod),
            CachedChannelDTO(streamID: "b", name: "Bravo", groupTitle: "Filme", kind: .vod),
        ])
        // Fenster (offset 1, limit 1) über die recentlyAdded-Ordnung [Bravo, Alpha, Charlie] → Alpha.
        let page = try await repo.channels(
            sourceID: sourceID, kind: .vod, groupTitle: "Filme", limit: 1, offset: 1, sort: .recentlyAdded
        ).map(\.name)
        #expect(page == ["Alpha"])
    }
}
