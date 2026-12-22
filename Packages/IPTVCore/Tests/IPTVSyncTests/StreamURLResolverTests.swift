import Foundation
import IPTVModels
import IPTVProviders
import Testing
@testable import IPTVSync

@Suite struct StreamURLResolverTests {
    private func makeSource(kind: SourceKind = .xtream, credentialRef: UUID? = UUID()) -> SourceSnapshot {
        SourceSnapshot(id: UUID(), kind: kind, displayName: "Test-Quelle", credentialRef: credentialRef, createdAt: Date())
    }

    private func makeChannel(
        streamID: String = "101",
        kind: ChannelKind = .live,
        streamURL: String? = nil,
        containerExtension: String? = nil,
        normalizedStreamKey: String? = nil,
        sourceID: UUID
    ) -> CachedChannelSnapshot {
        CachedChannelSnapshot(
            streamID: streamID,
            name: "Test-Kanal",
            streamURL: streamURL,
            kind: kind,
            normalizedStreamKey: normalizedStreamKey,
            containerExtension: containerExtension,
            sourceID: sourceID
        )
    }

    private func makeXtreamPayload() -> XtreamCredentialPayload {
        XtreamCredentialPayload(host: "provider.example", port: 8080, username: "demo_user", password: "secret", https: false)
    }

    private func failingTransport() -> HTTPTransport {
        HTTPTransport { _ in throw URLError(.fileDoesNotExist) }
    }

    // MARK: - Xtream: Live

