import Testing
import SwiftData
import Foundation
import IPTVModels
@testable import IPTVSync

@Suite struct CacheModelTests {

    /// In-Memory-Context über eine explizite Typliste (kein CloudKit im Test).
    private func inMemoryContext(_ types: any PersistentModel.Type...) throws -> ModelContext {
        let schema = Schema(types)
        let config = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
        return ModelContext(try ModelContainer(for: schema, configurations: config))
    }

    @Test func cachedChannelRoundtrip() throws {
        let ctx = try inMemoryContext(CachedChannel.self)
        let sourceID = UUID()
        ctx.insert(
            CachedChannel(
                streamID: "vod-1",
                name: "Mein Kanal",
                logoURL: "https://example.com/logo.png",
                groupTitle: "Sport",
                tvgID: "tvg-1",
                streamURL: "https://example.com/stream.m3u8",
                kind: .vod,
                sourceID: sourceID
            )
        )
        try ctx.save()

        let fetched = try ctx.fetch(FetchDescriptor<CachedChannel>())
        #expect(fetched.count == 1)
        let channel = try #require(fetched.first)
        #expect(channel.streamID == "vod-1")
        #expect(channel.name == "Mein Kanal")
        #expect(channel.logoURL == "https://example.com/logo.png")
        #expect(channel.groupTitle == "Sport")
        #expect(channel.tvgID == "tvg-1")
        #expect(channel.streamURL == "https://example.com/stream.m3u8")
        #expect(channel.kind == .vod)
        #expect(channel.sourceID == sourceID)
    }

    @Test func cachedProgrammeRoundtrip() throws {
        let ctx = try inMemoryContext(CachedProgramme.self)
        let start = Date()
        let stop = start.addingTimeInterval(3600)
        ctx.insert(
            CachedProgramme(
                channelTvgID: "tvg-1",
                title: "Abendnachrichten",
                desc: "Die wichtigsten Meldungen des Tages",
                start: start,
                stop: stop
            )
        )
        try ctx.save()

        let fetched = try ctx.fetch(FetchDescriptor<CachedProgramme>())
        #expect(fetched.count == 1)
        let programme = try #require(fetched.first)
        #expect(programme.channelTvgID == "tvg-1")
        #expect(programme.title == "Abendnachrichten")
        #expect(programme.desc == "Die wichtigsten Meldungen des Tages")
        #expect(programme.start == start)
        #expect(programme.stop == stop)
    }
}
