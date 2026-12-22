import Testing
import Foundation
import IPTVModels
import IPTVProviders
@testable import IPTVSync

/// Synchroner, threadsicherer Sammler für `ImportProgressEvent`s — `onEvent` feuert direkt aus
/// dem Import-Aufrufstack heraus (kein `await`), daher genügt ein `NSLock` statt eines Actors:
/// ein Actor würde die Reihenfolge durch neu geplante Kind-Tasks nicht mehr garantieren.
private final class EventCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var events: [ImportProgressEvent] = []

    func record(_ event: ImportProgressEvent) {
        lock.lock()
        defer { lock.unlock() }
        events.append(event)
    }

    func snapshot() -> [ImportProgressEvent] {
        lock.lock()
        defer { lock.unlock() }
        return events
    }
}

// MARK: - M3U-Fixtures (analog zu SourceImporterM3UTests)

private let sampleM3UWithEPG = """
#EXTM3U url-tvg="http://epg.example/guide.xml"
#EXTINF:-1 tvg-id="das.de" group-title="DE",Das Erste
http://host/stream/1.ts
"""

// Bewusst weit in der Zukunft: Die Fortschrittstests prüfen nicht die B-788-Aufbewahrung.
private let sampleXMLTV = """
<tv>
  <programme start="20990702120000 +0200" stop="20990702130000 +0200" channel="das.de">
    <title>Tagesschau</title>
  </programme>
  <programme start="20990702130000 +0200" stop="20990702140000 +0200" channel="das.de">
    <title>Wetter</title>
  </programme>
</tv>
"""

private let sampleM3UWithoutEPG = """
#EXTM3U
#EXTINF:-1 tvg-id="das.de" group-title="DE",Das Erste
http://host/stream/1.ts
#EXTINF:-1 tvg-id="zdf.de" group-title="DE",ZDF
http://host/stream/2.ts
"""

// MARK: - M3U/XMLTV-Fixtures mit fünf Einträgen (B-414: deterministische stageProgress-Sequenz
// bei kleiner, testweise überschriebener `batchSize`).

private let sampleM3UFiveChannels = """
#EXTM3U url-tvg="http://epg.example/guide.xml"
#EXTINF:-1 tvg-id="ch0" group-title="DE",Kanal 0
http://host/stream/0.ts
#EXTINF:-1 tvg-id="ch1" group-title="DE",Kanal 1
http://host/stream/1.ts
#EXTINF:-1 tvg-id="ch2" group-title="DE",Kanal 2
http://host/stream/2.ts
#EXTINF:-1 tvg-id="ch3" group-title="DE",Kanal 3
http://host/stream/3.ts
#EXTINF:-1 tvg-id="ch4" group-title="DE",Kanal 4
http://host/stream/4.ts
"""

// Ebenfalls Zukunft, damit alle fünf Einträge die geprüften Batch-Grenzen erreichen.
private let sampleXMLTVFiveProgrammes = """
<tv>
  <programme start="20990701120000 +0200" stop="20990701130000 +0200" channel="ch0"><title>Sendung 0</title></programme>
  <programme start="20990702120000 +0200" stop="20990702130000 +0200" channel="ch1"><title>Sendung 1</title></programme>
  <programme start="20990703120000 +0200" stop="20990703130000 +0200" channel="ch2"><title>Sendung 2</title></programme>
  <programme start="20990704120000 +0200" stop="20990704130000 +0200" channel="ch3"><title>Sendung 3</title></programme>
  <programme start="20990705120000 +0200" stop="20990705130000 +0200" channel="ch4"><title>Sendung 4</title></programme>
</tv>
"""

// MARK: - Xtream-Fixtures (analog zu SourceImporterXtreamTests / SourceImporterEPGTests)

private let xtreamAuthSuccessJSON = """
{
  "user_info": { "username": "demo_user", "auth": 1, "status": "Active", "exp_date": "1893456000", "is_trial": "0" },
  "server_info": { "url": "provider.example", "port": "8080", "https_port": "8443", "server_protocol": "http" }
}
"""

private let xtreamLiveStreamsJSON = """
[
  { "num": 1, "name": "BBC One", "stream_type": "live", "stream_id": 101,
    "stream_icon": "https://example.com/bbc.png", "epg_channel_id": "bbc1.uk",
    "category_id": "1", "tv_archive": 1, "tv_archive_duration": 48 }
]
"""

private let xtreamVODStreamsJSON = """
[
  { "num": 1, "name": "Der Film", "stream_id": 9001, "stream_icon": null,
    "category_id": null, "container_extension": "mp4" }
]
"""

private let xtreamSeriesJSON = """
[ { "num": 1, "name": "Die Serie", "series_id": 7001, "cover": null, "category_id": null } ]
"""

