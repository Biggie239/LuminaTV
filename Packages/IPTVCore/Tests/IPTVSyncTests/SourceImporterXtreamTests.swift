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

private let xtreamAuthFailJSON = """
{
  "user_info": { "username": "demo_user", "auth": 0 }
}
"""

private let xtreamLiveStreamsJSON = """
[
  {
    "num": 1, "name": "BBC One", "stream_type": "live", "stream_id": 101,
    "stream_icon": "https://example.com/bbc.png", "epg_channel_id": "bbc1.uk",
    "category_id": "1", "tv_archive": 1, "tv_archive_duration": 48
  },
  {
    "num": 2, "name": "CNN International", "stream_type": "live", "stream_id": 202,
    "stream_icon": "", "epg_channel_id": "cnn.int",
    "category_id": "2", "tv_archive": 0, "tv_archive_duration": 0
  }
]
"""

private let xtreamLiveCategoriesJSON = """
[
  { "category_id": "1", "category_name": "News", "parent_id": 0 },
  { "category_id": "2", "category_name": "Sport", "parent_id": 0 }
]
"""

@Suite struct SourceImporterXtreamTests {
    private func makeSnapshot(credentialRef: UUID? = UUID()) -> SourceSnapshot {
        SourceSnapshot(id: UUID(), kind: .xtream, displayName: "Xtream-Quelle", credentialRef: credentialRef, createdAt: Date())
    }

    private func makePayload() -> XtreamCredentialPayload {
        XtreamCredentialPayload(host: "provider.example", port: 8080, username: "demo_user", password: "secret", https: false)
    }

    /// Routet je nach `action`-Query-Parameter der angefragten URL zur passenden Fixture-JSON —
    /// analog zu `ProviderFixtureTests.stubTransport`, hier inline statt aus dem Test-Bundle.
    private func stubTransport(routes: [String?: Data]) -> HTTPTransport {
        HTTPTransport { url in
            let components = URLComponents(url: url, resolvingAgainstBaseURL: false)
            let action = components?.queryItems?.first(where: { $0.name == "action" })?.value
            guard let data = routes[action] else { throw URLError(.fileDoesNotExist) }
            return data
        }
    }

    @Test func importXtreamStoresLiveChannelsWithNilStreamURL() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let cache = ChannelCacheRepository.make(modelContainer: container)
        let store = InMemoryCredentialStore()
        let source = makeSnapshot()
        try seedSource(source, in: container)
        try store.save(credentialRef: try #require(source.credentialRef), secret: try makePayload().encoded())

        let transport = stubTransport(routes: [
            nil: Data(xtreamAuthSuccessJSON.utf8),
            "get_live_streams": Data(xtreamLiveStreamsJSON.utf8),
            "get_live_categories": Data(xtreamLiveCategoriesJSON.utf8),
        ])
        let importer = SourceImporter(transport: transport, store: store, cache: cache)

        let summary = try await importer.import(source)

        #expect(summary.channelCount == 2)

        let channels = try await cache.channels(sourceID: source.id)
        #expect(channels.count == 2)
        #expect(channels.allSatisfy { $0.sourceID == source.id })
        // ADR 0002: Xtream-Kanäle dürfen NIE eine credential-behaftete Stream-URL im Cache haben.
        #expect(channels.allSatisfy { $0.streamURL == nil })
        #expect(channels.allSatisfy { !$0.streamID.isEmpty })
        #expect(channels.contains { $0.name == "BBC One" && $0.streamID == "101" })
        // Kategorien werden zu Gruppen aufgelöst (BBC One → category_id 1 → "News").
        #expect(channels.contains { $0.name == "BBC One" && $0.groupTitle == "News" })
        #expect(channels.contains { $0.name == "CNN International" && $0.groupTitle == "Sport" })
    }

    @Test func importXtreamIncludesVODWithOwnCategoryNamespace() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let cache = ChannelCacheRepository.make(modelContainer: container)
        let store = InMemoryCredentialStore()
        let source = makeSnapshot()
        try seedSource(source, in: container)
        try store.save(credentialRef: try #require(source.credentialRef), secret: try makePayload().encoded())

        let vodStreamsJSON = """
        [
          { "num": 1, "name": "Der Film", "stream_id": 9001, "stream_icon": "https://example.com/film.png",
            "category_id": "1", "container_extension": "mp4" }
        ]
        """
        // VOD-Kategorie "1" heißt anders als Live-Kategorie "1" — eigener Namespace!
        let vodCategoriesJSON = """
        [ { "category_id": "1", "category_name": "Action", "parent_id": 0 } ]
        """
        let transport = stubTransport(routes: [
            nil: Data(xtreamAuthSuccessJSON.utf8),
            "get_live_streams": Data(xtreamLiveStreamsJSON.utf8),
            "get_live_categories": Data(xtreamLiveCategoriesJSON.utf8),
            "get_vod_streams": Data(vodStreamsJSON.utf8),
            "get_vod_categories": Data(vodCategoriesJSON.utf8),
        ])
        let importer = SourceImporter(transport: transport, store: store, cache: cache)

        let summary = try await importer.import(source)

        #expect(summary.channelCount == 3)

        let channels = try await cache.channels(sourceID: source.id)
        let vod = try #require(channels.first { $0.kind == .vod })
        #expect(vod.name == "Der Film")
        #expect(vod.streamID == "9001")
        // ADR 0002 gilt auch für VOD.
        #expect(vod.streamURL == nil)
        // VOD-Gruppe aus dem VOD-Namespace ("Action"), nicht aus den Live-Kategorien ("News").
        #expect(vod.groupTitle == "Action")
        #expect(channels.contains { $0.name == "BBC One" && $0.groupTitle == "News" })
    }

