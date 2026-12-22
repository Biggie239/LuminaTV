import Testing
import Foundation
import IPTVModels
@testable import IPTVSync

/// B-747 PR 1: Einzel-Lookup für die Deep-Link-Auflösung — jede `nil`-Zeile ist ein
/// Verwerfungsgrund des Links, deshalb werden die Nichttreffer genauso aufgezählt
/// wie der Treffer.
@Suite struct ChannelSnapshotLookupTests {
    @Test func findsExactMatch() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repo = ChannelCacheRepository.make(modelContainer: container)
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)
        try await repo.replaceChannels(sourceID: sourceID, [
            CachedChannelDTO(streamID: "41", name: "Nachbar", kind: .vod),
            CachedChannelDTO(streamID: "42", name: "Treffer", kind: .vod),
        ])

        let snapshot = try await repo.channelSnapshot(sourceID: sourceID, streamID: "42", kind: .vod)
        #expect(snapshot?.name == "Treffer")
        #expect(snapshot?.streamID == "42")
    }

    @Test func missesOnWrongKind() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repo = ChannelCacheRepository.make(modelContainer: container)
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)
        // Xtream vergibt Live-/VOD-/Serien-IDs in getrennten Nummernkreisen (siehe
        // `WatchProgress.kindRawValue`) — dieselbe streamID unter anderer Art darf
        // deshalb NICHT als Treffer gelten.
        try await repo.replaceChannels(sourceID: sourceID, [
            CachedChannelDTO(streamID: "42", name: "Kanal 42", kind: .live),
        ])

        let snapshot = try await repo.channelSnapshot(sourceID: sourceID, streamID: "42", kind: .vod)
        #expect(snapshot == nil)
    }

    @Test func missesOnForeignSource() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repo = ChannelCacheRepository.make(modelContainer: container)
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)
        try await repo.replaceChannels(sourceID: sourceID, [
            CachedChannelDTO(streamID: "42", name: "Film", kind: .vod),
        ])

        let snapshot = try await repo.channelSnapshot(sourceID: UUID(), streamID: "42", kind: .vod)
        #expect(snapshot == nil)
    }

    @Test func missesOnUnknownStreamID() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repo = ChannelCacheRepository.make(modelContainer: container)
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)
        try await repo.replaceChannels(sourceID: sourceID, [
            CachedChannelDTO(streamID: "42", name: "Film", kind: .vod),
        ])

        let snapshot = try await repo.channelSnapshot(sourceID: sourceID, streamID: "43", kind: .vod)
        #expect(snapshot == nil)
    }
}
