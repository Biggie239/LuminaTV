import Testing
import Foundation
import IPTVModels
import IPTVProviders
@testable import IPTVSync

private let xtreamAuthSuccessJSON = """
{
  "user_info": { "username": "demo_user", "auth": 1, "status": "Active", "exp_date": "1893456000", "is_trial": "0" },
  "server_info": { "url": "provider.example", "port": "8080", "https_port": "8443", "server_protocol": "http" }
}
"""

private let xtreamLiveStreamsJSON = """
[
  {
    "num": 1, "name": "BBC One", "stream_type": "live", "stream_id": 101,
    "stream_icon": "https://example.com/bbc.png", "epg_channel_id": "bbc1.uk",
    "category_id": "1", "tv_archive": 1, "tv_archive_duration": 48
  }
]
"""

// Bewusst weit in der Zukunft: Diese allgemeinen Importtests prüfen nicht die B-788-Aufbewahrung.
private let xmltvSampleXML = """
<tv>
  <programme start="20990701120000 +0200" stop="20990701130000 +0200" channel="bbc1.uk">
    <title>Tagesschau</title>
    <desc>Die Nachrichten des Tages</desc>
  </programme>
  <programme start="20990701130000 +0200" stop="20990701140000 +0200" channel="bbc1.uk">
    <title>Wetter</title>
  </programme>
</tv>
"""

@Suite struct SourceImporterEPGTests {
    private func xmltvDate(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyyMMddHHmmss Z"
        return formatter.string(from: date)
    }

    private func makeSnapshot(credentialRef: UUID? = UUID()) -> SourceSnapshot {
        SourceSnapshot(id: UUID(), kind: .xtream, displayName: "Xtream-Quelle", credentialRef: credentialRef, createdAt: Date())
    }

    private func makePayload() -> XtreamCredentialPayload {
        XtreamCredentialPayload(host: "provider.example", port: 8080, username: "demo_user", password: "secret", https: false)
    }

    private func stubTransport(routes: [String: Data], xmltv: Data? = nil, authFixture: Data) -> HTTPTransport {
        HTTPTransport { url in
            if url.path == "/xmltv.php" {
                guard let xmltv else { throw URLError(.fileDoesNotExist) }
                return xmltv
            }
            let components = URLComponents(url: url, resolvingAgainstBaseURL: false)
            let action = components?.queryItems?.first(where: { $0.name == "action" })?.value
            if let action, let data = routes[action] { return data }
            if action == nil { return authFixture }
            throw URLError(.fileDoesNotExist)
        }
    }

    @Test func importXtreamWithEPGStoresProgrammesWithSourceID() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let cache = ChannelCacheRepository.make(modelContainer: container)
        let store = InMemoryCredentialStore()
        let source = makeSnapshot()
        try seedSource(source, in: container)
        try store.save(credentialRef: try #require(source.credentialRef), secret: try makePayload().encoded())

        let transport = stubTransport(
            routes: ["get_live_streams": Data(xtreamLiveStreamsJSON.utf8)],
            xmltv: Data(xmltvSampleXML.utf8),
            authFixture: Data(xtreamAuthSuccessJSON.utf8)
        )
        let importer = SourceImporter(transport: transport, store: store, cache: cache)

        let summary = try await importer.import(source)

        #expect(summary.channelCount == 1)
        #expect(summary.programmeCount == 2)
        #expect(summary.epgSkipped == false)
        #expect(!summary.partialFailures.contains(.epg))

        let programmes = try await cache.programmes(sourceID: source.id)
        #expect(programmes.count == 2)
        #expect(programmes.allSatisfy { $0.sourceID == source.id })
        #expect(programmes.contains { $0.title == "Tagesschau" })
    }