    @Test func importXtreamIncludesSeriesFromOwnCategoryNamespace() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let cache = ChannelCacheRepository.make(modelContainer: container)
        let store = InMemoryCredentialStore()
        let source = makeSnapshot()
        try seedSource(source, in: container)
        try store.save(credentialRef: try #require(source.credentialRef), secret: try makePayload().encoded())

        let seriesJSON = """
        [
          { "num": 1, "name": "Die Serie", "series_id": 7001, "cover": "https://example.com/cover.png",
            "category_id": "1" }
        ]
        """
        // Serien-Kategorie "1" heißt anders als Live-Kategorie "1" — eigener Namespace!
        let seriesCategoriesJSON = """
        [ { "category_id": "1", "category_name": "Drama", "parent_id": 0 } ]
        """
        let transport = stubTransport(routes: [
            nil: Data(xtreamAuthSuccessJSON.utf8),
            "get_live_streams": Data(xtreamLiveStreamsJSON.utf8),
            "get_live_categories": Data(xtreamLiveCategoriesJSON.utf8),
            "get_series": Data(seriesJSON.utf8),
            "get_series_categories": Data(seriesCategoriesJSON.utf8),
        ])
        let importer = SourceImporter(transport: transport, store: store, cache: cache)

        let summary = try await importer.import(source)

        #expect(summary.channelCount == 3)
        #expect(!summary.partialFailures.contains(.series))

        let channels = try await cache.channels(sourceID: source.id)
        let series = try #require(channels.first { $0.kind == .series })
        #expect(series.name == "Die Serie")
        #expect(series.streamID == "7001")
        // ADR 0002 gilt auch für Serien.
        #expect(series.streamURL == nil)
        // Serien-Gruppe aus dem Serien-Namespace ("Drama"), nicht aus den Live-Kategorien ("News").
        #expect(series.groupTitle == "Drama")
    }

    @Test func importXtreamPreservesExistingVODWhenVODFetchFailsOnRefresh() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let cache = ChannelCacheRepository.make(modelContainer: container)
        let store = InMemoryCredentialStore()
        let source = makeSnapshot()
        try seedSource(source, in: container)
        try store.save(credentialRef: try #require(source.credentialRef), secret: try makePayload().encoded())

        let vodStreamsJSON = """
        [
          { "num": 1, "name": "Der Film", "stream_id": 9001, "stream_icon": null,
            "category_id": null, "container_extension": "mp4" }
        ]
        """
        let workingTransport = stubTransport(routes: [
            nil: Data(xtreamAuthSuccessJSON.utf8),
            "get_live_streams": Data(xtreamLiveStreamsJSON.utf8),
            "get_vod_streams": Data(vodStreamsJSON.utf8),
        ])
        _ = try await SourceImporter(transport: workingTransport, store: store, cache: cache).import(source)
        #expect(try await cache.channels(sourceID: source.id).contains { $0.kind == .vod && $0.streamID == "9001" })

        // Zweiter Import: VOD-Endpoint fällt transient aus (Route entfernt) — Live wird trotzdem
        // aktualisiert, der VOD-Bestand darf NICHT verschwinden.
        let vodDownTransport = stubTransport(routes: [
            nil: Data(xtreamAuthSuccessJSON.utf8),
            "get_live_streams": Data(xtreamLiveStreamsJSON.utf8),
        ])
        let summary = try await SourceImporter(transport: vodDownTransport, store: store, cache: cache).import(source)

        #expect(summary.partialFailures.contains(.vod))
        let channels = try await cache.channels(sourceID: source.id)
        #expect(channels.contains { $0.kind == .vod && $0.streamID == "9001" })
        #expect(channels.contains { $0.kind == .live })
    }

