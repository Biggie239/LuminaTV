import Foundation
import IPTVModels
import Testing
import SwiftData
@testable import IPTVSync

@Suite struct ProgrammeStoreNormalizationTests {
    @Test func nowNextReadsLegacyUnnormalizedCacheKey() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)
        let requestedID = "  DAS.ERSTE.DE  "
        let start = Date(timeIntervalSince1970: 1_735_689_600)
        let store = ProgrammeStore(modelContainer: container)
        try await store.insertForTest(CachedProgramme(
            channelTvgID: requestedID, title: "Tagesschau", start: start,
            stop: start.addingTimeInterval(900), sourceID: sourceID
        ))

        let result = try await store.nowNext(
            tvgID: requestedID, sourceID: sourceID, at: start.addingTimeInterval(60)
        )

        #expect(result.now?.title == "Tagesschau")
    }

    @Test func liveChannelRefreshMigratesLegacyProgrammeIDsBeforeEPGFailure() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)
        let legacyID = "  DAS.ERSTE.DE  "
        let canonicalID = "das.erste.de"
        let start = Date(timeIntervalSince1970: 1_735_689_600)
        let context = ModelContext(container)
        context.insert(CachedChannel(
            streamID: "1", name: "Das Erste", tvgID: legacyID,
            streamURL: "https://example.invalid/live", kind: .live, sourceID: sourceID
        ))
        context.insert(CachedProgramme(
            channelTvgID: legacyID, title: "Tagesschau", start: start,
            stop: start.addingTimeInterval(900), sourceID: sourceID
        ))
        try context.save()

        let cache = ChannelCacheRepository.make(modelContainer: container)
        try await cache.replaceChannels(sourceID: sourceID, kind: .live, [
            CachedChannelDTO(
                streamID: "1", name: "Das Erste", tvgID: canonicalID,
                streamURL: "https://example.invalid/live", kind: .live
            )
        ])

        let store = ProgrammeStore(modelContainer: container)
        let result = try await store.nowNext(
            tvgID: canonicalID, sourceID: sourceID, at: start.addingTimeInterval(60)
        )
        #expect(result.now?.title == "Tagesschau")
    }

    @Test func liveChannelRefreshMigratesLegacyProgrammeIDsInBatches() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)
        let legacyID = "  DAS.ERSTE.DE  "
        let context = ModelContext(container)
        context.insert(CachedChannel(
            streamID: "1", name: "Das Erste", tvgID: legacyID,
            streamURL: "https://example.invalid/live", kind: .live, sourceID: sourceID
        ))
        let start = Date(timeIntervalSince1970: 1_735_689_600)
        for index in 0 ... 2_000 {
            let programmeStart = start.addingTimeInterval(TimeInterval(index * 900))
            context.insert(CachedProgramme(
                channelTvgID: legacyID, title: "Sendung \(index)", start: programmeStart,
                stop: programmeStart.addingTimeInterval(900), sourceID: sourceID
            ))
        }
        try context.save()

        let cache = ChannelCacheRepository.make(modelContainer: container)
        try await cache.replaceChannels(sourceID: sourceID, kind: .live, [
            CachedChannelDTO(
                streamID: "1", name: "Das Erste", tvgID: "das.erste.de",
                streamURL: "https://example.invalid/live", kind: .live
            )
        ])

        let verificationContext = ModelContext(container)
        let rawIDDescriptor = FetchDescriptor<CachedProgramme>(
            predicate: #Predicate<CachedProgramme> {
                $0.channelTvgID == legacyID && $0.sourceID == sourceID
            }
        )
        #expect(try verificationContext.fetch(rawIDDescriptor).isEmpty)
    }

    @Test func liveChannelRefreshScansLegacyChannelsInBatches() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)
        let legacyID = "  DAS.ERSTE.DE  "
        let context = ModelContext(container)
        let start = Date(timeIntervalSince1970: 1_735_689_600)
        for index in 0 ... 2_000 {
            let isLegacyChannel = index == 2_000
            context.insert(CachedChannel(
                streamID: "\(index)", name: "Sender \(index)",
                tvgID: isLegacyChannel ? legacyID : "channel-\(index)",
                streamURL: "https://example.invalid/live/\(index)", kind: .live,
                sourceID: sourceID, importOrder: index
            ))
        }
        context.insert(CachedProgramme(
            channelTvgID: legacyID, title: "Tagesschau", start: start,
            stop: start.addingTimeInterval(900), sourceID: sourceID
        ))
        try context.save()

        let cache = ChannelCacheRepository.make(modelContainer: container)
        try await cache.replaceChannels(sourceID: sourceID, kind: .live, [
            CachedChannelDTO(
                streamID: "1", name: "Das Erste", tvgID: "das.erste.de",
                streamURL: "https://example.invalid/live", kind: .live
            )
        ])

        let verificationContext = ModelContext(container)
        let rawIDDescriptor = FetchDescriptor<CachedProgramme>(
            predicate: #Predicate<CachedProgramme> {
                $0.channelTvgID == legacyID && $0.sourceID == sourceID
            }
        )
        #expect(try verificationContext.fetch(rawIDDescriptor).isEmpty)
    }
}
