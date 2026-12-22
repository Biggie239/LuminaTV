import Testing
import Foundation
import IPTVModels
import IPTVProviders
@testable import IPTVSync

/// B-858: Die stille Erneuerung ersetzt nur den Programmführer und lässt bei jedem anderen Ausgang
/// den bisherigen Stand stehen.
@Suite struct SourceImporterProgrammeRefreshTests {
    private let xmltv = """
    <tv>
      <programme start="20990701120000 +0200" stop="20990701130000 +0200" channel="das.de">
        <title>Neue Sendung</title>
      </programme>
    </tv>
    """

    private let oldProgramme = CachedProgrammeDTO(
        channelTvgID: "das.de", title: "Alte Sendung",
        start: Date(timeIntervalSince1970: 1_000), stop: Date(timeIntervalSince1970: 2_000)
    )

    private func xtreamSource() -> SourceSnapshot {
        SourceSnapshot(id: UUID(), kind: .xtream, displayName: "Xtream", credentialRef: UUID(), createdAt: Date())
    }

    private func m3uSource() -> SourceSnapshot {
        SourceSnapshot(id: UUID(), kind: .m3uURL, displayName: "M3U", credentialRef: UUID(), createdAt: Date())
    }

    private func xtreamSecret() throws -> Data {
        try XtreamCredentialPayload(
            host: "provider.example", port: 8080, username: "demo_user", password: "secret", https: false
        ).encoded()
    }

    private struct Fixture {
        let cache: ChannelCacheRepository
        let store: InMemoryCredentialStore
    }

    private func makeFixture(source: SourceSnapshot, secret: Data, origin: EPGOriginUpdate = .unchanged) async throws -> Fixture {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let cache = ChannelCacheRepository.make(modelContainer: container)
        let store = InMemoryCredentialStore()
        try seedSource(source, in: container)
        try store.save(credentialRef: try #require(source.credentialRef), secret: secret)
        try await cache.replaceProgrammes(sourceID: source.id, [oldProgramme], epgOrigin: origin)
        return Fixture(cache: cache, store: store)
    }

    private func titles(_ cache: ChannelCacheRepository, _ source: SourceSnapshot) async throws -> [String] {
        try await cache.programmes(sourceID: source.id).map(\.title)
    }

    @Test func xtreamReplacesProgrammesAndLeavesCatalogTimestampAlone() async throws {
        let source = xtreamSource()
        let fixture = try await makeFixture(source: source, secret: try xtreamSecret())
        let before = try await fixture.cache.programmeRefreshState(sourceID: source.id).lastRefreshAt
        let requested = RequestedPaths()
        let transport = HTTPTransport { [xmltv] url in
            requested.add(url.path)
            return Data(xmltv.utf8)
        }
        let importer = SourceImporter(transport: transport, store: fixture.store, cache: fixture.cache)

        let outcome = try await importer.refreshProgrammes(source)

        #expect(outcome == .refreshed(programmeCount: 1))
        #expect(try await titles(fixture.cache, source) == ["Neue Sendung"])
        #expect(requested.paths == ["/xmltv.php"])
        #expect(try await fixture.cache.lastRefreshed(sourceID: source.id) == nil)
        let after = try await fixture.cache.programmeRefreshState(sourceID: source.id).lastRefreshAt
        #expect(try #require(after) >= (try #require(before)))
    }

    @Test func unreachableFeedKeepsOldProgrammesAndTimestamp() async throws {
        let source = xtreamSource()
        let fixture = try await makeFixture(source: source, secret: try xtreamSecret())
        let before = try await fixture.cache.programmeRefreshState(sourceID: source.id).lastRefreshAt
        let importer = SourceImporter(
            transport: HTTPTransport { _ in throw URLError(.notConnectedToInternet) },
            store: fixture.store, cache: fixture.cache
        )

        let outcome = try await importer.refreshProgrammes(source)

        #expect(outcome == .failed)
        #expect(try await titles(fixture.cache, source) == ["Alte Sendung"])
        #expect(try await fixture.cache.programmeRefreshState(sourceID: source.id).lastRefreshAt == before)
    }

    @Test func m3uFromPlaylistHeaderIsLeftAlone() async throws {
        let source = m3uSource()
        let fixture = try await makeFixture(
            source: source,
            secret: Data("https://provider.example/get.php?username=a&password=b".utf8),
            origin: .set(M3UEPGAddressResolution.Origin.playlistHeader.storageRaw)
        )
        let requested = RequestedPaths()
        let transport = HTTPTransport { [xmltv] url in
            requested.add(url.path)
            return Data(xmltv.utf8)
        }
        let importer = SourceImporter(transport: transport, store: fixture.store, cache: fixture.cache)

        let outcome = try await importer.refreshProgrammes(source)

        #expect(outcome == .unavailable)
        #expect(requested.paths.isEmpty)
        #expect(try await titles(fixture.cache, source) == ["Alte Sendung"])
    }

    /// Der volle Import räumt an dieser Stelle, die stille Erneuerung darf es nie.
    @Test func m3uWithoutKnownAddressKeepsOldProgrammes() async throws {
        let source = m3uSource()
        let fixture = try await makeFixture(
            source: source, secret: Data("https://provider.example/playlist.m3u".utf8)
        )
        let importer = SourceImporter(
            transport: HTTPTransport { _ in throw URLError(.fileDoesNotExist) },
            store: fixture.store, cache: fixture.cache
        )

        let outcome = try await importer.refreshProgrammes(source)

        #expect(outcome == .unavailable)
        #expect(try await titles(fixture.cache, source) == ["Alte Sendung"])
    }

    @Test func m3uWithDerivableAddressRefreshes() async throws {
        let source = m3uSource()
        let fixture = try await makeFixture(
            source: source, secret: Data("https://provider.example/get.php?username=a&password=b".utf8)
        )
        let importer = SourceImporter(
            transport: HTTPTransport { [xmltv] _ in Data(xmltv.utf8) },
            store: fixture.store, cache: fixture.cache
        )

        let outcome = try await importer.refreshProgrammes(source)

        #expect(outcome == .refreshed(programmeCount: 1))
        #expect(try await titles(fixture.cache, source) == ["Neue Sendung"])
        let state = try await fixture.cache.programmeRefreshState(sourceID: source.id)
        #expect(state.originRaw == M3UEPGAddressResolution.Origin.derived.storageRaw)
    }
}

private final class RequestedPaths: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [String] = []

    var paths: [String] {
        lock.withLock { stored }
    }

    func add(_ path: String) {
        lock.withLock { stored.append(path) }
    }
}