    @Test func importXtreamPreservesExistingSeriesWhenSeriesFetchFailsOnRefresh() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let cache = ChannelCacheRepository.make(modelContainer: container)
        let store = InMemoryCredentialStore()
        let source = makeSnapshot()
        try seedSource(source, in: container)
        try store.save(credentialRef: try #require(source.credentialRef), secret: try makePayload().encoded())

        let seriesJSON = """
        [ { "num": 1, "name": "Die Serie", "series_id": 7001, "cover": null, "category_id": null } ]
        """
        let workingTransport = stubTransport(routes: [
            nil: Data(xtreamAuthSuccessJSON.utf8),
            "get_live_streams": Data(xtreamLiveStreamsJSON.utf8),
            "get_series": Data(seriesJSON.utf8),
        ])
        _ = try await SourceImporter(transport: workingTransport, store: store, cache: cache).import(source)
        #expect(try await cache.channels(sourceID: source.id).contains { $0.kind == .series && $0.streamID == "7001" })

        // Zweiter Import: Serien-Endpoint fällt transient aus (Route entfernt) — Live wird trotzdem
        // aktualisiert, der Serien-Bestand darf NICHT verschwinden.
        let seriesDownTransport = stubTransport(routes: [
            nil: Data(xtreamAuthSuccessJSON.utf8),
            "get_live_streams": Data(xtreamLiveStreamsJSON.utf8),
        ])
        let summary = try await SourceImporter(transport: seriesDownTransport, store: store, cache: cache).import(source)

        #expect(summary.partialFailures.contains(.series))
        let channels = try await cache.channels(sourceID: source.id)
        #expect(channels.contains { $0.kind == .series && $0.streamID == "7001" })
        #expect(channels.contains { $0.kind == .live })
    }

    @Test func importXtreamThrowsAndPreservesLiveWhenLiveFetchFailsOnRefresh() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let cache = ChannelCacheRepository.make(modelContainer: container)
        let store = InMemoryCredentialStore()
        let source = makeSnapshot()
        try seedSource(source, in: container)
        try store.save(credentialRef: try #require(source.credentialRef), secret: try makePayload().encoded())

        let workingTransport = stubTransport(routes: [
            nil: Data(xtreamAuthSuccessJSON.utf8),
            "get_live_streams": Data(xtreamLiveStreamsJSON.utf8),
        ])
        _ = try await SourceImporter(transport: workingTransport, store: store, cache: cache).import(source)
        #expect(try await cache.channelCount(sourceID: source.id) == 2)

        // Zweiter Import: Live-Endpoint (Pflichtstufe) fällt aus — import(_:) muss werfen,
        // NICHTS wird ersetzt (auch nicht die bereits vorhandenen Live-Kanäle).
        let liveDownTransport = stubTransport(routes: [nil: Data(xtreamAuthSuccessJSON.utf8)])
        await #expect(throws: ImportError.self) {
            _ = try await SourceImporter(transport: liveDownTransport, store: store, cache: cache).import(source)
        }

