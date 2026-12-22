import Foundation
import IPTVModels
import IPTVProviders
import Testing
@testable import IPTVSync

@Suite struct SeriesEpisodeLoaderTests {
    private func makeXtreamSource(credentialRef: UUID? = UUID()) -> SourceSnapshot {
        SourceSnapshot(id: UUID(), kind: .xtream, displayName: "Test-Quelle", credentialRef: credentialRef, createdAt: Date())
    }

    private func makeXtreamPayload() -> XtreamCredentialPayload {
        XtreamCredentialPayload(host: "provider.example", port: 8080, username: "demo_user", password: "secret", https: false)
    }

    // Vorlage: IPTVProvidersTests/Fixtures/xtream_series_info.json — eine Staffel, zwei Episoden.
    private let seriesInfoFixture = """
    {
      "seasons": [
        {
          "season_number": 1,
          "name": "Season 1",
          "overview": "Der Anfang der Geschichte.",
          "cover": "https://example.com/northern-lights-s1.png",
          "air_date": "2024-01-10"
        }
      ],
      "info": {
        "name": "Northern Lights",
        "cover": "https://example.com/northern-lights.png",
        "plot": "Eine Familie zieht in den hohen Norden.",
        "cast": "Anna Karlsen, Erik Voss",
        "genre": "Drama",
        "category_id": "20"
      },
      "episodes": {
        "1": [
          {"id": "70001", "episode_num": 1, "title": "Ankunft", "container_extension": "mp4", "season": 1},
          {"id": "70002", "episode_num": "2", "title": "Erste Nacht", "container_extension": "mp4", "season": 1}
        ]
      }
    }
    """