// Bewusst weit in der Zukunft: Der Xtream-Fortschrittstest prüft nicht die Aufbewahrung.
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

@Suite struct SourceImporterProgressTests {
    private func makeM3USnapshot() -> SourceSnapshot {
        SourceSnapshot(id: UUID(), kind: .m3uURL, displayName: "M3U-Quelle", credentialRef: UUID(), createdAt: Date())
    }

    private func makeXtreamSnapshot() -> SourceSnapshot {
        SourceSnapshot(
            id: UUID(), kind: .xtream, displayName: "Xtream-Quelle", credentialRef: UUID(), createdAt: Date()
        )
    }

    private func makeXtreamPayload() -> XtreamCredentialPayload {
        XtreamCredentialPayload(
            host: "provider.example", port: 8080, username: "demo_user", password: "secret", https: false
        )
    }

    /// M3U-Transport, der Playlist- und EPG-Anfragen am Host unterscheidet.
    private func makeM3UTransport(playlist: Data, epg: Data?) -> HTTPTransport {
        HTTPTransport { url in
            if url.host() == "epg.example" {
                guard let epg else { throw URLError(.cannotConnectToHost) }
                return epg
            }
            return playlist
        }
    }

    /// Xtream-Transport, der je nach `action`-Query-Parameter (bzw. `xmltv.php`-Pfad) routet.
    /// Fehlt eine Route, wirft der Transport — das bildet einen best-effort-Fetch-Fehlschlag ab.
    private func makeXtreamTransport(routes: [String?: Data], xmltv: Data?) -> HTTPTransport {
        HTTPTransport { url in
            if url.path == "/xmltv.php" {
                guard let xmltv else { throw URLError(.fileDoesNotExist) }
                return xmltv
            }
            let components = URLComponents(url: url, resolvingAgainstBaseURL: false)
            let action = components?.queryItems?.first(where: { $0.name == "action" })?.value
            guard let data = routes[action] else { throw URLError(.fileDoesNotExist) }
            return data
        }
    }

    @Test func catalogReplacingStagesExcludeEPG() {
        #expect(ImportStage.channels.replacesCatalog)
        #expect(ImportStage.vod.replacesCatalog)
        #expect(ImportStage.series.replacesCatalog)
        #expect(!ImportStage.epg.replacesCatalog)
    }

    // MARK: - M3U

    @Test func m3uImportMeldetChannelsUndEPGStufen() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let cache = ChannelCacheRepository.make(modelContainer: container)
        let store = InMemoryCredentialStore()
        let source = makeM3USnapshot()
        try seedSource(source, in: container)
        try store.save(
            credentialRef: try #require(source.credentialRef),
            secret: Data("https://provider.example/playlist.m3u".utf8)
        )

        let transport = makeM3UTransport(playlist: Data(sampleM3UWithEPG.utf8), epg: Data(sampleXMLTV.utf8))
        let importer = SourceImporter(transport: transport, store: store, cache: cache)
        let collector = EventCollector()

        let summary = try await importer.import(source) { collector.record($0) }