        #expect(try await cache.channelCount(sourceID: source.id) == 2)
    }

    @Test func importXtreamSucceedsWithoutCategoriesEndpoint() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let cache = ChannelCacheRepository.make(modelContainer: container)
        let store = InMemoryCredentialStore()
        let source = makeSnapshot()
        try seedSource(source, in: container)
        try store.save(credentialRef: try #require(source.credentialRef), secret: try makePayload().encoded())

        // Kein get_live_categories-Fixture → Kategorie-Fetch scheitert. Der Kanal-Import darf
        // daran nicht scheitern, nur die Gruppierung fehlt (groupTitle nil).
        let transport = stubTransport(routes: [
            nil: Data(xtreamAuthSuccessJSON.utf8),
            "get_live_streams": Data(xtreamLiveStreamsJSON.utf8),
        ])
        let importer = SourceImporter(transport: transport, store: store, cache: cache)

        let summary = try await importer.import(source)

        #expect(summary.channelCount == 2)
        let channels = try await cache.channels(sourceID: source.id)
        #expect(channels.allSatisfy { $0.groupTitle == nil })
    }

    @Test func importXtreamWithFailedAuthThrowsAuthenticationError() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let cache = ChannelCacheRepository.make(modelContainer: container)
        let store = InMemoryCredentialStore()
        let source = makeSnapshot()
        try seedSource(source, in: container)
        try store.save(credentialRef: try #require(source.credentialRef), secret: try makePayload().encoded())

        let transport = stubTransport(routes: [nil: Data(xtreamAuthFailJSON.utf8)])
        let importer = SourceImporter(transport: transport, store: store, cache: cache)

        do {
            _ = try await importer.import(source)
            Issue.record("import(_:) hätte werfen müssen")
        } catch ImportError.authentication {
            // erwartet — abgelehnte Zugangsdaten sind weder Netz- noch Parse-Fehler
        } catch {
            Issue.record("Falscher Fehlertyp: \(error)")
        }
    }

    @Test func importXtreamMapsTransportFailureToNetworkError() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let cache = ChannelCacheRepository.make(modelContainer: container)
        let store = InMemoryCredentialStore()
        let source = makeSnapshot()
        try seedSource(source, in: container)
        try store.save(credentialRef: try #require(source.credentialRef), secret: try makePayload().encoded())

        // Offline-Szenario: der Transport wirft einen URLError, der (wie bei URLSession üblich) die
        // fehlgeschlagene URL samt Credentials im userInfo trägt; `ImportError.network` darf davon NUR
        // den sanitierten Code weitertragen (Credential-Leck). Unter welchem Schlüssel die Daten
        // stecken, ist für die Zusage egal — `…FailingURLErrorKey` löst die veraltete String-Variante ab.
        let leckendeURL = try #require(URL(string: "http://provider.example/player_api.php?username=demo_user&password=geheim"))
        let transport = HTTPTransport { _ in
            throw URLError(.notConnectedToInternet, userInfo: [NSURLErrorFailingURLErrorKey: leckendeURL])
        }
        let importer = SourceImporter(transport: transport, store: store, cache: cache)

        do {
            _ = try await importer.import(source)
            Issue.record("import(_:) hätte werfen müssen")
        } catch ImportError.network(let code) {
            // erwartet — und der Payload ist nur der Code, keine URL-tragende Fehlerhülle.
            #expect(code == .notConnectedToInternet)
        } catch {
            Issue.record("Falscher Fehlertyp: \(error)")
        }
    }

    @Test func importXtreamWithInvalidPayloadThrowsInvalidURL() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let cache = ChannelCacheRepository.make(modelContainer: container)
        let store = InMemoryCredentialStore()
        let source = makeSnapshot()
        try seedSource(source, in: container)
        try store.save(credentialRef: try #require(source.credentialRef), secret: Data("not a valid payload".utf8))

        let transport = stubTransport(routes: [nil: Data(xtreamAuthSuccessJSON.utf8)])
        let importer = SourceImporter(transport: transport, store: store, cache: cache)

        do {
            _ = try await importer.import(source)
            Issue.record("import(_:) hätte werfen müssen")
        } catch ImportError.invalidURL {
            // erwartet
        } catch {
            Issue.record("Falscher Fehlertyp: \(error)")
        }
    }

    /// B-765: Xtream-Pendant zu `SourceImporterM3UTests.
    /// importM3UWithUntrustedSchemeOrHostlessURLThrowsInvalidURL` — leerer Host scheitert VOR
    /// der ersten Anfrage, der Stub-Transport unten wird nie erreicht.
    @Test func importXtreamWithEmptyHostThrowsInvalidURL() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let cache = ChannelCacheRepository.make(modelContainer: container)
        let store = InMemoryCredentialStore()
        let source = makeSnapshot()
        try seedSource(source, in: container)
        let payload = XtreamCredentialPayload(host: "", port: 8080, username: "demo_user", password: "secret", https: false)
        try store.save(credentialRef: try #require(source.credentialRef), secret: try payload.encoded())

        let transport = stubTransport(routes: [nil: Data(xtreamAuthSuccessJSON.utf8)])
        let importer = SourceImporter(transport: transport, store: store, cache: cache)

        do {
            _ = try await importer.import(source)
            Issue.record("import(_:) hätte werfen müssen")
        } catch ImportError.invalidURL {
            // erwartet
        } catch {
            Issue.record("Falscher Fehlertyp: \(error)")
        }
    }

    @Test func importXtreamWithoutCredentialThrowsMissingCredential() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let cache = ChannelCacheRepository.make(modelContainer: container)
        let store = InMemoryCredentialStore()
        let source = makeSnapshot(credentialRef: nil)
        try seedSource(source, in: container)

        let transport = stubTransport(routes: [nil: Data(xtreamAuthSuccessJSON.utf8)])
        let importer = SourceImporter(transport: transport, store: store, cache: cache)

        await #expect(throws: ImportError.self) {
            _ = try await importer.import(source)
        }
    }

    @Test func importXtreamReplacesRatherThanDuplicatesOnRepeatedImport() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let cache = ChannelCacheRepository.make(modelContainer: container)
        let store = InMemoryCredentialStore()
        let source = makeSnapshot()
        try seedSource(source, in: container)
        try store.save(credentialRef: try #require(source.credentialRef), secret: try makePayload().encoded())

        let transport = stubTransport(routes: [
            nil: Data(xtreamAuthSuccessJSON.utf8),
            "get_live_streams": Data(xtreamLiveStreamsJSON.utf8),
        ])
        let importer = SourceImporter(transport: transport, store: store, cache: cache)

        _ = try await importer.import(source)
        let secondSummary = try await importer.import(source)

        #expect(secondSummary.channelCount == 2)
        #expect(try await cache.channelCount(sourceID: source.id) == 2)
    }
}