    /// B-878 B1: Behalten werden kommende Sendungen und solche, die vor höchstens 12 Stunden
    /// geendet haben; ältere entfallen (vorher, B-788: nur laufende und kommende).
    @Test func importXtreamKeepsTheLastTwelveHoursAndTheFuture() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let cache = ChannelCacheRepository.make(modelContainer: container)
        let store = InMemoryCredentialStore()
        let source = makeSnapshot()
        try seedSource(source, in: container)
        try store.save(
            credentialRef: try #require(source.credentialRef), secret: try makePayload().encoded()
        )
        let now = Date.now
        let xml = """
        <tv>
          <programme start="\(xmltvDate(now.addingTimeInterval(-14 * 3_600)))" \
                     stop="\(xmltvDate(now.addingTimeInterval(-13 * 3_600)))" channel="bbc1.uk">
            <title>Zu alt</title>
          </programme>
          <programme start="\(xmltvDate(now.addingTimeInterval(-7_200)))" \
                     stop="\(xmltvDate(now.addingTimeInterval(-3_600)))" channel="bbc1.uk">
            <title>Vor einer Stunde</title>
          </programme>
          <programme start="\(xmltvDate(now.addingTimeInterval(3_600)))" \
                     stop="\(xmltvDate(now.addingTimeInterval(7_200)))" channel="bbc1.uk">
            <title>Zukunft</title>
          </programme>
        </tv>
        """
        let transport = stubTransport(
            routes: ["get_live_streams": Data(xtreamLiveStreamsJSON.utf8)],
            xmltv: Data(xml.utf8), authFixture: Data(xtreamAuthSuccessJSON.utf8)
        )

        let summary = try await SourceImporter(
            transport: transport, store: store, cache: cache
        ).import(source)

