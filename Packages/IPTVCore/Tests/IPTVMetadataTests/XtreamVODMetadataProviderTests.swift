import Foundation
import IPTVModels
import IPTVProviders
import IPTVSync
import Testing
@testable import IPTVMetadata

@Suite struct XtreamVODMetadataProviderTests {
    private func makeXtreamSource(credentialRef: UUID? = UUID()) -> SourceSnapshot {
        SourceSnapshot(id: UUID(), kind: .xtream, displayName: "Test-Quelle", credentialRef: credentialRef, createdAt: Date())
    }

    private func makeXtreamPayload() -> XtreamCredentialPayload {
        XtreamCredentialPayload(host: "provider.example", port: 8080, username: "demo_user", password: "secret", https: false)
    }

    // Vorlage: IPTVProvidersTests/Fixtures/xtream_vod_info.json.
    private let vodInfoFixture = """
    {
      "info": {
        "name": "The Long Horizon",
        "plot": "Ein Ozeanograf entdeckt ein Signal, das alles verändert.",
        "movie_image": "https://example.com/long-horizon.png",
        "cover_big": "https://example.com/long-horizon-big.png",
        "genre": "Sci-Fi, Drama",
        "rating": 7.8,
        "releasedate": "2019-05-01",
        "duration_secs": "6420",
        "tmdb_id": 123456
      },
      "movie_data": {
        "container_extension": "mkv"
      }
    }
    """

    /// Die Fehlerklasse zählt, nicht ein einzelner Code: Flugmodus WÄHREND des Ladens meldet
    /// `.networkConnectionLost` — genau der Ablauf aus dem ursprünglichen B-653-Befund.
    @Test func missingNetworkPathRequiresOfflineMetadataGuidance() {
        #expect(MetadataError.network(.notConnectedToInternet).needsOfflineMetadataGuidance)
        #expect(MetadataError.network(.networkConnectionLost).needsOfflineMetadataGuidance)
        #expect(MetadataError.network(.dataNotAllowed).needsOfflineMetadataGuidance)
        #expect(!MetadataError.network(.cannotFindHost).needsOfflineMetadataGuidance)
        #expect(!MetadataError.network(.timedOut).needsOfflineMetadataGuidance)
        #expect(!MetadataError.network(nil).needsOfflineMetadataGuidance)
        #expect(!MetadataError.badResponse.needsOfflineMetadataGuidance)
    }

