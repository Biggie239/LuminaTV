import Foundation
import IPTVModels
import IPTVProviders
import Testing
@testable import IPTVSync

/// Deckt den gemeinsamen Zugangs-Helfer (B-210) ab — dieselben Fehlerklassen, die vorher
/// identisch in `StreamURLResolver`, `SeriesEpisodeLoader`, `ConnectionTester`, `SourceImporter`
/// und `XtreamVODMetadataProvider` standen.
@Suite struct ProviderAccessTests {
    private func makeSource(kind: SourceKind = .xtream, credentialRef: UUID? = UUID()) -> SourceSnapshot {
        SourceSnapshot(id: UUID(), kind: kind, displayName: "Test-Quelle", credentialRef: credentialRef, createdAt: Date())
    }

    private func makeXtreamPayload() -> XtreamCredentialPayload {
        XtreamCredentialPayload(host: "provider.example", port: 8080, username: "demo_user", password: "secret", https: true)
    }

    private let deadTransport = HTTPTransport { _ in throw URLError(.fileDoesNotExist) }

    // MARK: - xtreamClient(source:store:transport:)

    @Test func xtreamClientHappyPathUsesPayloadFields() throws {
        let source = makeSource()
        let store = InMemoryCredentialStore()
        try store.save(credentialRef: try #require(source.credentialRef), secret: try makeXtreamPayload().encoded())

        let client = try ProviderAccess.xtreamClient(source: source, store: store, transport: deadTransport)

        #expect(client.host == "provider.example")
        #expect(client.port == 8080)
        #expect(client.username == "demo_user")
        #expect(client.password == "secret")
        #expect(client.https == true)
    }

    @Test func xtreamClientMissingCredentialRefThrowsMissingCredential() {
        let source = makeSource(credentialRef: nil)
        let store = InMemoryCredentialStore()

        #expect(throws: XtreamAccessError.missingCredential) {
            _ = try ProviderAccess.xtreamClient(source: source, store: store, transport: deadTransport)
        }
    }

    @Test func xtreamClientUnresolvableCredentialThrowsMissingCredential() {
        // credentialRef gesetzt, aber nie im Store gespeichert.
        let source = makeSource()
        let store = InMemoryCredentialStore()

        #expect(throws: XtreamAccessError.missingCredential) {
            _ = try ProviderAccess.xtreamClient(source: source, store: store, transport: deadTransport)
        }
    }

    @Test func xtreamClientGarbagePayloadThrowsInvalidPayload() throws {
        let source = makeSource()
        let store = InMemoryCredentialStore()
        try store.save(credentialRef: try #require(source.credentialRef), secret: Data("not a valid payload".utf8))

        #expect(throws: XtreamAccessError.invalidPayload) {
            _ = try ProviderAccess.xtreamClient(source: source, store: store, transport: deadTransport)
        }
    }

    @Test func xtreamClientFromRawSecretDecodesPayload() throws {
        let client = try ProviderAccess.xtreamClient(secret: try makeXtreamPayload().encoded(), transport: deadTransport)
        #expect(client.host == "provider.example")
    }

    @Test func xtreamClientFromRawGarbageSecretThrowsInvalidPayload() {
        #expect(throws: XtreamAccessError.invalidPayload) {
            _ = try ProviderAccess.xtreamClient(secret: Data("garbage".utf8), transport: deadTransport)
        }
    }

    // MARK: - m3uPlaylistURL(source:store:)

    @Test func m3uPlaylistURLHappyPathTrimsWhitespace() throws {
        let source = makeSource(kind: .m3uURL)
        let store = InMemoryCredentialStore()
        try store.save(credentialRef: try #require(source.credentialRef), secret: Data("  https://provider.example/playlist.m3u  \n".utf8))

        let url = try ProviderAccess.m3uPlaylistURL(source: source, store: store)

        #expect(url.absoluteString == "https://provider.example/playlist.m3u")
    }

    @Test func m3uPlaylistURLMissingCredentialRefThrowsMissingCredential() {
        let source = makeSource(kind: .m3uURL, credentialRef: nil)
        let store = InMemoryCredentialStore()

        #expect(throws: M3UAccessError.missingCredential) {
            _ = try ProviderAccess.m3uPlaylistURL(source: source, store: store)
        }
    }

    @Test func m3uPlaylistURLUnresolvableCredentialThrowsMissingCredential() {
        let source = makeSource(kind: .m3uURL)
        let store = InMemoryCredentialStore()

        #expect(throws: M3UAccessError.missingCredential) {
            _ = try ProviderAccess.m3uPlaylistURL(source: source, store: store)
        }
    }

    @Test func m3uPlaylistURLMissingSchemeThrowsInvalidURL() throws {
        let source = makeSource(kind: .m3uURL)
        let store = InMemoryCredentialStore()
        try store.save(credentialRef: try #require(source.credentialRef), secret: Data("kein url".utf8))

        #expect(throws: M3UAccessError.invalidURL) {
            _ = try ProviderAccess.m3uPlaylistURL(source: source, store: store)
        }
    }

    @Test func m3uPlaylistURLFromRawSecretTrimsAndParses() throws {
        let url = try ProviderAccess.m3uPlaylistURL(secret: Data(" https://provider.example/playlist.m3u ".utf8))
        #expect(url.absoluteString == "https://provider.example/playlist.m3u")
    }

    @Test func m3uPlaylistURLFromRawSecretWithoutSchemeThrowsInvalidURL() {
        #expect(throws: M3UAccessError.invalidURL) {
            _ = try ProviderAccess.m3uPlaylistURL(secret: Data("kein url".utf8))
        }
    }

    // MARK: - overrideExpected(secret:) — B-733-Marker-Grundlage (Arbeitsliste PR 4, Punkt 3/6, T4)

    @Test func overrideExpectedTrueForV2PayloadWithOverride() throws {
        let secret = try M3UCredentialPayload(
            version: 2,
            playlistURL: "https://provider.example/playlist.m3u",
            epgOverrideURL: "https://provider.example/xmltv.php"
        ).encoded()

        #expect(ProviderAccess.overrideExpected(secret: secret) == true)
    }

    @Test func overrideExpectedFalseForPlainV1Secret() {
        let secret = Data("https://provider.example/playlist.m3u".utf8)

        #expect(ProviderAccess.overrideExpected(secret: secret) == false)
    }

    @Test func overrideExpectedFalseForNilSecret() {
        #expect(ProviderAccess.overrideExpected(secret: nil) == false)
    }

    /// T4: ein Typwechsel M3U → Xtream erzeugt ein Xtream-JSON-Secret — das decodiert hier
    /// strukturell nie als M3U-Nutzlast, der Marker bleibt deshalb unabhängig vom (ggf. noch
    /// gefüllten) XMLTV-Formularfeld immer `false` (Arbeitsliste PR 4, Punkt 6).
    @Test func overrideExpectedFalseForXtreamSecretEvenWithStaleM3UFormState() throws {
        let secret = try makeXtreamPayload().encoded()

        #expect(ProviderAccess.overrideExpected(secret: secret) == false)
    }
}
