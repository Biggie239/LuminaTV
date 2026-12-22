import Foundation
import IPTVModels
import IPTVProviders
import Testing
@testable import IPTVSync

@Suite struct StreamURLResolverNetworkPolicyTests {
    private actor Recorder {
        private(set) var values: [Bool] = []

        func record(_ allowsCellular: Bool) { values.append(allowsCellular) }
    }

    private actor PolicyGate {
        let firstStarted = TestSignal()
        let release = TestSignal()
        private(set) var values: [Bool] = []

        func data(for allowsCellular: Bool, playlist: Data) async -> Data {
            values.append(allowsCellular)
            if values.count == 1 {
                await firstStarted.open()
                await release.wait()
            }
            return playlist
        }
    }

    @Test func downloadResolutionPassesItsWiFiPolicyToThePlaylistRefetch() async throws {
        let credentialRef = UUID()
        let source = SourceSnapshot(
            id: UUID(), kind: .m3uURL, displayName: "M3U-Quelle", credentialRef: credentialRef,
            createdAt: .now
        )
        let store = InMemoryCredentialStore()
        try store.save(credentialRef: credentialRef, secret: Data("http://provider.example/playlist.m3u".utf8))
        let targetURL = "http://provider.example/live/user/pass/101.ts"
        let item = PlayableItem(
            streamID: ImportMapping.stableDigest(targetURL), title: "Channel One", kind: .live,
            sourceID: source.id
        )
        let recorder = Recorder()
        let transport = HTTPTransport(
            data: { _ in throw URLError(.unsupportedURL) },
            dataWithNetworkPolicy: { _, allowsCellular in
                await recorder.record(allowsCellular)
                return Data("#EXTM3U\n#EXTINF:-1,Channel One\n\(targetURL)\n".utf8)
            }
        )
        let resolver = StreamURLResolver(transport: transport, store: store)

        let url = try await resolver.resolvePlayURL(
            item: item, source: source, allowsCellular: false
        )

        #expect(url.absoluteString == targetURL)
        #expect(await recorder.values == [false])
    }

    @Test func refetchesWithDifferentPoliciesDoNotShareAnInFlightRequest() async throws {
        let credentialRef = UUID()
        let source = SourceSnapshot(
            id: UUID(), kind: .m3uURL, displayName: "M3U-Quelle", credentialRef: credentialRef,
            createdAt: .now
        )
        let store = InMemoryCredentialStore()
        try store.save(credentialRef: credentialRef, secret: Data("http://provider.example/playlist.m3u".utf8))
        let targetURL = "http://provider.example/live/user/pass/101.ts"
        let item = PlayableItem(
            streamID: ImportMapping.stableDigest(targetURL), title: "Channel One", kind: .live,
            sourceID: source.id
        )
        let playlist = Data("#EXTM3U\n#EXTINF:-1,Channel One\n\(targetURL)\n".utf8)
        let gate = PolicyGate()
        let transport = HTTPTransport(
            data: { _ in throw URLError(.unsupportedURL) },
            dataWithNetworkPolicy: { _, allowsCellular in await gate.data(for: allowsCellular, playlist: playlist) }
        )
        let resolver = StreamURLResolver(transport: transport, store: store)

        async let playback = resolver.resolvePlayURL(item: item, source: source, allowsCellular: true)
        await gate.firstStarted.wait()
        async let download = resolver.resolvePlayURL(item: item, source: source, allowsCellular: false)
        await waitUntil("Beide Netzregeln starten einen eigenen Refetch") { await gate.values.count == 2 }
        await gate.release.open()

        #expect(try await playback == URL(string: targetURL))
        #expect(try await download == URL(string: targetURL))
        #expect(await gate.values == [true, false])
    }
}
