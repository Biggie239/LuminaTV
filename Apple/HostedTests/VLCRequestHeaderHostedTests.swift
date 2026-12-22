import Foundation
import Network
import os
import Testing
import UIKit
import IPTVModels
import IPTVPlayback
import VLCKit
@testable import IPTVPlayer_iOS

/// B-893: Beleg mit dem ECHTEN `VLCPlaybackEngine`, dass VLC User-Agent und
/// Referer auf Master-Playlist, Medien-Playlist UND Segment sendet — und dass der folgende
/// Senderwechsel in derselben Engine (so zappt die App: `beginInPlaceZap` → `load`) keine alten
/// Header weiterreicht.
@Suite(.serialized) struct VLCRequestHeaderHostedTests {
    private static let agent = "LuminaTV-B893-Test/1.0"
    private static let referer = "https://referer.example/b893"

    /// Wartet deterministisch (Frist 20 s, Takt 100 ms), bis unter `prefix` ein Segment angefragt ist.
    @MainActor
    private func waitForSegment(under prefix: String, on server: HeaderRecordingServer) async -> Bool {
        let deadline = ContinuousClock.now + .seconds(20)
        while ContinuousClock.now < deadline {
            if server.requests.contains(where: { $0.path.hasPrefix(prefix) && $0.path.hasSuffix(".ts") }) {
                return true
            }
            try? await Task.sleep(for: .milliseconds(100))
        }
        return false
    }

    @MainActor
    @Test func headerKommenAufAllenEbenenAnUndGehenBeimZappenNichtMit() async throws {
        let server = try await HeaderRecordingServer.start()
        defer { server.stop() }
        let engine = VLCPlaybackEngine()
        defer { engine.teardown() }
        let hints = try #require(StreamRequestHints(userAgent: Self.agent, referer: Self.referer))
        func item(_ prefix: String, hints: StreamRequestHints?) throws -> MediaItem {
            MediaItem(
                id: "b893-\(prefix)", title: prefix,
                url: try #require(URL(string: "http://127.0.0.1:\(server.port)/\(prefix)/master.m3u8")),
                streamType: .hls, kind: .live, requestHints: hints
            )
        }

        engine.load(try item("a", hints: hints))
        engine.play()
        #expect(await waitForSegment(under: "/a/", on: server), "VLC hat kein /a/-Segment angefragt: \(server.requests)")
        let mit = server.requests.filter { $0.path.hasPrefix("/a/") }
        for ebene in ["/a/master.m3u8", "/a/media.m3u8", ".ts"] {
            let treffer = mit.filter { $0.path.hasSuffix(ebene) }
            #expect(!treffer.isEmpty, "keine Anfrage für \(ebene): \(mit)")
            #expect(treffer.allSatisfy { $0.userAgent == Self.agent && $0.referer == Self.referer },
                    "Header fehlen auf \(ebene): \(treffer)")
        }

