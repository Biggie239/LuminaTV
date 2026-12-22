import Foundation
import IPTVModels
import IPTVProviders
import Testing
@testable import IPTVSync

/// B-893: Der Resolver reicht die Anfrage-Header der Playlist zusammen mit der Adresse durch.
@Suite struct StreamURLResolverRequestHintsTests {
    private let hintedURL = "http://provider.example/live/user/pass/101.ts?token=abc"
    private let plainURL = "http://provider.example/live/user/pass/202.ts"

    private var playlist: String {
        """
        #EXTM3U
        #EXTINF:-1,Mit Header
        #EXTVLCOPT:http-user-agent=TestAgent
        \(hintedURL)
        #EXTINF:-1,Ohne Header
        \(plainURL)
        """
    }

    private func makeSource() -> SourceSnapshot {
        SourceSnapshot(id: UUID(), kind: .m3uURL, displayName: "M3U", credentialRef: UUID(), createdAt: Date())
    }

    private func makeResolver(source: SourceSnapshot, playlist: @escaping @Sendable () -> String)
        throws -> StreamURLResolver {
        let store = InMemoryCredentialStore()
        try store.save(
            credentialRef: try #require(source.credentialRef),
            secret: Data("http://provider.example/playlist.m3u".utf8)
        )
        return StreamURLResolver(transport: HTTPTransport { _ in Data(playlist().utf8) }, store: store)
    }

    private func item(
        streamID: String, normalizedKey: String? = nil, streamURL: String? = nil,
        kind: ChannelKind = .live, sourceID: UUID
    ) -> PlayableItem {
        PlayableItem(channelSnapshot: CachedChannelSnapshot(
            streamID: streamID, name: "K", streamURL: streamURL, kind: kind,
            normalizedStreamKey: normalizedKey, sourceID: sourceID
        ), title: "K")
    }

    @Test func exactKeyReturnsHeaders() async throws {
        let source = makeSource()
        let text = playlist
        let resolver = try makeResolver(source: source) { text }
        let resolved = try await resolver.resolveStream(
            item: item(streamID: ImportMapping.stableDigest(hintedURL), sourceID: source.id),
            source: source, allowsCellular: true
        )
        #expect(resolved.url.absoluteString == hintedURL)
        #expect(resolved.requestHints?.userAgent == "TestAgent")
    }

    @Test func normalizedKeyFallbackReturnsHeaders() async throws {
        let source = makeSource()
        let text = playlist
        let resolver = try makeResolver(source: source) { text }
        // Rotierter Token: exakter Digest passt nicht mehr, der normalisierte Schlüssel schon.
        let rotated = "http://provider.example/live/user/pass/101.ts?token=old"
        let resolved = try await resolver.resolveStream(
            item: item(
                streamID: ImportMapping.stableDigest(rotated),
                normalizedKey: ImportMapping.normalizedKey(rotated), sourceID: source.id
            ),
            source: source, allowsCellular: true
        )
        #expect(resolved.url.absoluteString == hintedURL)
        #expect(resolved.requestHints?.userAgent == "TestAgent")
    }

    @Test func entryWithoutHeadersGetsNone() async throws {
        let source = makeSource()
        let text = playlist
        let resolver = try makeResolver(source: source) { text }
        let resolved = try await resolver.resolveStream(
            item: item(streamID: ImportMapping.stableDigest(plainURL), sourceID: source.id),
            source: source, allowsCellular: true
        )
        #expect(resolved.url.absoluteString == plainURL)
        #expect(resolved.requestHints == nil)
    }

    @Test func invalidateCacheDropsHeadersUntilNextRefetch() async throws {
        let source = makeSource()
        let box = PlaylistBox(playlist)
        let resolver = try makeResolver(source: source) { box.value }
        let target = item(streamID: ImportMapping.stableDigest(hintedURL), sourceID: source.id)
        _ = try await resolver.resolveStream(item: target, source: source, allowsCellular: true)

        // Die Playlist verliert den Header; nach dem Verwerfen darf nichts Altes überleben.
        box.value = "#EXTM3U\n#EXTINF:-1,Mit Header\n\(hintedURL)"
        await resolver.invalidateCache(sourceID: source.id)
        let after = try await resolver.resolveStream(item: target, source: source, allowsCellular: true)
        #expect(after.url.absoluteString == hintedURL)
        #expect(after.requestHints == nil)
    }

    @Test func evictSourceDropsHeaders() async throws {
        let source = makeSource()
        let box = PlaylistBox(playlist)
        let resolver = try makeResolver(source: source) { box.value }
        let target = item(streamID: ImportMapping.stableDigest(hintedURL), sourceID: source.id)
        _ = try await resolver.resolveStream(item: target, source: source, allowsCellular: true)

        box.value = "#EXTM3U\n#EXTINF:-1,Mit Header\n\(hintedURL)"
        await resolver.evictSource(sourceID: source.id)
        let after = try await resolver.resolveStream(item: target, source: source, allowsCellular: true)
        #expect(after.requestHints == nil)
    }

    @Test func cachedStreamURLCarriesNoHeaders() async throws {
        let source = makeSource()
        let text = playlist
        let resolver = try makeResolver(source: source) { text }
        let resolved = try await resolver.resolveStream(
            item: item(streamID: "abc", streamURL: "http://provider.example/direct.ts", sourceID: source.id),
            source: source, allowsCellular: true
        )
        #expect(resolved.url.absoluteString == "http://provider.example/direct.ts")
        #expect(resolved.requestHints == nil)
    }

    @Test func xtreamCarriesNoHeaders() async throws {
        let source = SourceSnapshot(
            id: UUID(), kind: .xtream, displayName: "X", credentialRef: UUID(), createdAt: Date()
        )
        let store = InMemoryCredentialStore()
        try store.save(
            credentialRef: try #require(source.credentialRef),
            secret: try XtreamCredentialPayload(
                host: "provider.example", port: 8080, username: "u", password: "p", https: false
            ).encoded()
        )
        let resolver = StreamURLResolver(transport: HTTPTransport { _ in Data() }, store: store)
        let resolved = try await resolver.resolveStream(
            item: item(streamID: "101", sourceID: source.id), source: source, allowsCellular: true
        )
        #expect(resolved.requestHints == nil)
        #expect(resolved.url.path.contains("/live/u/p/101"))
    }

    @Test func resolvePlayURLStillReturnsTheSameAddress() async throws {
        let source = makeSource()
        let text = playlist
        let resolver = try makeResolver(source: source) { text }
        let url = try await resolver.resolvePlayURL(
            item: item(streamID: ImportMapping.stableDigest(hintedURL), sourceID: source.id), source: source
        )
        #expect(url.absoluteString == hintedURL)
    }
}

private final class PlaylistBox: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: String
    init(_ value: String) { stored = value }
    var value: String {
        get { lock.lock(); defer { lock.unlock() }; return stored }
        set { lock.lock(); stored = newValue; lock.unlock() }
    }
}
