import Testing
import Foundation
import IPTVEPG
import IPTVModels
import IPTVProviders
@testable import IPTVSync

@Suite struct EPGChannelIDTests {
    @Test func normalizesM3UAndXtreamIDs() {
        let m3u = ParsedM3UItem(
            name: "Das Erste",
            url: "http://host/stream/1.ts",
            tvgID: "  DAS.ERSTE.DE  "
        )
        let xtream = XtreamLiveStream(
            num: 1,
            name: "BBC One",
            streamType: "live",
            streamID: 101,
            streamIcon: nil,
            epgChannelID: "  BBC1.UK  ",
            categoryID: nil,
            tvArchive: nil,
            tvArchiveDuration: nil
        )

        #expect(ImportMapping.m3uItem(m3u).tvgID == "das.erste.de")
        #expect(ImportMapping.xtreamLive(xtream).tvgID == "bbc1.uk")
        #expect(LiveProgrammeLayout.queryTVGID("  Das.Erste.DE  ") == "das.erste.de")
        #expect(LiveProgrammeLayout.queryTVGID("   ") == nil)
    }

    @Test func programmeStoreMatchesTheCanonicalID() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let cache = ChannelCacheRepository.make(modelContainer: container)
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)
        let start = Date(timeIntervalSince1970: 1_700_000_000)

        try await cache.replaceProgrammes(sourceID: sourceID, [
            CachedProgrammeDTO(
                channelTvgID: "  DAS.ERSTE.DE  ",
                title: "Tagesschau",
                start: start,
                stop: start.addingTimeInterval(900)
            )
        ])

        let store = ProgrammeStore(modelContainer: container)
        let result = try await store.nowNext(
            tvgID: "das.erste.de",
            sourceID: sourceID,
            at: start.addingTimeInterval(300)
        )

        #expect(result.now?.title == "Tagesschau")
    }
}