    @Test func fullFixtureMapsAllFieldsToItemMetadata() async throws {
        let source = makeXtreamSource()
        let store = InMemoryCredentialStore()
        try store.save(credentialRef: try #require(source.credentialRef), secret: try makeXtreamPayload().encoded())
        let transport = HTTPTransport { _ in Data(self.vodInfoFixture.utf8) }
        let provider = XtreamVODMetadataProvider(transport: transport, store: store)

        let metadata = try await provider.metadata(for: "555", source: source)

        #expect(metadata.title == "The Long Horizon")
        #expect(metadata.posterURL == "https://example.com/long-horizon.png")
        #expect(metadata.plot == "Ein Ozeanograf entdeckt ein Signal, das alles verändert.")
        #expect(metadata.year == 2019)
        #expect(metadata.rating == "7.8")
        #expect(metadata.genre == "Sci-Fi, Drama")
        #expect(metadata.durationSeconds == 6420)
        #expect(metadata.tmdbID == 123456)
    }

    private func metadata(fromJSON fixture: String) async throws -> ItemMetadata {
        let source = makeXtreamSource()
        let store = InMemoryCredentialStore()
        try store.save(credentialRef: try #require(source.credentialRef), secret: try makeXtreamPayload().encoded())
        let transport = HTTPTransport { _ in Data(fixture.utf8) }
        let provider = XtreamVODMetadataProvider(transport: transport, store: store)
        return try await provider.metadata(for: "555", source: source)
    }

    @Test func theProviderBackdropIsMapped() async throws {
        let metadata = try await metadata(fromJSON: """
        {"info": {"name": "F", "backdrop_path": ["", "ftp://h/x.jpg", "https://image.tmdb.org/t/p/w1280/a.jpg", "http://203.0.113.5/b.jpg"]}}
        """)
        #expect(metadata.providerBackdropURL == "https://image.tmdb.org/t/p/w1280/a.jpg")
    }

    @Test(arguments: [#""backdrop_path": null"#, #""backdrop_path": []"#, #""backdrop_path": {"a": 1}"#, #""x": 1"#])
    func noUsableBackdropMapsToNil(field: String) async throws {
        let metadata = try await metadata(fromJSON: #"{"info": {"name": "F", \#(field)}}"#)
        #expect(metadata.providerBackdropURL == nil)
        #expect(metadata.title == "F")
    }

    @Test func castAndDirectorAreRead() async throws {
        let metadata = try await metadata(fromJSON: """
        {"info": {"name": "F", "cast": "Anna, Ben", "actors": "Clara", "director": "Dora"}}
        """)
        #expect(metadata.cast == "Anna, Ben")
        #expect(metadata.director == "Dora")
    }

    @Test func emptyCastFallsBackToActors() async throws {
        let metadata = try await metadata(fromJSON: """
        {"info": {"name": "F", "cast": "", "actors": "Clara", "director": ""}}
        """)
        #expect(metadata.cast == "Clara")
        #expect(metadata.director == nil)
    }

    /// Ein Panel mit anderem Feldtyp darf nur diese Angabe kosten, nicht die ganze Detailseite.
    @Test func unexpectedCreditTypesDoNotFailTheDetail() async throws {
        let metadata = try await metadata(fromJSON: """
        {"info": {"name": "F", "plot": "Text", "cast": ["Anna"], "actors": {}, "director": []}}
        """)
        #expect(metadata.plot == "Text")
        #expect(metadata.cast == nil)
        #expect(metadata.director == nil)
    }

    @Test func fallsBackToCoverBigWhenMovieImageMissing() async throws {
        let fixture = """
        {"info": {"name": "Nur Cover Big", "cover_big": "https://example.com/big.png"}}
        """
        let source = makeXtreamSource()
        let store = InMemoryCredentialStore()
        try store.save(credentialRef: try #require(source.credentialRef), secret: try makeXtreamPayload().encoded())
        let transport = HTTPTransport { _ in Data(fixture.utf8) }
        let provider = XtreamVODMetadataProvider(transport: transport, store: store)

        let metadata = try await provider.metadata(for: "555", source: source)
        #expect(metadata.posterURL == "https://example.com/big.png")
    }

    /// Gerätetest 2026-10-15 (Apple TV): Die Detailseite zeigte die Anbieter-Wertung roh, etwa
    /// „7.335“. Sie folgt jetzt derselben Regel wie das Abzeichen (eine Nachkommastelle).
    @Test(arguments: [("7.335", "7.3" as String?), ("8", "8.0"), ("0", nil), ("gut", nil)])
    func theDetailRatingFollowsTheProviderRatingRule(raw: String, expected: String?) async throws {
        let fixture = #"{"info": {"name": "Film", "rating": "\#(raw)"}}"#
        let source = makeXtreamSource()
        let store = InMemoryCredentialStore()
        try store.save(credentialRef: try #require(source.credentialRef), secret: try makeXtreamPayload().encoded())
        let transport = HTTPTransport { _ in Data(fixture.utf8) }
        let provider = XtreamVODMetadataProvider(transport: transport, store: store)

        let metadata = try await provider.metadata(for: "555", source: source)
        #expect(metadata.rating == expected)
    }

    @Test func emptyStringFieldsAreNormalizedToNil() async throws {
        let fixture = """
        {"info": {"name": "", "plot": "", "movie_image": "", "cover_big": "", "genre": "", "releasedate": ""}}
        """
        let source = makeXtreamSource()
        let store = InMemoryCredentialStore()
        try store.save(credentialRef: try #require(source.credentialRef), secret: try makeXtreamPayload().encoded())
        let transport = HTTPTransport { _ in Data(fixture.utf8) }
        let provider = XtreamVODMetadataProvider(transport: transport, store: store)

        let metadata = try await provider.metadata(for: "555", source: source)
        #expect(metadata.title == nil)
        #expect(metadata.plot == nil)
        #expect(metadata.posterURL == nil)
        #expect(metadata.genre == nil)
        #expect(metadata.year == nil)
    }

    @Test(arguments: [
        ("2019-05-01", 2019),
        ("", nil),
        ("unsinn", nil),
        ("20", nil),
    ] as [(String, Int?)])
    func yearExtractionHandlesVariousReleaseDateFormats(releaseDate: String, expectedYear: Int?) async throws {
        let fixture = "{\"info\": {\"releasedate\": \"\(releaseDate)\"}}"
        let source = makeXtreamSource()
        let store = InMemoryCredentialStore()
        try store.save(credentialRef: try #require(source.credentialRef), secret: try makeXtreamPayload().encoded())
        let transport = HTTPTransport { _ in Data(fixture.utf8) }
        let provider = XtreamVODMetadataProvider(transport: transport, store: store)

        let metadata = try await provider.metadata(for: "555", source: source)
        #expect(metadata.year == expectedYear)
    }

    @Test func m3uSourceThrowsInvalidSource() async throws {
        // M3U kennt keine Xtream-VOD-Metadaten — Provider lehnt die Quelle direkt ab, ohne Netzwerkaufruf.
        let source = SourceSnapshot(id: UUID(), kind: .m3uURL, displayName: "M3U-Quelle", credentialRef: UUID(), createdAt: Date())
        let store = InMemoryCredentialStore()
        let transport = HTTPTransport { _ in throw URLError(.fileDoesNotExist) }
        let provider = XtreamVODMetadataProvider(transport: transport, store: store)

        await #expect(throws: MetadataError.invalidSource) {
            _ = try await provider.metadata(for: "555", source: source)
        }
    }

    @Test func nonNumericStreamIDThrowsInvalidSource() async throws {
        let source = makeXtreamSource()
        let store = InMemoryCredentialStore()
        try store.save(credentialRef: try #require(source.credentialRef), secret: try makeXtreamPayload().encoded())
        let transport = HTTPTransport { _ in throw URLError(.fileDoesNotExist) }
        let provider = XtreamVODMetadataProvider(transport: transport, store: store)

        await #expect(throws: MetadataError.invalidSource) {
            _ = try await provider.metadata(for: "not-a-number", source: source)
        }
    }

    @Test func missingCredentialRefThrowsMissingCredential() async throws {
        let source = makeXtreamSource(credentialRef: nil)
        let store = InMemoryCredentialStore()
        let transport = HTTPTransport { _ in throw URLError(.fileDoesNotExist) }
        let provider = XtreamVODMetadataProvider(transport: transport, store: store)

        await #expect(throws: MetadataError.missingCredential) {
            _ = try await provider.metadata(for: "555", source: source)
        }
    }

    @Test func unresolvableCredentialThrowsMissingCredential() async throws {
        let source = makeXtreamSource()
        let store = InMemoryCredentialStore()
        let transport = HTTPTransport { _ in throw URLError(.fileDoesNotExist) }
        let provider = XtreamVODMetadataProvider(transport: transport, store: store)

        await #expect(throws: MetadataError.missingCredential) {
            _ = try await provider.metadata(for: "555", source: source)
        }
    }

    @Test func garbageXtreamPayloadThrowsInvalidSource() async throws {
        let source = makeXtreamSource()
        let store = InMemoryCredentialStore()
        try store.save(credentialRef: try #require(source.credentialRef), secret: Data("not a valid payload".utf8))
        let transport = HTTPTransport { _ in throw URLError(.fileDoesNotExist) }
        let provider = XtreamVODMetadataProvider(transport: transport, store: store)

        await #expect(throws: MetadataError.invalidSource) {
            _ = try await provider.metadata(for: "555", source: source)
        }
    }

    @Test func authFailureEnvelopeThrowsBadResponse() async throws {
        let source = makeXtreamSource()
        let store = InMemoryCredentialStore()
        try store.save(credentialRef: try #require(source.credentialRef), secret: try makeXtreamPayload().encoded())
        let transport = HTTPTransport { _ in Data(#"{"user_info": {"auth": 0, "status": "Expired"}}"#.utf8) }
        let provider = XtreamVODMetadataProvider(transport: transport, store: store)

        await #expect(throws: MetadataError.badResponse) {
            _ = try await provider.metadata(for: "555", source: source)
        }
    }

    @Test func brokenJSONThrowsBadResponse() async throws {
        let source = makeXtreamSource()
        let store = InMemoryCredentialStore()
        try store.save(credentialRef: try #require(source.credentialRef), secret: try makeXtreamPayload().encoded())
        let transport = HTTPTransport { _ in Data("not json".utf8) }
        let provider = XtreamVODMetadataProvider(transport: transport, store: store)

        await #expect(throws: MetadataError.badResponse) {
            _ = try await provider.metadata(for: "555", source: source)
        }
    }

    @Test func transportFailureMapsToNetworkError() async throws {
        let source = makeXtreamSource()
        let store = InMemoryCredentialStore()
        try store.save(credentialRef: try #require(source.credentialRef), secret: try makeXtreamPayload().encoded())
        let transport = HTTPTransport { _ in throw URLError(.notConnectedToInternet) }
        let provider = XtreamVODMetadataProvider(transport: transport, store: store)

        await #expect(throws: MetadataError.network(.notConnectedToInternet)) {
            _ = try await provider.metadata(for: "555", source: source)
        }
    }
}
