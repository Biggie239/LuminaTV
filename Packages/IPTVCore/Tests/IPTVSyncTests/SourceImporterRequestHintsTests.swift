import Foundation
import SwiftData
import Testing
import IPTVModels
import IPTVProviders
@testable import IPTVSync

/// B-893: Einträge mit Anfrage-Headern werden ohne gespeicherte Adresse importiert; alle anderen
/// laufen unverändert. Die Header-Werte selbst landen in keiner Zeile des Katalogs.
struct SourceImporterRequestHintsTests {
    private let playlist = """
    #EXTM3U
    #EXTINF:-1,Mit Header
    #EXTVLCOPT:http-user-agent=GeheimerAgent
    http://host/hinted/1.ts
    #EXTINF:-1,Mit Anhang
    http://host/attached/2.ts|Referer=https://geheim.example/
    #EXTINF:-1,Ohne Header
    http://host/plain/3.ts
    """

    private func importChannels() async throws -> [CachedChannel] {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let cache = ChannelCacheRepository.make(modelContainer: container)
        let store = InMemoryCredentialStore()
        let source = SourceSnapshot(
            id: UUID(), kind: .m3uURL, displayName: "M3U",
            credentialRef: UUID(), createdAt: Date()
        )
        try seedSource(source, in: container)
        try store.save(
            credentialRef: try #require(source.credentialRef),
            secret: Data("https://provider.example/playlist.m3u".utf8)
        )
        let importer = SourceImporter(
            transport: HTTPTransport { _ in Data(playlist.utf8) }, store: store, cache: cache
        )
        _ = try await importer.import(source)
        return try ModelContext(container).fetch(FetchDescriptor<CachedChannel>())
    }

    @Test func hintedEntriesGetNoStoredAddressOthersKeepIt() async throws {
        let channels = try await importChannels()
        let byName = Dictionary(uniqueKeysWithValues: channels.map { ($0.name, $0) })
        #expect(channels.count == 3)
        #expect(byName["Mit Header"]?.streamURL == nil)
        #expect(byName["Mit Anhang"]?.streamURL == nil)
        #expect(byName["Ohne Header"]?.streamURL == "http://host/plain/3.ts")
        // Schlüssel und Endung bleiben, damit der Resolver den Eintrag wiederfindet.
        #expect(byName["Mit Header"]?.normalizedStreamKey != nil)
        #expect(byName["Mit Header"]?.containerExtension == "ts")
        #expect(byName["Mit Anhang"]?.normalizedStreamKey == ImportMapping.normalizedKey("http://host/attached/2.ts"))
    }

    @Test func noHeaderValueReachesTheCatalog() async throws {
        let channels = try await importChannels()
        for channel in channels {
            let fields = [channel.streamURL, channel.name, channel.streamID, channel.normalizedStreamKey]
            #expect(!fields.contains { $0?.contains("Geheim") == true || $0?.contains("geheim") == true })
        }
    }

    @Test func mappingKeepsEverythingButTheStoredAddress() {
        let item = ParsedM3UItem(name: "A", url: "http://host/a.ts")
        let plain = ImportMapping.m3uItem(item)
        let hinted = ImportMapping.m3uItem(item, hasRequestHints: true)
        #expect(plain.streamURL == "http://host/a.ts")
        #expect(hinted.streamURL == nil)
        #expect(hinted.streamID == plain.streamID)
        #expect(hinted.containerExtension == plain.containerExtension)
        #expect(hinted.normalizedStreamKey == plain.normalizedStreamKey)
    }
}
