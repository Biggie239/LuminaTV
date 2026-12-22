import Testing
import SwiftData
import Foundation
import IPTVModels
@testable import IPTVSync

@Suite struct ModelContainerFactoryTests {
    @Test func inMemoryContainerHoldsAllSyncedTypes() throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let ctx = ModelContext(container)
        ctx.insert(Source(kind: .m3uURL, displayName: "A"))
        ctx.insert(FavoriteChannel(channelStreamID: "1"))
        ctx.insert(WatchProgress(streamID: "2"))
        ctx.insert(ChannelOverride(channelStreamID: "3"))
        try ctx.save()

        #expect(try ctx.fetchCount(FetchDescriptor<Source>()) == 1)
        #expect(try ctx.fetchCount(FetchDescriptor<FavoriteChannel>()) == 1)
        #expect(try ctx.fetchCount(FetchDescriptor<WatchProgress>()) == 1)
        #expect(try ctx.fetchCount(FetchDescriptor<ChannelOverride>()) == 1)
    }

    @Test func inMemoryContainerHoldsLocalCacheTypes() throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let ctx = ModelContext(container)
        ctx.insert(CachedChannel(streamID: "1", name: "Kanal"))
        ctx.insert(
            CachedProgramme(channelTvgID: "tvg-1", title: "Sendung", start: Date(), stop: Date())
        )
        try ctx.save()

        #expect(try ctx.fetchCount(FetchDescriptor<CachedChannel>()) == 1)
        #expect(try ctx.fetchCount(FetchDescriptor<CachedProgramme>()) == 1)
    }
}