        #expect(summary.programmeCount == 2)
        #expect(
            // Die Lesereihenfolge ist nicht zugesagt (CI-Lauf PR #669) — sortiert vergleichen.
            try await cache.programmes(sourceID: source.id).map(\.title).sorted() == ["Vor einer Stunde", "Zukunft"]
        )
    }

    @Test func importXtreamKeepsChannelsWhenEPGFetchFails() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let cache = ChannelCacheRepository.make(modelContainer: container)
        let store = InMemoryCredentialStore()
        let source = makeSnapshot()
        try seedSource(source, in: container)
        try store.save(credentialRef: try #require(source.credentialRef), secret: try makePayload().encoded())

        // Kein xmltv-Fixture hinterlegt → EPG-Fetch wirft (fileDoesNotExist), Kanäle bleiben trotzdem.
        let transport = stubTransport(
            routes: ["get_live_streams": Data(xtreamLiveStreamsJSON.utf8)],
            xmltv: nil,
            authFixture: Data(xtreamAuthSuccessJSON.utf8)
        )
        let importer = SourceImporter(transport: transport, store: store, cache: cache)

        let summary = try await importer.import(source)

        #expect(summary.channelCount == 1)
        #expect(summary.programmeCount == 0)
        #expect(summary.epgSkipped == true)
        #expect(summary.partialFailures.contains(.epg))

        // Kanäle müssen trotz EPG-Fehlschlag im Cache stehen — import(_:) darf hier NICHT werfen.
        #expect(try await cache.channelCount(sourceID: source.id) == 1)
    }

    @Test func importXtreamKeepsChannelsWhenEPGIsMalformed() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let cache = ChannelCacheRepository.make(modelContainer: container)
        let store = InMemoryCredentialStore()
        let source = makeSnapshot()
        try seedSource(source, in: container)
        try store.save(credentialRef: try #require(source.credentialRef), secret: try makePayload().encoded())

        let transport = stubTransport(
            routes: ["get_live_streams": Data(xtreamLiveStreamsJSON.utf8)],
            xmltv: Data("<tv><programme".utf8), // kaputtes XML
            authFixture: Data(xtreamAuthSuccessJSON.utf8)
        )
        let importer = SourceImporter(transport: transport, store: store, cache: cache)

        let summary = try await importer.import(source)

        #expect(summary.channelCount == 1)
        #expect(summary.epgSkipped == true)
        #expect(summary.partialFailures.contains(.epg))
        #expect(try await cache.channelCount(sourceID: source.id) == 1)
    }

    @Test func importXtreamEPGUsesFileDownloadPathWhenAvailable() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let cache = ChannelCacheRepository.make(modelContainer: container)
        let store = InMemoryCredentialStore()
        let source = makeSnapshot()
        try seedSource(source, in: container)
        try store.save(credentialRef: try #require(source.credentialRef), secret: try makePayload().encoded())

        // Produktionspfad: downloadFile liefert eine Datei-URL, das EPG wird von Platte gestreamt —
        // der data-Pfad darf für xmltv.php gar nicht erst angefragt werden.
        let base = stubTransport(
            routes: ["get_live_streams": Data(xtreamLiveStreamsJSON.utf8)],
            xmltv: nil,
            authFixture: Data(xtreamAuthSuccessJSON.utf8)
        )
        let transport = HTTPTransport(
            data: base.data,
            downloadFile: { url in
                guard url.path == "/xmltv.php" else { throw URLError(.unsupportedURL) }
                let fileURL = FileManager.default.temporaryDirectory
                    .appendingPathComponent("epg-test-\(UUID().uuidString).xml")
                try Data(xmltvSampleXML.utf8).write(to: fileURL)
                return fileURL
            }
        )
        let importer = SourceImporter(transport: transport, store: store, cache: cache)

        let summary = try await importer.import(source)

        #expect(summary.programmeCount == 2)
        #expect(summary.epgSkipped == false)
        #expect(try await cache.programmes(sourceID: source.id).count == 2)
    }

    @Test func importXtreamKeepsOldEPGWhenDownloadFails() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let cache = ChannelCacheRepository.make(modelContainer: container)
        let store = InMemoryCredentialStore()
        let source = makeSnapshot()
        try seedSource(source, in: container)
        try store.save(credentialRef: try #require(source.credentialRef), secret: try makePayload().encoded())

        // Erster Import: EPG erfolgreich → 2 Sendungen im Cache.
        let workingTransport = stubTransport(
            routes: ["get_live_streams": Data(xtreamLiveStreamsJSON.utf8)],
            xmltv: Data(xmltvSampleXML.utf8),
            authFixture: Data(xtreamAuthSuccessJSON.utf8)
        )
        _ = try await SourceImporter(transport: workingTransport, store: store, cache: cache).import(source)
        #expect(try await cache.programmes(sourceID: source.id).count == 2)

        // Zweiter Import: Kanäle ok, aber EPG-DOWNLOAD scheitert (offline) — der alte, intakte
        // Programmführer darf dabei NICHT weggeworfen werden (am Cache wurde nichts angefasst).
        let offlineEPGTransport = stubTransport(
            routes: ["get_live_streams": Data(xtreamLiveStreamsJSON.utf8)],
            xmltv: nil,
            authFixture: Data(xtreamAuthSuccessJSON.utf8)
        )
        let summary = try await SourceImporter(transport: offlineEPGTransport, store: store, cache: cache).import(source)

        #expect(summary.epgSkipped == true)
        #expect(summary.partialFailures.contains(.epg))
        #expect(try await cache.programmes(sourceID: source.id).count == 2)
    }

    @Test func importXtreamCleansUpPartiallyStreamedEPGOnFailure() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let cache = ChannelCacheRepository.make(modelContainer: container)
        let store = InMemoryCredentialStore()
        let source = makeSnapshot()
        try seedSource(source, in: container)
        try store.save(credentialRef: try #require(source.credentialRef), secret: try makePayload().encoded())

        // Abgeschnittener Feed: EINE valide Sendung, dann Abbruch — der Streaming-Import hat sie
        // schon eingefügt, bevor der Parser wirft. Der Import darf keinen halben EPG-Stand hinterlassen.
        let truncatedXMLTV = """
        <tv>
          <programme start="20990701120000 +0200" stop="20990701130000 +0200" channel="bbc1.uk">
            <title>Tagesschau</title>
          </programme>
          <programme start="20990701130000
        """
        let transport = stubTransport(
            routes: ["get_live_streams": Data(xtreamLiveStreamsJSON.utf8)],
            xmltv: Data(truncatedXMLTV.utf8),
            authFixture: Data(xtreamAuthSuccessJSON.utf8)
        )
        let importer = SourceImporter(transport: transport, store: store, cache: cache)

        let summary = try await importer.import(source)

        #expect(summary.epgSkipped == true)
        #expect(summary.partialFailures.contains(.epg))
        #expect(try await cache.channelCount(sourceID: source.id) == 1)
        // Kein lückenhafter Programmführer: die halb importierte Sendung wurde weggeräumt.
        #expect(try await cache.programmes(sourceID: source.id).isEmpty)
    }

    @Test func importXtreamEPGReplacesRatherThanDuplicatesOnRepeatedImport() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let cache = ChannelCacheRepository.make(modelContainer: container)
        let store = InMemoryCredentialStore()
        let source = makeSnapshot()
        try seedSource(source, in: container)
        try store.save(credentialRef: try #require(source.credentialRef), secret: try makePayload().encoded())

        let transport = stubTransport(
            routes: ["get_live_streams": Data(xtreamLiveStreamsJSON.utf8)],
            xmltv: Data(xmltvSampleXML.utf8),
            authFixture: Data(xtreamAuthSuccessJSON.utf8)
        )
        let importer = SourceImporter(transport: transport, store: store, cache: cache)

        _ = try await importer.import(source)
        let secondSummary = try await importer.import(source)

        #expect(secondSummary.programmeCount == 2)
        #expect(try await cache.programmes(sourceID: source.id).count == 2)
    }
}