        // Senderwechsel in derselben Engine, ohne Header.
        engine.load(try item("b", hints: nil))
        engine.play()
        #expect(await waitForSegment(under: "/b/", on: server), "VLC hat kein /b/-Segment angefragt: \(server.requests)")
        let ohne = server.requests.filter { $0.path.hasPrefix("/b/") }
        #expect(ohne.contains { $0.path.hasSuffix("/master.m3u8") })
        #expect(ohne.allSatisfy { $0.userAgent != Self.agent && $0.referer != Self.referer },
                "alte Header gingen mit: \(ohne)")
    }
    @MainActor
    @Test func headerBeiWeiterleitungUndHLSZuEinemZweitenHost() async throws {
        let origin = try await HeaderRecordingServer.start()
        defer { origin.stop() }
        let target = try await HeaderRecordingServer.start()
        defer { target.stop() }

        try configureCrossHostRoutes(origin: origin, target: target)

        let hints = try #require(StreamRequestHints(userAgent: Self.agent, referer: Self.referer))
        let engine = VLCPlaybackEngine()
        defer { engine.teardown() }

        let routes = [
            CrossHostRoute(prefix: "redirect", expectedPaths: ["master.m3u8", "media.m3u8", "seg0.ts"]),
            CrossHostRoute(prefix: "hls", expectedPaths: ["media.m3u8", "seg0.ts"]),
            CrossHostRoute(prefix: "segment", expectedPaths: ["seg0.ts"]),
            CrossHostRoute(prefix: "without-hints", expectedPaths: ["master.m3u8", "media.m3u8", "seg0.ts"], sendsHints: false)
        ]
        for route in routes {
            let prefix = route.prefix
            let url = try #require(URL(string: "http://127.0.0.1:\(origin.port)/\(prefix)/master.m3u8"))
            engine.load(MediaItem(id: prefix, title: prefix, url: url, streamType: .hls, kind: .live,
                                  requestHints: route.sendsHints ? hints : nil))
            engine.play()
            let pathPrefix = "/\(prefix)/"
            try #require(await waitForSegment(under: pathPrefix, on: target),
                         "Kein Segment am zweiten Host: \(target.requests)")
            let requests = target.requests.filter { $0.path.hasPrefix(pathPrefix) }
            for path in route.expectedPaths {
                #expect(requests.contains { $0.path == pathPrefix + path }, "Keine Anfrage für \(pathPrefix)\(path)")
            }
            for request in requests {
                #expect((request.userAgent == Self.agent) == route.sendsHints, "User-Agent bei \(request)")
                #expect((request.referer == Self.referer) == route.sendsHints, "Referer bei \(request)")
            }
        }
    }

    private struct CrossHostRoute {
        let prefix: String
        let expectedPaths: [String]
        var sendsHints = true
    }

    private func configureCrossHostRoutes(origin: HeaderRecordingServer, target: HeaderRecordingServer) throws {
        let alternate = "http://localhost:\(target.port)"
        let redirectedPlaylist = try #require(URL(string: "\(alternate)/redirect/master.m3u8"))
        origin.redirect(at: "/redirect/master.m3u8", to: redirectedPlaylist)
        let nextPlaylist = try #require(URL(string: "\(alternate)/without-hints/master.m3u8"))
        origin.redirect(at: "/without-hints/master.m3u8", to: nextPlaylist)
        origin.serve(playlist: """
        #EXTM3U
        #EXT-X-STREAM-INF:BANDWIDTH=800000
        \(alternate)/hls/media.m3u8

        """, at: "/hls/master.m3u8")
        origin.serve(playlist: """
        #EXTM3U
        #EXT-X-STREAM-INF:BANDWIDTH=800000
        /segment/media.m3u8

        """, at: "/segment/master.m3u8")
        origin.serve(playlist: """
        #EXTM3U
        #EXT-X-TARGETDURATION:2
        #EXTINF:1.0,
        \(alternate)/segment/seg0.ts
        #EXT-X-ENDLIST

        """, at: "/segment/media.m3u8")
    }

    /// Gegenprobe zur Fixture: Eine angenommene Verbindung mit
    /// unvollständigem HTTP-Kopf bleibt offen, bis `stop()` sie abbricht — danach ist keine übrig.
    @Test func stopBrichtAuchUnvollstaendigeVerbindungenAb() async throws {
        let server = try await HeaderRecordingServer.start()
        let port = try #require(NWEndpoint.Port(rawValue: server.port))
        let client = NWConnection(host: "127.0.0.1", port: port, using: .tcp)
        defer { client.cancel() }
        client.start(queue: DispatchQueue(label: "de.lokalwerk.iptv.b893-header-client"))
        client.send(content: Data("GET /a/master.m3u8 HTTP/1.1\r\nHost: x\r\n".utf8), completion: .idempotent)

        #expect(await waitUntil { server.activeConnectionCount == 1 }, "Verbindung wurde nicht angenommen")
        server.stop()
        #expect(await waitUntil { server.activeConnectionCount == 0 }, "Verbindung überlebt stop()")
        #expect(server.requests.isEmpty)
    }

    /// Wartet höchstens 5 s im 50-ms-Takt auf `condition`.
    private func waitUntil(_ condition: @Sendable () -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + .seconds(5)
        while ContinuousClock.now < deadline {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(50))
        }
        return condition()
    }
}
