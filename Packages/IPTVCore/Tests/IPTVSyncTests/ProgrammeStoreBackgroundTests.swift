import Testing
import Foundation
import IPTVModels
@testable import IPTVSync

@Suite struct ProgrammeStoreBackgroundTests {
    @Test func readsNowNext() async throws {
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let cache = ChannelCacheRepository.make(modelContainer: container)
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)

        try await cache.replaceProgrammes(sourceID: sourceID, [
            CachedProgrammeDTO(
                channelTvgID: "tvg-1", title: "Tagesschau", start: start,
                stop: start.addingTimeInterval(900)
            ),
        ])

        let store = await ProgrammeStore.makeBackground(modelContainer: container)
        let result = try await store.nowNext(
            tvgID: "tvg-1", sourceID: sourceID, at: start.addingTimeInterval(300)
        )

        #expect(result.now?.title == "Tagesschau")
    }
}