    @Test func resolvesXtreamLiveURLWithDefaultExtension() async throws {
        let source = makeSource()
        let store = InMemoryCredentialStore()
        try store.save(credentialRef: try #require(source.credentialRef), secret: try makeXtreamPayload().encoded())
        let channel = makeChannel(streamID: "101", kind: .live, sourceID: source.id)
        let resolver = StreamURLResolver(transport: failingTransport(), store: store)

        let url = try await resolver.resolvePlayURL(channel: channel, source: source)

        let path = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false)).percentEncodedPath
        #expect(path.contains("/live/demo_user/secret/101"))
        #expect(path.hasSuffix(".ts"))
    }

    @Test func resolvesXtreamLiveURLUsingContainerExtension() async throws {
        let source = makeSource()
        let store = InMemoryCredentialStore()
        try store.save(credentialRef: try #require(source.credentialRef), secret: try makeXtreamPayload().encoded())
        let channel = makeChannel(streamID: "101", kind: .live, containerExtension: "m3u8", sourceID: source.id)
        let resolver = StreamURLResolver(transport: failingTransport(), store: store)

        let url = try await resolver.resolvePlayURL(channel: channel, source: source)

        #expect(try #require(URLComponents(url: url, resolvingAgainstBaseURL: false)).percentEncodedPath.hasSuffix(".m3u8"))
    }

    // MARK: - Xtream: VOD

    @Test func resolvesXtreamVODURLWithContainerExtension() async throws {
        let source = makeSource()
        let store = InMemoryCredentialStore()
        try store.save(credentialRef: try #require(source.credentialRef), secret: try makeXtreamPayload().encoded())
        let channel = makeChannel(streamID: "9001", kind: .vod, containerExtension: "mkv", sourceID: source.id)
        let resolver = StreamURLResolver(transport: failingTransport(), store: store)

        let url = try await resolver.resolvePlayURL(channel: channel, source: source)

        let path = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false)).percentEncodedPath
        #expect(path.contains("/movie/demo_user/secret/9001"))
        #expect(path.hasSuffix(".mkv"))
    }

    @Test func resolvesXtreamVODURLWithDefaultExtension() async throws {
        let source = makeSource()
        let store = InMemoryCredentialStore()
        try store.save(credentialRef: try #require(source.credentialRef), secret: try makeXtreamPayload().encoded())
        let channel = makeChannel(streamID: "9001", kind: .vod, sourceID: source.id)
        let resolver = StreamURLResolver(transport: failingTransport(), store: store)

        let url = try await resolver.resolvePlayURL(channel: channel, source: source)

        #expect(try #require(URLComponents(url: url, resolvingAgainstBaseURL: false)).percentEncodedPath.hasSuffix(".mp4"))
    }

    // MARK: - Xtream: Serien-Episoden

    @Test func resolvesXtreamSeriesEpisodeURLWithDefaultExtension() async throws {
        // Episoden-Item (aus seriesInfo, kein Cache-Kanal) — Kennung ist die Episoden-ID.
        let source = makeSource()
        let store = InMemoryCredentialStore()
        try store.save(credentialRef: try #require(source.credentialRef), secret: try makeXtreamPayload().encoded())
        let item = PlayableItem(streamID: "70001", title: "Ankunft", kind: .series, sourceID: source.id)
        let resolver = StreamURLResolver(transport: failingTransport(), store: store)

        let url = try await resolver.resolvePlayURL(item: item, source: source)

        let path = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false)).percentEncodedPath
        #expect(path.contains("/series/demo_user/secret/70001"))
        #expect(path.hasSuffix(".mp4"))
    }

    @Test func resolvesXtreamSeriesEpisodeURLUsingContainerExtension() async throws {
        let source = makeSource()
        let store = InMemoryCredentialStore()
        try store.save(credentialRef: try #require(source.credentialRef), secret: try makeXtreamPayload().encoded())
        let item = PlayableItem(streamID: "70001", title: "Ankunft", kind: .series, containerExtension: "mkv", sourceID: source.id)
        let resolver = StreamURLResolver(transport: failingTransport(), store: store)

        let url = try await resolver.resolvePlayURL(item: item, source: source)

        #expect(try #require(URLComponents(url: url, resolvingAgainstBaseURL: false)).percentEncodedPath.hasSuffix(".mkv"))
    }

    @Test func xtreamBlankContainerExtensionFallsBackToDefault() async throws {
        // Panels liefern auch `container_extension: ""` — leere Extension muss wie fehlende
        // behandelt werden, sonst endet die URL auf "{id}.".
        let source = makeSource()
        let store = InMemoryCredentialStore()
        try store.save(credentialRef: try #require(source.credentialRef), secret: try makeXtreamPayload().encoded())
        let item = PlayableItem(streamID: "70001", title: "Ankunft", kind: .series, containerExtension: "", sourceID: source.id)
        let resolver = StreamURLResolver(transport: failingTransport(), store: store)

        let url = try await resolver.resolvePlayURL(item: item, source: source)

        #expect(try #require(URLComponents(url: url, resolvingAgainstBaseURL: false)).percentEncodedPath.hasSuffix("/70001.mp4"))
    }

    @Test func xtreamSeriesItemWithNonNumericStreamIDThrowsInvalidSource() async throws {
        let source = makeSource()
        let store = InMemoryCredentialStore()
        try store.save(credentialRef: try #require(source.credentialRef), secret: try makeXtreamPayload().encoded())
        let item = PlayableItem(streamID: "not-a-number", title: "Ankunft", kind: .series, sourceID: source.id)
        let resolver = StreamURLResolver(transport: failingTransport(), store: store)

        await #expect(throws: ResolveError.invalidSource) {
            _ = try await resolver.resolvePlayURL(item: item, source: source)
        }
    }

    @Test func cachedSeriesChannelThrowsUnsupportedKind() async throws {
        // Gecachte `.series`-Zeilen tragen die SERIEN-ID — der Kanal-Weg darf daraus keine
        // Episoden-URL bauen (Regressionsschutz), Vorher-Verhalten bleibt.
        let source = makeSource()
        let store = InMemoryCredentialStore()
        try store.save(credentialRef: try #require(source.credentialRef), secret: try makeXtreamPayload().encoded())
        let channel = makeChannel(streamID: "500", kind: .series, sourceID: source.id)
        let resolver = StreamURLResolver(transport: failingTransport(), store: store)

        await #expect(throws: ResolveError.unsupportedKind) {
            _ = try await resolver.resolvePlayURL(channel: channel, source: source)
        }
    }

    // M3U-`.series`-Resolving (B-410 Teil 2): siehe „M3U: `.series` löst wie
    // `.vod`/`.live`"-Block unten in der M3U-Sektion — beide Auflösungswege (gecachte `streamURL`,
    // Playlist-Digest-Fallback) UND der unveränderte Xtream-Pfad sind dort abgedeckt.

    // MARK: - Fehlerpfade

    @Test func missingCredentialRefThrowsMissingCredential() async throws {
        let source = makeSource(credentialRef: nil)
        let store = InMemoryCredentialStore()
        let channel = makeChannel(sourceID: source.id)
        let resolver = StreamURLResolver(transport: failingTransport(), store: store)

        await #expect(throws: ResolveError.missingCredential) {
            _ = try await resolver.resolvePlayURL(channel: channel, source: source)
        }
    }

    @Test func unresolvableCredentialThrowsMissingCredential() async throws {
        // credentialRef gesetzt, aber nie im Store gespeichert.
        let source = makeSource()
        let store = InMemoryCredentialStore()
        let channel = makeChannel(sourceID: source.id)
        let resolver = StreamURLResolver(transport: failingTransport(), store: store)

        await #expect(throws: ResolveError.missingCredential) {
            _ = try await resolver.resolvePlayURL(channel: channel, source: source)
        }
    }

    @Test func garbageXtreamPayloadThrowsInvalidSource() async throws {
        let source = makeSource()
        let store = InMemoryCredentialStore()
        try store.save(credentialRef: try #require(source.credentialRef), secret: Data("not a valid payload".utf8))
        let channel = makeChannel(sourceID: source.id)
        let resolver = StreamURLResolver(transport: failingTransport(), store: store)

        await #expect(throws: ResolveError.invalidSource) {
            _ = try await resolver.resolvePlayURL(channel: channel, source: source)
        }
    }

    @Test func nonNumericStreamIDThrowsInvalidSource() async throws {
        let source = makeSource()
        let store = InMemoryCredentialStore()
        try store.save(credentialRef: try #require(source.credentialRef), secret: try makeXtreamPayload().encoded())
        let channel = makeChannel(streamID: "not-a-number", sourceID: source.id)
        let resolver = StreamURLResolver(transport: failingTransport(), store: store)

        await #expect(throws: ResolveError.invalidSource) {
            _ = try await resolver.resolvePlayURL(channel: channel, source: source)
        }
    }

    // MARK: - M3U

    private let m3uFixturePlaylist = """
    #EXTM3U
    #EXTINF:-1 tvg-id="ch1",Channel One
    http://provider.example/live/user/pass/101.ts
    #EXTINF:-1 tvg-id="ch2",Channel Two
    http://provider.example/live/user/pass/202.ts
    """

    /// Tor-Transport für Reentranz-Tests: der erste Abruf blockiert, bis `open()` gerufen wird;
    /// zählt alle Anfragen. Nur-Test-Code, Zugriff über NSLock serialisiert.
    private final class GatedTransportBox: @unchecked Sendable {
        private let lock = NSLock()
        private let playlist: Data
        private var continuations: [CheckedContinuation<Void, Never>] = []
        private var isOpen = false
        private var _requestCount = 0
        private var requestedContinuation: CheckedContinuation<Void, Never>?

        init(playlist: Data) { self.playlist = playlist }

        var requestCount: Int {
            lock.lock(); defer { lock.unlock() }
            return _requestCount
        }

        func awaitGate() async throws -> Data {
            let shouldWait: Bool = {
                lock.lock(); defer { lock.unlock() }
                _requestCount += 1
                requestedContinuation?.resume()
                requestedContinuation = nil
                return !isOpen
            }()
            if shouldWait {
                await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
                    lock.lock(); defer { lock.unlock() }
                    if isOpen { c.resume() } else { continuations.append(c) }
                }
            }
            return playlist
        }

        /// Wartet, bis der erste Request den Transport erreicht hat (deterministisch statt sleep).
        func waitUntilRequested() async {
            let alreadyRequested: Bool = {
                lock.lock(); defer { lock.unlock() }
                return _requestCount > 0
            }()
            if alreadyRequested { return }
            await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
                lock.lock(); defer { lock.unlock() }
                if _requestCount > 0 { c.resume() } else { requestedContinuation = c }
            }
        }

        func open() {
            lock.lock()
            isOpen = true
            let pending = continuations
            continuations = []
            lock.unlock()
            pending.forEach { $0.resume() }
        }
    }

    /// Zählt jeden `data`-Aufruf mit — für die Cache-/Refetch-Assertions ("genau ein Refetch").
    private final class CountingTransportBox: @unchecked Sendable {
        private let lock = NSLock()
        private var _callCount = 0
        var response: () throws -> Data = { Data() }

        var callCount: Int {
            lock.lock()
            defer { lock.unlock() }
            return _callCount
        }

        func recordCall() throws -> Data {
            lock.lock()
            _callCount += 1
            lock.unlock()
            return try response()
        }
    }

    private func makeM3USource(credentialRef: UUID? = UUID()) -> SourceSnapshot {
        SourceSnapshot(id: UUID(), kind: .m3uURL, displayName: "M3U-Quelle", credentialRef: credentialRef, createdAt: Date())
    }

    @Test func resolvesM3UDirectlyFromCachedStreamURLWithoutTransportCall() async throws {
        let source = makeM3USource()
        let store = InMemoryCredentialStore()
        try store.save(credentialRef: try #require(source.credentialRef), secret: Data("http://provider.example/playlist.m3u".utf8))
        let channel = makeChannel(streamID: "abc", streamURL: "http://provider.example/live/direct.ts", sourceID: source.id)

        let box = CountingTransportBox()
        let transport = HTTPTransport { _ in try box.recordCall() }
        let resolver = StreamURLResolver(transport: transport, store: store)

        let url = try await resolver.resolvePlayURL(channel: channel, source: source)

        #expect(url.absoluteString == "http://provider.example/live/direct.ts")
        #expect(box.callCount == 0)
    }

    @Test func resolvesM3UByDigestAfterRefetch() async throws {
        let source = makeM3USource()
        let store = InMemoryCredentialStore()
        try store.save(credentialRef: try #require(source.credentialRef), secret: Data("http://provider.example/playlist.m3u".utf8))

        let targetURL = "http://provider.example/live/user/pass/101.ts"
        let streamID = ImportMapping.stableDigest(targetURL)
        let channel = makeChannel(streamID: streamID, sourceID: source.id)

        let box = CountingTransportBox()
        box.response = { Data(self.m3uFixturePlaylist.utf8) }
        let transport = HTTPTransport { _ in try box.recordCall() }
        let resolver = StreamURLResolver(transport: transport, store: store)

        let url = try await resolver.resolvePlayURL(channel: channel, source: source)

        #expect(url.absoluteString == targetURL)
        #expect(box.callCount == 1)
    }

    // MARK: - M3U: `.series` löst wie `.vod`/`.live` (B-410 Teil 2)
    //
    // Die B-415-Kind-Heuristik klassifiziert M3U-Einträge seit diesem Branch anhand von Namens-/
    // Gruppen-/URL-Mustern statt pauschal `.live` — ein per Heuristik erkannter `.series`-Eintrag
    // ist dabei KEIN Episoden-Container (anders als bei Xtream, siehe
    // `cachedSeriesChannelThrowsUnsupportedKind` unten, unverändert), sondern eine gewöhnliche,
    // direkt abspielbare Playlist-Zeile. `resolveM3U` darf deshalb nicht mehr pauschal
    // `unsupportedKind` werfen — beide Auflösungswege müssen identisch zu `.vod`/`.live`
    // funktionieren (gecachte `streamURL` UND Playlist-Digest-Fallback).

    @Test func resolvesM3USeriesDirectlyFromCachedStreamURLWithoutTransportCall() async throws {
        // Mirror von `resolvesM3UDirectlyFromCachedStreamURLWithoutTransportCall`, nur mit
        // `kind: .series` statt dem Default `.live`.
        let source = makeM3USource()
        let store = InMemoryCredentialStore()
        try store.save(credentialRef: try #require(source.credentialRef), secret: Data("http://provider.example/playlist.m3u".utf8))
        let channel = makeChannel(
            streamID: "abc", kind: .series, streamURL: "http://provider.example/series/direct.mkv", sourceID: source.id
        )

        let box = CountingTransportBox()
        let transport = HTTPTransport { _ in try box.recordCall() }
        let resolver = StreamURLResolver(transport: transport, store: store)

        let url = try await resolver.resolvePlayURL(channel: channel, source: source)

        #expect(url.absoluteString == "http://provider.example/series/direct.mkv")
        #expect(box.callCount == 0)
    }

    @Test func resolvesM3USeriesByDigestAfterRefetch() async throws {
        // Mirror von `resolvesM3UByDigestAfterRefetch`, nur mit `kind: .series`.
        let source = makeM3USource()
        let store = InMemoryCredentialStore()
        try store.save(credentialRef: try #require(source.credentialRef), secret: Data("http://provider.example/playlist.m3u".utf8))

        let targetURL = "http://provider.example/live/user/pass/101.ts"
        let streamID = ImportMapping.stableDigest(targetURL)
        let channel = makeChannel(streamID: streamID, kind: .series, sourceID: source.id)

        let box = CountingTransportBox()
        box.response = { Data(self.m3uFixturePlaylist.utf8) }
        let transport = HTTPTransport { _ in try box.recordCall() }
        let resolver = StreamURLResolver(transport: transport, store: store)

        let url = try await resolver.resolvePlayURL(channel: channel, source: source)

        #expect(url.absoluteString == targetURL)
        #expect(box.callCount == 1)
    }

    @Test func resolvesM3USeriesPlayableItemDirectlyFromCachedStreamURL() async throws {
        // Deckt auch den `PlayableItem`-Einstiegspunkt ab (den `PlayerScreen` tatsächlich nutzt,
        // siehe `resolvePlayURL(item:source:)`), nicht nur den `CachedChannelSnapshot`-Weg oben.
        let source = makeM3USource()
        let store = InMemoryCredentialStore()
        try store.save(credentialRef: try #require(source.credentialRef), secret: Data("http://provider.example/playlist.m3u".utf8))
        let item = PlayableItem(
            streamID: "abc", title: "Ankunft", kind: .series,
            streamURL: "http://provider.example/series/direct.mkv", sourceID: source.id
        )

        let box = CountingTransportBox()
        let transport = HTTPTransport { _ in try box.recordCall() }
        let resolver = StreamURLResolver(transport: transport, store: store)

        let url = try await resolver.resolvePlayURL(item: item, source: source)

        #expect(url.absoluteString == "http://provider.example/series/direct.mkv")
        #expect(box.callCount == 0)
    }

    @Test func xtreamSeriesChannelStillThrowsUnsupportedKindAfterM3UFix() async throws {
        // Regressionsguard: die M3U-Öffnung darf den Xtream-Guard nicht mitlockern — eine
        // gecachte Xtream-`.series`-Zeile trägt weiterhin die SERIEN-ID (kein Episoden-Item) und
        // muss unverändert scheitern (siehe `cachedSeriesChannelThrowsUnsupportedKind`).
        let source = makeSource()
        let store = InMemoryCredentialStore()
        try store.save(credentialRef: try #require(source.credentialRef), secret: try makeXtreamPayload().encoded())
        let channel = makeChannel(streamID: "500", kind: .series, sourceID: source.id)
        let resolver = StreamURLResolver(transport: failingTransport(), store: store)

        await #expect(throws: ResolveError.unsupportedKind) {
            _ = try await resolver.resolvePlayURL(channel: channel, source: source)
        }
    }

    @Test func secondResolveOfSameSourceReusesInMemoryCache() async throws {
        let source = makeM3USource()
        let store = InMemoryCredentialStore()
        try store.save(credentialRef: try #require(source.credentialRef), secret: Data("http://provider.example/playlist.m3u".utf8))

        let firstURL = "http://provider.example/live/user/pass/101.ts"
        let secondURL = "http://provider.example/live/user/pass/202.ts"
        let firstChannel = makeChannel(streamID: ImportMapping.stableDigest(firstURL), sourceID: source.id)
        let secondChannel = makeChannel(streamID: ImportMapping.stableDigest(secondURL), sourceID: source.id)

        let box = CountingTransportBox()
        box.response = { Data(self.m3uFixturePlaylist.utf8) }
        let transport = HTTPTransport { _ in try box.recordCall() }
        let resolver = StreamURLResolver(transport: transport, store: store)

        _ = try await resolver.resolvePlayURL(channel: firstChannel, source: source)
        let secondResolvedURL = try await resolver.resolvePlayURL(channel: secondChannel, source: source)

        #expect(secondResolvedURL.absoluteString == secondURL)
        // Beide Kanäle stammen aus derselben Playlist — der zweite Resolve darf NICHT erneut fetchen.
        #expect(box.callCount == 1)
    }

    @Test func unknownM3UStreamIDThrowsChannelNotFoundAfterExactlyOneRefetch() async throws {
        let source = makeM3USource()
        let store = InMemoryCredentialStore()
        try store.save(credentialRef: try #require(source.credentialRef), secret: Data("http://provider.example/playlist.m3u".utf8))
        let channel = makeChannel(streamID: "digest-of-nothing", sourceID: source.id)

        let box = CountingTransportBox()
        box.response = { Data(self.m3uFixturePlaylist.utf8) }
        let transport = HTTPTransport { _ in try box.recordCall() }
        let resolver = StreamURLResolver(transport: transport, store: store)

        await #expect(throws: ResolveError.channelNotFound) {
            _ = try await resolver.resolvePlayURL(channel: channel, source: source)
        }
        #expect(box.callCount == 1)
    }

    @Test func repeatedTapsOnDeadChannelDoNotRefetchAgain() async throws {
        let source = makeM3USource()
        let store = InMemoryCredentialStore()
        try store.save(credentialRef: try #require(source.credentialRef), secret: Data("http://provider.example/playlist.m3u".utf8))
        // Latch greift bewusst nur bei Zeilen MIT normalizedStreamKey (Alt-Zeilen ohne Key
        // werden nicht verriegelt, da ihr Fallback nie greifen kann) — Key daher setzen.
        let deadChannel = makeChannel(streamID: "digest-of-nothing", normalizedStreamKey: "norm-of-nothing", sourceID: source.id)

        let box = CountingTransportBox()
        box.response = { Data(self.m3uFixturePlaylist.utf8) }
        let transport = HTTPTransport { _ in try box.recordCall() }
        let resolver = StreamURLResolver(transport: transport, store: store)

        // Erster Tap: ein Refetch, dann channelNotFound. Zweiter + dritter Tap auf denselben
        // toten Kanal: Negativ-Gedächtnis greift — KEIN weiterer Playlist-Download.
        for _ in 0..<3 {
            await #expect(throws: ResolveError.channelNotFound) {
                _ = try await resolver.resolvePlayURL(channel: deadChannel, source: source)
            }
        }
        #expect(box.callCount == 1)

        // Ein lebender Kanal derselben Quelle bleibt über den Cache auflösbar (kein neuer Fetch).
        let aliveURL = "http://provider.example/live/user/pass/101.ts"
        let alive = makeChannel(streamID: ImportMapping.stableDigest(aliveURL), sourceID: source.id)
        let resolved = try await resolver.resolvePlayURL(channel: alive, source: source)
        #expect(resolved.absoluteString == aliveURL)
        #expect(box.callCount == 1)
    }

    @Test func m3uPlaylistFetchFailureMapsToNetworkError() async throws {
        let source = makeM3USource()
        let store = InMemoryCredentialStore()
        try store.save(credentialRef: try #require(source.credentialRef), secret: Data("http://provider.example/playlist.m3u".utf8))
        let channel = makeChannel(streamID: "irrelevant", sourceID: source.id)

        let transport = HTTPTransport { _ in throw URLError(.notConnectedToInternet) }
        let resolver = StreamURLResolver(transport: transport, store: store)

        await #expect(throws: ResolveError.network(.notConnectedToInternet)) {
            _ = try await resolver.resolvePlayURL(channel: channel, source: source)
        }
    }

    @Test func brokenM3UPlaylistThrowsInvalidSource() async throws {
        let source = makeM3USource()
        let store = InMemoryCredentialStore()
        try store.save(credentialRef: try #require(source.credentialRef), secret: Data("http://provider.example/playlist.m3u".utf8))
        let channel = makeChannel(streamID: "irrelevant", sourceID: source.id)

        let transport = HTTPTransport { _ in Data() }
        let resolver = StreamURLResolver(transport: transport, store: store)

        await #expect(throws: ResolveError.invalidSource) {
            _ = try await resolver.resolvePlayURL(channel: channel, source: source)
        }
    }

    @Test func querySelectedChannelsResolveDistinctly() async throws {
        // play.php?channel=1 vs. ?channel=2: exakter Schlüssel hält die Kanäle auseinander.
        let source = makeM3USource()
        let store = InMemoryCredentialStore()
        try store.save(credentialRef: try #require(source.credentialRef), secret: Data("http://provider.example/playlist.m3u".utf8))

        let playlist = """
        #EXTM3U
        #EXTINF:-1,Kanal Eins
        http://provider.example/play.php?channel=1
        #EXTINF:-1,Kanal Zwei
        http://provider.example/play.php?channel=2
        """
        let transport = HTTPTransport { _ in Data(playlist.utf8) }
        let resolver = StreamURLResolver(transport: transport, store: store)

        let one = makeChannel(
            streamID: ImportMapping.stableDigest("http://provider.example/play.php?channel=1"),
            normalizedStreamKey: ImportMapping.normalizedKey("http://provider.example/play.php?channel=1"),
            sourceID: source.id
        )
        let two = makeChannel(
            streamID: ImportMapping.stableDigest("http://provider.example/play.php?channel=2"),
            normalizedStreamKey: ImportMapping.normalizedKey("http://provider.example/play.php?channel=2"),
            sourceID: source.id
        )

        let urlOne = try await resolver.resolvePlayURL(channel: one, source: source)
        let urlTwo = try await resolver.resolvePlayURL(channel: two, source: source)
        #expect(urlOne.absoluteString.hasSuffix("channel=1"))
        #expect(urlTwo.absoluteString.hasSuffix("channel=2"))
    }

    @Test func rotatedTokenHealsViaNormalizedFallback() async throws {
        // Import sah token=old; die frische Playlist liefert token=new → exakter Match scheitert,
        // der normalisierte Zweitschlüssel findet den Kanal trotzdem.
        let source = makeM3USource()
        let store = InMemoryCredentialStore()
        try store.save(credentialRef: try #require(source.credentialRef), secret: Data("http://provider.example/playlist.m3u".utf8))

        let freshPlaylist = """
        #EXTM3U
        #EXTINF:-1,Signierter Kanal
        http://provider.example/live/stream/1.ts?token=new999
        """
        let transport = HTTPTransport { _ in Data(freshPlaylist.utf8) }
        let resolver = StreamURLResolver(transport: transport, store: store)

        let importTimeURL = "http://provider.example/live/stream/1.ts?token=old111"
        let channel = makeChannel(
            streamID: ImportMapping.stableDigest(importTimeURL),
            normalizedStreamKey: ImportMapping.normalizedKey(importTimeURL),
            sourceID: source.id
        )

        let resolved = try await resolver.resolvePlayURL(channel: channel, source: source)
        #expect(resolved.absoluteString.hasSuffix("token=new999"))
    }

    @Test func concurrentResolvesCoalesceIntoOneRefetch() async throws {
        // Zwei parallele Resolves derselben Quelle teilen sich EINEN Playlist-Download.
        let source = makeM3USource()
        let store = InMemoryCredentialStore()
        try store.save(credentialRef: try #require(source.credentialRef), secret: Data("http://provider.example/playlist.m3u".utf8))

        let box = CountingTransportBox()
        box.response = { Data(self.m3uFixturePlaylist.utf8) }
        let transport = HTTPTransport { _ in try box.recordCall() }
        let resolver = StreamURLResolver(transport: transport, store: store)

        let urlOne = "http://provider.example/live/user/pass/101.ts"
        let urlTwo = "http://provider.example/live/user/pass/202.ts"
        let one = makeChannel(streamID: ImportMapping.stableDigest(urlOne), sourceID: source.id)
        let two = makeChannel(streamID: ImportMapping.stableDigest(urlTwo), sourceID: source.id)

        async let first = resolver.resolvePlayURL(channel: one, source: source)
        async let second = resolver.resolvePlayURL(channel: two, source: source)
        let (a, b) = try await (first, second)

        #expect(a.absoluteString == urlOne)
        #expect(b.absoluteString == urlTwo)
        #expect(box.callCount == 1)
    }

    @Test func staleInFlightRefetchDoesNotResurrectInvalidatedCache() async throws {
        // Epoch-Guard: ein Refetch, der VOR invalidateCache startete, darf sein Ergebnis danach
        // nicht committen — der nächste Resolve muss frisch laden.
        let source = makeM3USource()
        let store = InMemoryCredentialStore()
        try store.save(credentialRef: try #require(source.credentialRef), secret: Data("http://provider.example/playlist.m3u".utf8))

        // Tor-Transport: erster Abruf blockiert, bis das Tor geöffnet wird.
        let gate = GatedTransportBox(playlist: Data(m3uFixturePlaylist.utf8))
        let transport = HTTPTransport { _ in try await gate.awaitGate() }
        let resolver = StreamURLResolver(transport: transport, store: store)

        let aliveURL = "http://provider.example/live/user/pass/101.ts"
        let channel = makeChannel(streamID: ImportMapping.stableDigest(aliveURL), sourceID: source.id)

        // Resolve starten — hängt im Transport.
        let inFlight = Task { try await resolver.resolvePlayURL(channel: channel, source: source) }
        await gate.waitUntilRequested()

        // Währenddessen invalidieren (Retry-Semantik), dann das Tor öffnen.
        await resolver.invalidateCache(sourceID: source.id)
        gate.open()
        _ = try? await inFlight.value

        // Der veraltete Refetch darf nicht committet haben → nächster Resolve lädt FRISCH.
        _ = try await resolver.resolvePlayURL(channel: channel, source: source)
        #expect(gate.requestCount == 2)
    }

    @Test func retryForcesFreshResolutionForCachedURLChannels() async throws {
        // invalidateCache markiert die Quelle für Frisch-Abruf: auch Kanäle mit import-gecachter
        // streamURL bekommen beim Retry eine frische Adresse aus der Playlist (kein stiller No-Op).
        let source = makeM3USource()
        let store = InMemoryCredentialStore()
        try store.save(credentialRef: try #require(source.credentialRef), secret: Data("http://provider.example/playlist.m3u".utf8))

        let box = CountingTransportBox()
        box.response = { Data(self.m3uFixturePlaylist.utf8) }
        let transport = HTTPTransport { _ in try box.recordCall() }
        let resolver = StreamURLResolver(transport: transport, store: store)

        let cachedURL = "http://provider.example/live/user/pass/101.ts"
        let channel = makeChannel(
            streamID: ImportMapping.stableDigest(cachedURL),
            streamURL: cachedURL,
            normalizedStreamKey: ImportMapping.normalizedKey(cachedURL),
            sourceID: source.id
        )

        // Normalfall: gecachte URL, kein Netz.
        _ = try await resolver.resolvePlayURL(channel: channel, source: source)
        #expect(box.callCount == 0)

        // Retry: Frisch-Abruf erzwungen.
        await resolver.invalidateCache(sourceID: source.id)
        let fresh = try await resolver.resolvePlayURL(channel: channel, source: source)
        #expect(fresh.absoluteString == cachedURL)
        #expect(box.callCount == 1)

        // Danach wieder der schnelle Direkt-Pfad.
        _ = try await resolver.resolvePlayURL(channel: channel, source: source)
        #expect(box.callCount == 1)
    }

    @Test func legacyRowsWithoutNormalizedKeyAreNotLatched() async throws {
        // Alt-Zeilen (normalizedStreamKey nil) werden bei Miss NICHT verriegelt — ein
        // Quellen-Refresh heilt sie; ein Latch schaltete sie dauerhaft tot.
        let source = makeM3USource()
        let store = InMemoryCredentialStore()
        try store.save(credentialRef: try #require(source.credentialRef), secret: Data("http://provider.example/playlist.m3u".utf8))

        let box = CountingTransportBox()
        box.response = { Data(self.m3uFixturePlaylist.utf8) }
        let transport = HTTPTransport { _ in try box.recordCall() }
        let resolver = StreamURLResolver(transport: transport, store: store)

        let legacyDead = makeChannel(streamID: "rotated-away-digest", sourceID: source.id)

        await #expect(throws: ResolveError.channelNotFound) {
            _ = try await resolver.resolvePlayURL(channel: legacyDead, source: source)
        }
        await #expect(throws: ResolveError.channelNotFound) {
            _ = try await resolver.resolvePlayURL(channel: legacyDead, source: source)
        }
        // Kein Latch → jeder Tap durfte frisch nachladen (2 Fetches, nicht 1).
        #expect(box.callCount == 2)
    }

    @Test func invalidateCacheForcesFreshRefetch() async throws {
        // "Erneut versuchen": invalidateCache verwirft Maps + Negativ-Gedächtnis der Quelle —
        // der nächste Resolve lädt die Playlist frisch (abgelaufene Tokens heilen).
        let source = makeM3USource()
        let store = InMemoryCredentialStore()
        try store.save(credentialRef: try #require(source.credentialRef), secret: Data("http://provider.example/playlist.m3u".utf8))

        let box = CountingTransportBox()
        box.response = { Data(self.m3uFixturePlaylist.utf8) }
        let transport = HTTPTransport { _ in try box.recordCall() }
        let resolver = StreamURLResolver(transport: transport, store: store)

        let aliveURL = "http://provider.example/live/user/pass/101.ts"
        let channel = makeChannel(
            streamID: ImportMapping.stableDigest(aliveURL),
            normalizedStreamKey: ImportMapping.normalizedKey(aliveURL),
            sourceID: source.id
        )

        _ = try await resolver.resolvePlayURL(channel: channel, source: source)
        #expect(box.callCount == 1)

        await resolver.invalidateCache(sourceID: source.id)
        _ = try await resolver.resolvePlayURL(channel: channel, source: source)
        #expect(box.callCount == 2)
    }

    // MARK: - B-209: Eviction + LRU-Bound

    @Test func evictSourceForcesFreshRefetchOnNextResolve() async throws {
        // evictSource räumt den kompletten Laufzeit-Zustand — der nächste Resolve lädt frisch.
        let source = makeM3USource()
        let store = InMemoryCredentialStore()
        try store.save(credentialRef: try #require(source.credentialRef), secret: Data("http://provider.example/playlist.m3u".utf8))

        let box = CountingTransportBox()
        box.response = { Data(self.m3uFixturePlaylist.utf8) }
        let transport = HTTPTransport { _ in try box.recordCall() }
        let resolver = StreamURLResolver(transport: transport, store: store)

        let aliveURL = "http://provider.example/live/user/pass/101.ts"
        let channel = makeChannel(streamID: ImportMapping.stableDigest(aliveURL), sourceID: source.id)

        _ = try await resolver.resolvePlayURL(channel: channel, source: source)
        _ = try await resolver.resolvePlayURL(channel: channel, source: source)
        #expect(box.callCount == 1)

        await resolver.evictSource(sourceID: source.id)
        _ = try await resolver.resolvePlayURL(channel: channel, source: source)
        #expect(box.callCount == 2)
    }

    @Test func lruEvictsLeastRecentlyUsedSourceBeyondBound() async throws {
        // Mehr als 8 getrackte M3U-Quellen: die am längsten unbenutzte fliegt komplett raus,
        // jüngere behalten ihren Cache (die geteilte Instanz lebt prozesslang).
        let store = InMemoryCredentialStore()
        let box = CountingTransportBox()
        box.response = { Data(self.m3uFixturePlaylist.utf8) }
        let transport = HTTPTransport { _ in try box.recordCall() }
        let resolver = StreamURLResolver(transport: transport, store: store)

        let aliveURL = "http://provider.example/live/user/pass/101.ts"
        var sources: [SourceSnapshot] = []
        var channels: [CachedChannelSnapshot] = []
        for _ in 0..<9 {
            let source = makeM3USource()
            try store.save(credentialRef: try #require(source.credentialRef), secret: Data("http://provider.example/playlist.m3u".utf8))
            sources.append(source)
            channels.append(makeChannel(streamID: ImportMapping.stableDigest(aliveURL), sourceID: source.id))
        }

        // 9 Quellen je einmal auflösen — beim Stempeln der 9. wird Quelle 0 (älteste) verdrängt.
        for index in 0..<9 {
            _ = try await resolver.resolvePlayURL(channel: channels[index], source: sources[index])
        }
        #expect(box.callCount == 9)

        // Jüngste Quelle: Cache intakt, kein neuer Abruf.
        _ = try await resolver.resolvePlayURL(channel: channels[8], source: sources[8])
        #expect(box.callCount == 9)

        // Verdrängte Quelle 0: Maps sind weg → Frisch-Abruf.
        _ = try await resolver.resolvePlayURL(channel: channels[0], source: sources[0])
        #expect(box.callCount == 10)

        // Dabei wurde Quelle 1 (nun die älteste) verdrängt; Quelle 2 blieb gecacht.
        _ = try await resolver.resolvePlayURL(channel: channels[2], source: sources[2])
        #expect(box.callCount == 10)
        _ = try await resolver.resolvePlayURL(channel: channels[1], source: sources[1])
        #expect(box.callCount == 11)
    }

    @Test func lruSkipsSourcesWithActiveRefetch() async throws {
        // Eine Quelle, deren Playlist-Abruf gerade läuft, darf die LRU-Verdrängung nicht treffen —
        // der Epoch-Bump würde das In-Flight-Ergebnis verwerfen und der wartende Resolve endete
        // fälschlich mit channelNotFound.
        let store = InMemoryCredentialStore()
        let gatedSource = makeM3USource()
        // Eigene Playlist-URL für die getorte Quelle — der geteilte Transport unterscheidet daran.
        try store.save(credentialRef: try #require(gatedSource.credentialRef), secret: Data("http://gated.example/playlist.m3u".utf8))

        let gate = GatedTransportBox(playlist: Data(m3uFixturePlaylist.utf8))
        let transport = HTTPTransport { url in
            if url.host() == "gated.example" { return try await gate.awaitGate() }
            return Data(self.m3uFixturePlaylist.utf8)
        }
        let resolver = StreamURLResolver(transport: transport, store: store)

        let aliveURL = "http://provider.example/live/user/pass/101.ts"
        let gatedChannel = makeChannel(streamID: ImportMapping.stableDigest(aliveURL), sourceID: gatedSource.id)

        // Resolve der getorten Quelle starten — hängt im Transport (In-Flight registriert).
        let inFlight = Task { try await resolver.resolvePlayURL(channel: gatedChannel, source: gatedSource) }
        await gate.waitUntilRequested()

        // Währenddessen 9 weitere Quellen auflösen — der LRU-Überlauf muss an der getorten
        // Quelle vorbeigehen (sie wäre die älteste).
        for _ in 0..<9 {
            let source = makeM3USource()
            try store.save(credentialRef: try #require(source.credentialRef), secret: Data("http://provider.example/playlist.m3u".utf8))
            let channel = makeChannel(streamID: ImportMapping.stableDigest(aliveURL), sourceID: source.id)
            _ = try await resolver.resolvePlayURL(channel: channel, source: source)
        }

        gate.open()
        let url = try await inFlight.value
        #expect(url.absoluteString == aliveURL)
    }

    @Test func staleInFlightRefetchDoesNotResurrectEvictedSource() async throws {
        // Spiegel des invalidateCache-Epoch-Tests: evictSource ERHÖHT die Epoch (statt sie zu
        // entfernen) — ein vor der Eviction gestarteter Refetch darf danach nicht committen.
        let source = makeM3USource()
        let store = InMemoryCredentialStore()
        try store.save(credentialRef: try #require(source.credentialRef), secret: Data("http://provider.example/playlist.m3u".utf8))

        let gate = GatedTransportBox(playlist: Data(m3uFixturePlaylist.utf8))
        let transport = HTTPTransport { _ in try await gate.awaitGate() }
        let resolver = StreamURLResolver(transport: transport, store: store)

        let aliveURL = "http://provider.example/live/user/pass/101.ts"
        let channel = makeChannel(streamID: ImportMapping.stableDigest(aliveURL), sourceID: source.id)

        let inFlight = Task { try await resolver.resolvePlayURL(channel: channel, source: source) }
        await gate.waitUntilRequested()

        await resolver.evictSource(sourceID: source.id)
        gate.open()
        _ = try? await inFlight.value

        // Der veraltete Refetch darf nicht committet haben → nächster Resolve lädt FRISCH.
        _ = try await resolver.resolvePlayURL(channel: channel, source: source)
        #expect(gate.requestCount == 2)
    }

    @Test func m3uSourceWithoutCredentialThrowsMissingCredential() async throws {
        let source = makeM3USource(credentialRef: nil)
        let store = InMemoryCredentialStore()
        let channel = makeChannel(streamID: "irrelevant", sourceID: source.id)
        let resolver = StreamURLResolver(transport: failingTransport(), store: store)

        await #expect(throws: ResolveError.missingCredential) {
            _ = try await resolver.resolvePlayURL(channel: channel, source: source)
        }
    }
}
