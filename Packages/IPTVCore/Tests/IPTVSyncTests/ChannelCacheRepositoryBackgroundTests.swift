import Testing
import Foundation
import IPTVModels
@testable import IPTVSync

@Suite struct ChannelCacheRepositoryBackgroundTests {
    @Test func readsPreparedLiveGroups() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let writer = ChannelCacheRepository.make(modelContainer: container)
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)

        try await writer.replaceChannels(sourceID: sourceID, kind: .live, [
            CachedChannelDTO(streamID: "l1", name: "Das Erste", groupTitle: "DE", kind: .live),
        ])

        let reader = await ChannelCacheRepository.makeBackground(modelContainer: container)
        let groups = try await reader.liveGroups(sourceIDs: [sourceID], locks: .off)

        #expect(groups == [ChannelGroupSummary(sourceID: sourceID, groupTitle: "DE", channelCount: 1)])
    }
}