    @Test func loadsSeriesInfoWithSeasonGroupingFromFixture() async throws {
        let source = makeXtreamSource()
        let store = InMemoryCredentialStore()
        try store.save(credentialRef: try #require(source.credentialRef), secret: try makeXtreamPayload().encoded())
        let transport = HTTPTransport { _ in Data(self.seriesInfoFixture.utf8) }
        let loader = SeriesEpisodeLoader(transport: transport, store: store)

        let info = try await loader.loadSeriesInfo(seriesID: "42", source: source)

        #expect(info.info?.name == "Northern Lights")
        #expect(info.seasons?.count == 1)
        let episodes = try #require(info.episodesBySeasonNumber[1])
        #expect(episodes.count == 2)
        #expect(episodes.first?.id == 70001)
        #expect(episodes.first?.title == "Ankunft")
    }

    @Test func authFailureEnvelopeThrowsBadResponse() async throws {
        // Panel meldet abgelaufene Zugangsdaten via user_info-Envelope — darf in der UI nicht
        // als „Serie ohne Episoden" landen, sondern als Fehler.
        let source = makeXtreamSource()
        let store = InMemoryCredentialStore()
        try store.save(credentialRef: try #require(source.credentialRef), secret: try makeXtreamPayload().encoded())
        let transport = HTTPTransport { _ in Data(#"{"user_info": {"auth": 0, "status": "Expired"}}"#.utf8) }
        let loader = SeriesEpisodeLoader(transport: transport, store: store)

        await #expect(throws: SeriesLoadError.badResponse) {
            _ = try await loader.loadSeriesInfo(seriesID: "42", source: source)
        }
    }

    @Test func brokenJSONThrowsBadResponse() async throws {
        let source = makeXtreamSource()
        let store = InMemoryCredentialStore()
        try store.save(credentialRef: try #require(source.credentialRef), secret: try makeXtreamPayload().encoded())
        let transport = HTTPTransport { _ in Data("not json".utf8) }
        let loader = SeriesEpisodeLoader(transport: transport, store: store)

        await #expect(throws: SeriesLoadError.badResponse) {
            _ = try await loader.loadSeriesInfo(seriesID: "42", source: source)
        }
    }

    @Test func transportFailureMapsToNetworkError() async throws {
        let source = makeXtreamSource()
        let store = InMemoryCredentialStore()
        try store.save(credentialRef: try #require(source.credentialRef), secret: try makeXtreamPayload().encoded())
        let transport = HTTPTransport { _ in throw URLError(.notConnectedToInternet) }
        let loader = SeriesEpisodeLoader(transport: transport, store: store)

        await #expect(throws: SeriesLoadError.network(.notConnectedToInternet)) {
            _ = try await loader.loadSeriesInfo(seriesID: "42", source: source)
        }
    }

    /// Wie beim Filmpfad: die Fehlerklasse zählt. `.networkConnectionLost` ist der Flugmodus,
    /// der WÄHREND des Ladens eingeschaltet wird.
    @Test func missingNetworkPathRequiresOfflineEpisodeGuidance() {
        #expect(SeriesLoadError.network(.notConnectedToInternet).needsOfflineEpisodeGuidance)
        #expect(SeriesLoadError.network(.networkConnectionLost).needsOfflineEpisodeGuidance)
        #expect(SeriesLoadError.network(.dataNotAllowed).needsOfflineEpisodeGuidance)
        #expect(!SeriesLoadError.network(.cannotFindHost).needsOfflineEpisodeGuidance)
        #expect(!SeriesLoadError.network(.timedOut).needsOfflineEpisodeGuidance)
        #expect(!SeriesLoadError.network(nil).needsOfflineEpisodeGuidance)
        #expect(!SeriesLoadError.badResponse.needsOfflineEpisodeGuidance)
    }

    @Test func missingCredentialRefThrowsMissingCredential() async throws {
        let source = makeXtreamSource(credentialRef: nil)
        let store = InMemoryCredentialStore()
        let transport = HTTPTransport { _ in throw URLError(.fileDoesNotExist) }
        let loader = SeriesEpisodeLoader(transport: transport, store: store)

        await #expect(throws: SeriesLoadError.missingCredential) {
            _ = try await loader.loadSeriesInfo(seriesID: "42", source: source)
        }
    }

    @Test func unresolvableCredentialThrowsMissingCredential() async throws {
        // credentialRef gesetzt, aber nie im Store gespeichert.
        let source = makeXtreamSource()
        let store = InMemoryCredentialStore()
        let transport = HTTPTransport { _ in throw URLError(.fileDoesNotExist) }
        let loader = SeriesEpisodeLoader(transport: transport, store: store)

        await #expect(throws: SeriesLoadError.missingCredential) {
            _ = try await loader.loadSeriesInfo(seriesID: "42", source: source)
        }
    }

    @Test func garbageXtreamPayloadThrowsInvalidSource() async throws {
        let source = makeXtreamSource()
        let store = InMemoryCredentialStore()
        try store.save(credentialRef: try #require(source.credentialRef), secret: Data("not a valid payload".utf8))
        let transport = HTTPTransport { _ in throw URLError(.fileDoesNotExist) }
        let loader = SeriesEpisodeLoader(transport: transport, store: store)

        await #expect(throws: SeriesLoadError.invalidSource) {
            _ = try await loader.loadSeriesInfo(seriesID: "42", source: source)
        }
    }

    @Test func nonNumericSeriesIDThrowsInvalidSource() async throws {
        let source = makeXtreamSource()
        let store = InMemoryCredentialStore()
        try store.save(credentialRef: try #require(source.credentialRef), secret: try makeXtreamPayload().encoded())
        let transport = HTTPTransport { _ in throw URLError(.fileDoesNotExist) }
        let loader = SeriesEpisodeLoader(transport: transport, store: store)

        await #expect(throws: SeriesLoadError.invalidSource) {
            _ = try await loader.loadSeriesInfo(seriesID: "not-a-number", source: source)
        }
    }

    @Test func m3uSourceThrowsInvalidSource() async throws {
        // M3U kennt keine Serien — Loader lehnt die Quelle direkt ab, ohne Netzwerkaufruf.
        let source = SourceSnapshot(id: UUID(), kind: .m3uURL, displayName: "M3U-Quelle", credentialRef: UUID(), createdAt: Date())
        let store = InMemoryCredentialStore()
        let transport = HTTPTransport { _ in throw URLError(.fileDoesNotExist) }
        let loader = SeriesEpisodeLoader(transport: transport, store: store)

        await #expect(throws: SeriesLoadError.invalidSource) {
            _ = try await loader.loadSeriesInfo(seriesID: "42", source: source)
        }
    }

}
