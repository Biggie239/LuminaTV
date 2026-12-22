import Testing
import Foundation
import IPTVModels
@testable import IPTVSync

@Suite struct ChannelCacheRepositoryTests {
    @Test func replaceChannelsInsertsWithCorrectSourceID() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repo = ChannelCacheRepository.make(modelContainer: container)
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)

        let dtos = [
            CachedChannelDTO(streamID: "1", name: "Das Erste", kind: .live),
            CachedChannelDTO(streamID: "2", name: "ZDF", kind: .live),
        ]
        try await repo.replaceChannels(sourceID: sourceID, dtos)

        #expect(try await repo.channelCount(sourceID: sourceID) == 2)
    }

    @Test func replaceChannelsReplacesRatherThanDuplicates() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repo = ChannelCacheRepository.make(modelContainer: container)
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)

        try await repo.replaceChannels(sourceID: sourceID, [
            CachedChannelDTO(streamID: "1", name: "Das Erste", kind: .live),
            CachedChannelDTO(streamID: "2", name: "ZDF", kind: .live),
        ])
        try await repo.replaceChannels(sourceID: sourceID, [
            CachedChannelDTO(streamID: "1", name: "Das Erste (Update)", kind: .live),
        ])

        #expect(try await repo.channelCount(sourceID: sourceID) == 1)
    }

    @Test func replaceChannelsLeavesOtherSourcesUntouched() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repo = ChannelCacheRepository.make(modelContainer: container)
        let sourceA = UUID()
        try seedSource(sourceID: sourceA, in: container)
        let sourceB = UUID()
        try seedSource(sourceID: sourceB, in: container)

        try await repo.replaceChannels(sourceID: sourceA, [
            CachedChannelDTO(streamID: "a1", name: "A1", kind: .live),
        ])
        try await repo.replaceChannels(sourceID: sourceB, [
            CachedChannelDTO(streamID: "b1", name: "B1", kind: .live),
            CachedChannelDTO(streamID: "b2", name: "B2", kind: .live),
        ])
        try await repo.replaceChannels(sourceID: sourceB, [
            CachedChannelDTO(streamID: "b3", name: "B3 (Refresh)", kind: .live),
        ])

        #expect(try await repo.channelCount(sourceID: sourceA) == 1)
        #expect(try await repo.channelCount(sourceID: sourceB) == 1)
    }

    @Test func channelCountReturnsZeroForUnknownSource() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repo = ChannelCacheRepository.make(modelContainer: container)

        #expect(try await repo.channelCount(sourceID: UUID()) == 0)
    }

    @Test func replaceChannelsPersistsAllMappedFields() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repo = ChannelCacheRepository.make(modelContainer: container)
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)

        try await repo.replaceChannels(sourceID: sourceID, [
            CachedChannelDTO(
                streamID: "42",
                name: "Sky Sport",
                logoURL: "https://example.com/logo.png",
                groupTitle: "Sport",
                tvgID: "tvg-42",
                streamURL: nil,
                kind: .vod
            ),
        ])

        let channels = try await repo.channels(sourceID: sourceID)
        let channel = try #require(channels.first)
        #expect(channel.streamID == "42")
        #expect(channel.name == "Sky Sport")
        #expect(channel.logoURL == "https://example.com/logo.png")
        #expect(channel.groupTitle == "Sport")
        #expect(channel.tvgID == "tvg-42")
        #expect(channel.streamURL == nil)
        #expect(channel.kind == .vod)
        #expect(channel.sourceID == sourceID)
    }

    @Test func replaceChannelsKindScopedLeavesOtherKindsOfSameSourceUntouched() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repo = ChannelCacheRepository.make(modelContainer: container)
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)

        try await repo.replaceChannels(sourceID: sourceID, kind: .live, [
            CachedChannelDTO(streamID: "l1", name: "Das Erste", kind: .live),
        ])
        try await repo.replaceChannels(sourceID: sourceID, kind: .vod, [
            CachedChannelDTO(streamID: "v1", name: "Der Film", kind: .vod),
        ])

        // Ein erneutes scoped Replace von .vod darf die .live-Zeile derselben Quelle nicht anfassen.
        try await repo.replaceChannels(sourceID: sourceID, kind: .vod, [
            CachedChannelDTO(streamID: "v2", name: "Neuer Film", kind: .vod),
        ])

        let channels = try await repo.channels(sourceID: sourceID)
        #expect(channels.count == 2)
        #expect(channels.contains { $0.kind == .live && $0.streamID == "l1" })
        #expect(channels.contains { $0.kind == .vod && $0.streamID == "v2" })
        #expect(!channels.contains { $0.streamID == "v1" })
    }

    @Test func replaceChannelsKindScopedIsIdempotent() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repo = ChannelCacheRepository.make(modelContainer: container)
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)

        try await repo.replaceChannels(sourceID: sourceID, kind: .series, [
            CachedChannelDTO(streamID: "s1", name: "Serie A", kind: .series),
        ])
        try await repo.replaceChannels(sourceID: sourceID, kind: .series, [
            CachedChannelDTO(streamID: "s1", name: "Serie A (Update)", kind: .series),
        ])

        let channels = try await repo.channels(sourceID: sourceID)
        #expect(channels.count == 1)
        #expect(channels.first?.name == "Serie A (Update)")
    }

    /// B-404-Regression: `replaceChannels` speichert intern in Batches (`batchSize`) statt in
    /// einem einzigen `save()` am Ende — hier mit einer kleinen `batchSize`, damit der Test
    /// mehrere Zwischen-Saves UND den nicht-vollen Rest-Batch am Ende durchläuft. Muss trotzdem
    /// exakt denselben Endzustand liefern wie ein ungebatchtes Replace (keine verlorenen/
    /// doppelten Einträge an Batch-Grenzen).
    @Test func replaceChannelsWithSmallBatchSizeStillInsertsAllEntriesExactlyOnce() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repo = ChannelCacheRepository.make(modelContainer: container)
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)

        let dtos = (0..<7).map { CachedChannelDTO(streamID: "\($0)", name: "Kanal \($0)", kind: .live) }
        try await repo.replaceChannels(sourceID: sourceID, dtos, batchSize: 2)

        let channels = try await repo.channels(sourceID: sourceID)
        #expect(channels.count == 7)
        #expect(Set(channels.map(\.streamID)) == Set((0..<7).map { "\($0)" }))
    }

    /// Analog zur ungescopten Überladung, für den kind-getrennten Pfad (Xtream VOD/Serien).
    @Test func replaceChannelsKindScopedWithSmallBatchSizeStillInsertsAllEntriesExactlyOnce() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repo = ChannelCacheRepository.make(modelContainer: container)
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)

        let dtos = (0..<7).map { CachedChannelDTO(streamID: "v\($0)", name: "Film \($0)", kind: .vod) }
        try await repo.replaceChannels(sourceID: sourceID, kind: .vod, dtos, batchSize: 2)

        let channels = try await repo.channels(sourceID: sourceID)
        #expect(channels.count == 7)
        #expect(Set(channels.map(\.streamID)) == Set((0..<7).map { "v\($0)" }))
    }

    @Test func replaceChannelsPersistsContainerExtensionRoundtrip() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repo = ChannelCacheRepository.make(modelContainer: container)
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)

        try await repo.replaceChannels(sourceID: sourceID, kind: .vod, [
            CachedChannelDTO(streamID: "v1", name: "Der Film", kind: .vod, containerExtension: "mp4"),
        ])

        let channels = try await repo.channels(sourceID: sourceID)
        #expect(channels.first?.containerExtension == "mp4")
    }

    @Test func replaceProgrammesInsertsWithCorrectSourceID() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repo = ChannelCacheRepository.make(modelContainer: container)
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)
        let start = Date()

        try await repo.replaceProgrammes(sourceID: sourceID, [
            CachedProgrammeDTO(channelTvgID: "tvg-1", title: "Tagesschau", start: start, stop: start.addingTimeInterval(900)),
        ])

        let programmes = try await repo.programmes(sourceID: sourceID)
        #expect(programmes.count == 1)
        #expect(programmes.first?.sourceID == sourceID)
    }

    @Test func replaceProgrammesReplacesRatherThanDuplicates() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repo = ChannelCacheRepository.make(modelContainer: container)
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)
        let start = Date()

        try await repo.replaceProgrammes(sourceID: sourceID, [
            CachedProgrammeDTO(channelTvgID: "tvg-1", title: "Alt", start: start, stop: start.addingTimeInterval(900)),
            CachedProgrammeDTO(channelTvgID: "tvg-2", title: "Alt 2", start: start, stop: start.addingTimeInterval(900)),
        ])
        try await repo.replaceProgrammes(sourceID: sourceID, [
            CachedProgrammeDTO(channelTvgID: "tvg-1", title: "Neu", start: start, stop: start.addingTimeInterval(900)),
        ])

        let programmes = try await repo.programmes(sourceID: sourceID)
        #expect(programmes.count == 1)
        #expect(programmes.first?.title == "Neu")
    }

    @Test func replaceProgrammesLeavesOtherSourcesUntouched() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repo = ChannelCacheRepository.make(modelContainer: container)
        let sourceA = UUID()
        try seedSource(sourceID: sourceA, in: container)
        let sourceB = UUID()
        try seedSource(sourceID: sourceB, in: container)
        let start = Date()

        try await repo.replaceProgrammes(sourceID: sourceA, [
            CachedProgrammeDTO(channelTvgID: "tvg-a", title: "A", start: start, stop: start.addingTimeInterval(900)),
        ])
        try await repo.replaceProgrammes(sourceID: sourceB, [
            CachedProgrammeDTO(channelTvgID: "tvg-b", title: "B", start: start, stop: start.addingTimeInterval(900)),
        ])

        #expect(try await repo.programmes(sourceID: sourceA).count == 1)
        #expect(try await repo.programmes(sourceID: sourceB).count == 1)
    }

    /// Kind-getrennte Zähler: gemischter Cache mit 2× .live, 3× .vod, 1× .series für
    /// Quelle A und 1× .live für Quelle B — erwartet exakte Counts pro (sourceID, kind).
    @Test func channelCountKindScopedCountsCorrectly() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repo = ChannelCacheRepository.make(modelContainer: container)
        let sourceA = UUID()
        try seedSource(sourceID: sourceA, in: container)
        let sourceB = UUID()
        try seedSource(sourceID: sourceB, in: container)

        // Quelle A: 2× .live
        try await repo.replaceChannels(sourceID: sourceA, kind: .live, [
            CachedChannelDTO(streamID: "a-l1", name: "Das Erste", kind: .live),
            CachedChannelDTO(streamID: "a-l2", name: "ZDF", kind: .live)
        ])

        // Quelle A: 3× .vod
        try await repo.replaceChannels(sourceID: sourceA, kind: .vod, [
            CachedChannelDTO(streamID: "a-v1", name: "Film 1", kind: .vod),
            CachedChannelDTO(streamID: "a-v2", name: "Film 2", kind: .vod),
            CachedChannelDTO(streamID: "a-v3", name: "Film 3", kind: .vod)
        ])

        // Quelle A: 1× .series
        try await repo.replaceChannels(sourceID: sourceA, kind: .series, [
            CachedChannelDTO(streamID: "a-s1", name: "Serie A", kind: .series)
        ])

        // Quelle B: 1× .live
        try await repo.replaceChannels(sourceID: sourceB, kind: .live, [
            CachedChannelDTO(streamID: "b-l1", name: "BBC", kind: .live)
        ])

        // Kind-getrennte Zähler validieren
        #expect(try await repo.channelCount(sourceID: sourceA, kind: .live) == 2)
        #expect(try await repo.channelCount(sourceID: sourceA, kind: .vod) == 3)
        #expect(try await repo.channelCount(sourceID: sourceA, kind: .series) == 1)
        #expect(try await repo.channelCount(sourceID: sourceB, kind: .live) == 1)
        #expect(try await repo.channelCount(sourceID: sourceB, kind: .vod) == 0)
        #expect(try await repo.channelCount(sourceID: sourceB, kind: .series) == 0)
    }

    /// B-403-Regression: Quellen-Löschung muss Kanäle UND Programme räumen, sonst zeigen
    /// Home/Grids/Live weiter Geister-Einträge der gelöschten Quelle (`CachedChannel`/
    /// `CachedProgramme` hängen nur lose über `sourceID`, kein Cascade-Delete). Quelle B bleibt
    /// dabei unangetastet — Kanäle UND Programme.
    @Test func removeAllClearsChannelsAndProgrammesForSourceOnly() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repo = ChannelCacheRepository.make(modelContainer: container)
        let sourceA = UUID()
        try seedSource(sourceID: sourceA, in: container)
        let sourceB = UUID()
        try seedSource(sourceID: sourceB, in: container)
        let start = Date()

        try await repo.replaceChannels(sourceID: sourceA, [
            CachedChannelDTO(streamID: "a1", name: "A1", kind: .live)
        ])
        try await repo.replaceProgrammes(sourceID: sourceA, [
            CachedProgrammeDTO(channelTvgID: "tvg-a", title: "A", start: start, stop: start.addingTimeInterval(900))
        ])
        try await repo.replaceChannels(sourceID: sourceB, [
            CachedChannelDTO(streamID: "b1", name: "B1", kind: .live)
        ])
        try await repo.replaceProgrammes(sourceID: sourceB, [
            CachedProgrammeDTO(channelTvgID: "tvg-b", title: "B", start: start, stop: start.addingTimeInterval(900))
        ])

        try await repo.removeAll(sourceID: sourceA)

        #expect(try await repo.channelCount(sourceID: sourceA) == 0)
        #expect(try await repo.programmes(sourceID: sourceA).isEmpty)
        #expect(try await repo.channelCount(sourceID: sourceB) == 1)
        #expect(try await repo.programmes(sourceID: sourceB).count == 1)
    }
}
