import Testing
import Foundation
import SwiftData
@testable import IPTVSync

@Suite struct ProgrammeNamePriorityTests {
    private let start = Date(timeIntervalSince1970: 1_700_000_000)

    private func feed(
        channels: [(id: String, name: String)], programmesOn channelID: String
    ) -> Data {
        let channelsXML = channels.map {
            "<channel id=\"\($0.id)\"><display-name>\($0.name)</display-name></channel>"
        }.joined()
        let programmeXML = """
            <programme channel="\(channelID)" start="20231114220000 +0000" stop="20231114230000 +0000">
            <title>Tagesschau</title></programme>
            """
        return Data("<tv>\(channelsXML)\(programmeXML)</tv>".utf8)
    }

    private func importFeed(
        _ data: Data, sourceID: UUID, container: ModelContainer
    ) async throws {
        let url = URL.temporaryDirectory.appending(path: "epg-\(UUID().uuidString).xml")
        try data.write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let cache = ChannelCacheRepository.make(modelContainer: container)
        _ = try await cache.replaceProgrammes(sourceID: sourceID, streamingFromFeeds: [url])
    }

    private func makeSource() throws -> (ModelContainer, UUID) {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)
        return (container, sourceID)
    }

    @Test func epgNameWinsOverDisplayName() async throws {
        let (container, sourceID) = try makeSource()
        try await importFeed(
            feed(channels: [(id: "bbc1", name: "BBC One")], programmesOn: "bbc1"),
            sourceID: sourceID,
            container: container
        )
        let store = ProgrammeStore(modelContainer: container)

        let result = try await store.nowNext(
            tvgID: "",
            channelNames: ["BBC One", "UK: BBC One HD"],
            sourceID: sourceID,
            at: start.addingTimeInterval(300)
        )

        #expect(result.now?.title == "Tagesschau")
    }

    @Test func displayNameAppliesWhenEPGNameMisses() async throws {
        let (container, sourceID) = try makeSource()
        try await importFeed(
            feed(channels: [(id: "sport1", name: "Sport One")], programmesOn: "sport1"),
            sourceID: sourceID,
            container: container
        )
        let store = ProgrammeStore(modelContainer: container)

        let result = try await store.nowNext(
            tvgID: "",
            channelNames: ["Gibt Es Nicht", "Sport One"],
            sourceID: sourceID,
            at: start.addingTimeInterval(300)
        )

        #expect(result.now?.title == "Tagesschau")
    }
}