        #expect(summary.channelCount == 1)
        #expect(summary.programmeCount == 2)
        #expect(collector.snapshot() == [
            .stageStarted(.channels), .stageCompleted(.channels, count: 1),
            .stageStarted(.epg), .stageCompleted(.epg, count: 2)
        ])
    }

    @Test func m3uOhneEPGURLMeldetEPGSkipped() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let cache = ChannelCacheRepository.make(modelContainer: container)
        let store = InMemoryCredentialStore()
        let source = makeM3USnapshot()
        try seedSource(source, in: container)
        try store.save(
            credentialRef: try #require(source.credentialRef),
            secret: Data("https://provider.example/playlist.m3u".utf8)
        )

        let transport = makeM3UTransport(playlist: Data(sampleM3UWithoutEPG.utf8), epg: nil)
        let importer = SourceImporter(transport: transport, store: store, cache: cache)
        let collector = EventCollector()

        let summary = try await importer.import(source) { collector.record($0) }

        #expect(summary.channelCount == 2)
        #expect(summary.epgSkipped == true)
        #expect(collector.snapshot() == [
            .stageStarted(.channels), .stageCompleted(.channels, count: 2),
            .stageStarted(.epg), .stageSkipped(.epg)
        ])
    }

    /// B-414: mit einer klein überschriebenen `batchSize` (testweise, siehe `SourceImporter.
    /// batchSize`) meldet sowohl die Kanal- als auch die EPG-Stufe `.stageProgress` an jeder
    /// Batch-Grenze, zwischen dem jeweiligen `.stageStarted`/`.stageCompleted` — genau die
    /// Ereignis-Lücke, die auf dem Gerät bei einer 138k-Playlist minutenlang leer blieb.
    @Test func m3uImportMitKleinerBatchSizeMeldetStageProgress() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let cache = ChannelCacheRepository.make(modelContainer: container)
        let store = InMemoryCredentialStore()
        let source = makeM3USnapshot()
        try seedSource(source, in: container)
        try store.save(
            credentialRef: try #require(source.credentialRef),
            secret: Data("https://provider.example/playlist.m3u".utf8)
        )

        let transport = makeM3UTransport(
            playlist: Data(sampleM3UFiveChannels.utf8), epg: Data(sampleXMLTVFiveProgrammes.utf8)
        )
        var importer = SourceImporter(transport: transport, store: store, cache: cache)
        importer.batchSize = 2
        let collector = EventCollector()

        let summary = try await importer.import(source) { collector.record($0) }

        #expect(summary.channelCount == 5)
        #expect(summary.programmeCount == 5)
        #expect(collector.snapshot() == [
            .stageStarted(.channels),
            .stageProgress(.channels, count: 2), .stageProgress(.channels, count: 4),
            .stageCompleted(.channels, count: 5),
            .stageStarted(.epg),
            .stageProgress(.epg, count: 2), .stageProgress(.epg, count: 4),
            .stageCompleted(.epg, count: 5)
        ])
    }

    // MARK: - Xtream

    @Test func xtreamImportMeldetVierStufenInReihenfolge() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let cache = ChannelCacheRepository.make(modelContainer: container)
        let store = InMemoryCredentialStore()
        let source = makeXtreamSnapshot()
        try seedSource(source, in: container)
        try store.save(credentialRef: try #require(source.credentialRef), secret: try makeXtreamPayload().encoded())

        let transport = makeXtreamTransport(
            routes: [
                nil: Data(xtreamAuthSuccessJSON.utf8),
                "get_live_streams": Data(xtreamLiveStreamsJSON.utf8),
                "get_vod_streams": Data(xtreamVODStreamsJSON.utf8),
                "get_series": Data(xtreamSeriesJSON.utf8)
            ],
            xmltv: Data(xmltvSampleXML.utf8)
        )
        let importer = SourceImporter(transport: transport, store: store, cache: cache)
        let collector = EventCollector()

        let summary = try await importer.import(source) { collector.record($0) }

        #expect(summary.partialFailures.isEmpty)
        #expect(collector.snapshot() == [
            .stageStarted(.channels), .stageCompleted(.channels, count: 1),
            .stageStarted(.vod), .stageCompleted(.vod, count: 1),
            .stageStarted(.series), .stageCompleted(.series, count: 1),
            .stageStarted(.epg), .stageCompleted(.epg, count: 2)
        ])
    }

    /// B-414: derselbe `runEPGStage`-Pfad wie bei M3U (siehe `m3uImportMitKleinerBatchSizeMeldetStageProgress`)
    /// — die EPG-Stufe meldet unabhängig vom Quelltyp dieselben `.stageProgress`-Events.
    @Test func xtreamEPGPfadMitKleinerBatchSizeMeldetDieselbenStageProgressEvents() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let cache = ChannelCacheRepository.make(modelContainer: container)
        let store = InMemoryCredentialStore()
        let source = makeXtreamSnapshot()
        try seedSource(source, in: container)
        try store.save(credentialRef: try #require(source.credentialRef), secret: try makeXtreamPayload().encoded())

        let transport = makeXtreamTransport(
            routes: [
                nil: Data(xtreamAuthSuccessJSON.utf8),
                "get_live_streams": Data(xtreamLiveStreamsJSON.utf8),
                "get_vod_streams": Data(xtreamVODStreamsJSON.utf8),
                "get_series": Data(xtreamSeriesJSON.utf8)
            ],
            xmltv: Data(sampleXMLTVFiveProgrammes.utf8)
        )
        var importer = SourceImporter(transport: transport, store: store, cache: cache)
        importer.batchSize = 2
        let collector = EventCollector()

        let summary = try await importer.import(source) { collector.record($0) }

        #expect(summary.programmeCount == 5)
        let events = collector.snapshot()
        let epgEvents = events.drop { event in
            if case .stageStarted(.epg) = event { return false }
            return true
        }
        #expect(Array(epgEvents) == [
            .stageStarted(.epg),
            .stageProgress(.epg, count: 2), .stageProgress(.epg, count: 4),
            .stageCompleted(.epg, count: 5)
        ])
    }

    @Test func xtreamVODFetchFehlerMeldetStageSkipped() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let cache = ChannelCacheRepository.make(modelContainer: container)
        let store = InMemoryCredentialStore()
        let source = makeXtreamSnapshot()
        try seedSource(source, in: container)
        try store.save(credentialRef: try #require(source.credentialRef), secret: try makeXtreamPayload().encoded())

        // Keine get_vod_streams-Route → VOD-Fetch scheitert (transienter Endpoint-Fehler).
        let transport = makeXtreamTransport(
            routes: [
                nil: Data(xtreamAuthSuccessJSON.utf8),
                "get_live_streams": Data(xtreamLiveStreamsJSON.utf8),
                "get_series": Data(xtreamSeriesJSON.utf8)
            ],
            xmltv: Data(xmltvSampleXML.utf8)
        )
        let importer = SourceImporter(transport: transport, store: store, cache: cache)
        let collector = EventCollector()

        let summary = try await importer.import(source) { collector.record($0) }

        #expect(summary.partialFailures.contains(.vod))
        let events = collector.snapshot()
        #expect(events.contains(.stageSkipped(.vod)))
        #expect(!events.contains { if case .stageCompleted(.vod, _) = $0 { return true }; return false })
    }

    // MARK: - Abbruch

    /// Import in einer eigenen Aufgabe starten, nach `.stageCompleted(.channels…)` synchron im
    /// Callback canceln (per `withUnsafeCurrentTask` — deterministisch, kein Race). Der Import
    /// muss dann mit `CancellationError` werfen, BEVOR die EPG-Stufe den Alt-Bestand anfasst.
    ///
    /// **Eigene Aufgabe statt der Testaufgabe (B-870):** Brach der Callback die Testaufgabe selbst
    /// ab, wertete Swift Testing den ganzen Test als abgebrochen und meldete ihn als
    /// „übersprungen“ — die Prüfungen liefen nie als bestanden ein.
    @Test func abbruchVorZweiterStufeWirftUndErhaeltAltbestand() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let cache = ChannelCacheRepository.make(modelContainer: container)
        let store = InMemoryCredentialStore()
        let source = makeM3USnapshot()
        try seedSource(source, in: container)
        try store.save(
            credentialRef: try #require(source.credentialRef),
            secret: Data("https://provider.example/playlist.m3u".utf8)
        )

        let transport = makeM3UTransport(playlist: Data(sampleM3UWithEPG.utf8), epg: Data(sampleXMLTV.utf8))

        // Altbestand erzeugen: ein voller, erfolgreicher Import.
        _ = try await SourceImporter(transport: transport, store: store, cache: cache).import(source)
        #expect(try await cache.programmes(sourceID: source.id).count == 2)

        let collector = EventCollector()
        let importer = SourceImporter(transport: transport, store: store, cache: cache)

        let importTask = Task {
            try await importer.import(source) { event in
                collector.record(event)
                if case .stageCompleted(.channels, _) = event {
                    withUnsafeCurrentTask { $0?.cancel() }
                }
            }
        }
        await #expect(throws: CancellationError.self) { try await importTask.value }
        #expect(collector.snapshot().contains {
            if case .stageCompleted(.channels, _) = $0 { return true }
            return false
        })

        // Alt-Bestand der EPG-Stufe (Folgestufe nach dem Abbruchpunkt) bleibt unangetastet.
        #expect(try await cache.programmes(sourceID: source.id).count == 2)
    }

    /// Regressionstest (verschluckter Abbruch in der EPG-Stufe): wird der
    /// Task WÄHREND des EPG-Downloads gecancelt (Transport-Mock canceled synchron, bevor er die
    /// Daten liefert — analog zum obigen Callback-Cancel, nur einen Schritt weiter), darf
    /// `import(_:)` NICHT als Teil-Erfolg mit `epgSkipped` zurückkehren, sondern muss
    /// `CancellationError` werfen. Vorher fing `runEPGStage` jeden Fehler inkl. Cancellation ein
    /// und der Aufrufer prüfte danach nie erneut auf Abbruch.
    @Test func abbruchWaehrendEPGDownloadWirftStattTeilErfolg() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let cache = ChannelCacheRepository.make(modelContainer: container)
        let store = InMemoryCredentialStore()
        let source = makeM3USnapshot()
        try seedSource(source, in: container)
        try store.save(
            credentialRef: try #require(source.credentialRef),
            secret: Data("https://provider.example/playlist.m3u".utf8)
        )

        let transport = HTTPTransport { url in
            if url.host() == "epg.example" {
                withUnsafeCurrentTask { $0?.cancel() }
                return Data(sampleXMLTV.utf8)
            }
            return Data(sampleM3UWithEPG.utf8)
        }
        let importer = SourceImporter(transport: transport, store: store, cache: cache)

        // Eigene Aufgabe, damit der Abbruch nicht die Testaufgabe trifft (B-870, siehe oben).
        let importTask = Task { try await importer.import(source) }
        await #expect(throws: CancellationError.self) { try await importTask.value }
    }
}
