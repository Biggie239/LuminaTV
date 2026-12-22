import Foundation
import SwiftData
import Testing
import IPTVModels
import IPTVProviders
@testable import IPTVSync

/// B-905 PR 5a, Plan §22 „Rückweg Freigabeschalter“: Bei geschlossenem Schalter gehen Vollimport und stille
/// Erneuerung den Weg von `release/2.0`. **Diese Suite nutzt nur API, die es auch auf der Basis gibt**; ihre
/// Erwartungen wurden einmal auf `origin/release/2.0` gemessen und gelten unverändert auf dem Zweig. Der
/// Schlüsselbund-Zähler (`ClosedGateProbe`) ist auf der Basis ein Platzhalter mit 0.
@Suite struct EPGHeaderClosedGateTests {
    private static let xmltv = """
    <tv>
      <programme start="20990701120000 +0200" stop="20990701130000 +0200" channel="das.de">
        <title>Neue Sendung</title>
      </programme>
    </tv>
    """

    private static func playlist(header: String?) -> String {
        let head = header.map { "#EXTM3U url-tvg=\"\($0)\"" } ?? "#EXTM3U"
        return "\(head)\n#EXTINF:-1 tvg-id=\"das.de\",Das Erste\nhttp://host/stream/1.ts\n"
    }

    private final class Requests: @unchecked Sendable {
        private let lock = NSLock()
        private var stored: [String] = []
        var paths: [String] { lock.withLock { stored } }
        func add(_ path: String) { lock.withLock { stored.append(path) } }
    }

    private struct Fixture {
        let container: ModelContainer
        let cache: ChannelCacheRepository
        let credentials = InMemoryCredentialStore()
        let probe: ClosedGateProbe
        let source: SourceSnapshot

        init(secret: String = "https://provider.example/playlist.m3u", epgOverride: String? = nil, markerSet: Bool? = nil) throws {
            container = try ModelContainerFactory.makeInMemoryContainer()
            cache = ChannelCacheRepository.make(modelContainer: container)
            cache.setSourcesGateForTesting(false)
            probe = ClosedGateProbe.attach(to: cache)
            let reference = UUID()
            let marker = markerSet ?? (epgOverride != nil)
            source = SourceSnapshot(
                id: UUID(), kind: .m3uURL, displayName: "M3U", credentialRef: reference, createdAt: Date(),
                epgOverrideSetAt: marker ? Date() : nil
            )
            try seedSource(source, in: container)
            let data = try #require(M3UCredentialPayload.secretData(playlistURL: secret, epgOverrideURL: epgOverride))
            try credentials.save(credentialRef: reference, secret: data)
        }

        func importer(
            header: String?, requests: Requests, duringPlaylistFetch: (@Sendable () throws -> Void)? = nil
        ) -> SourceImporter {
            let list = EPGHeaderClosedGateTests.playlist(header: header)
            let transport = HTTPTransport { url in
                requests.add(url.path)
                if url.path.hasSuffix(".xml") || url.path.hasSuffix("/xmltv.php") || url.path.hasSuffix("/own.xml") {
                    return Data(EPGHeaderClosedGateTests.xmltv.utf8)
                }
                try duringPlaylistFetch?()
                return Data(list.utf8)
            }
            return SourceImporter(transport: transport, store: credentials, cache: cache)
        }

        func metaRows() throws -> [CachedSourceMeta] { try ModelContext(container).fetch(FetchDescriptor<CachedSourceMeta>()) }
        func attemptID() throws -> UUID? { try metaRows().compactMap(\.lastProgrammeAttemptID).first }
        func attemptAt() throws -> Date? { try metaRows().compactMap(\.lastProgrammeAttemptAt).first }
    }

    // MARK: - Vollimport

    @Test(arguments: ["unreadable", "otherAddress"])
    func closedGateRunsTheEPGStageEvenWhenAccessChangesDuringTheFetch(change: String) async throws {
        let fx = try Fixture()
        let credentials = fx.credentials
        let reference = try #require(fx.source.credentialRef)
        let replacement = change == "unreadable"
            ? Data("kein-url".utf8)
            : try #require(M3UCredentialPayload.secretData(playlistURL: "https://other.example/playlist.m3u", epgOverrideURL: nil))
        let requests = Requests()
        let importer = fx.importer(header: "https://epg.example.test/guide.xml", requests: requests) {
            try credentials.save(credentialRef: reference, secret: replacement)
        }
        let summary = try await importer.import(fx.source)

        #expect(requests.paths == ["/playlist.m3u", "/guide.xml"])
        #expect(summary.partialFailures.isEmpty)
        #expect(!summary.epgSkipped)
        #expect(summary.programmeCount == 1)
        #expect(try fx.attemptID() != nil, "die Kennung wurde erneuert")
        #expect(fx.probe.accessCount == 0)
    }

    @Test func closedGateWritesNoOrderWhenTheCustomAddressIsMissing() async throws {
        // Marker gesetzt, aber die Nutzlast dieses Geräts kennt keine eigene Adresse.
        let fx = try Fixture(markerSet: true)
        let requests = Requests()
        let summary = try await fx.importer(header: "https://epg.example.test/guide.xml", requests: requests).import(fx.source)

        #expect(summary.epgSkipReason == .customAddressMissingOnDevice)
        #expect(summary.epgSkipped)
        #expect(summary.partialFailures.isEmpty)
        #expect(requests.paths == ["/playlist.m3u"], "nur der Playlist-Abruf")
        #expect(try fx.attemptID() == nil)
        #expect(try fx.attemptAt() == nil)
        #expect(try fx.metaRows().count == 1, "nur die Zeile der Kanalstufe, keine Statuszeile")
        #expect(fx.probe.accessCount == 0)
    }

    // MARK: - Stille Erneuerung

    @Test func closedGateSkipsAHeaderOriginEvenWithACustomAddress() async throws {
        let fx = try Fixture(epgOverride: "https://epg.example.test/own.xml")
        try await fx.cache.replaceProgrammes(sourceID: fx.source.id, [
            CachedProgrammeDTO(
                channelTvgID: "das.de", title: "Alt",
                start: Date(timeIntervalSince1970: 1_000), stop: Date(timeIntervalSince1970: 2_000)
            )
        ], epgOrigin: .set("header"))
        let requests = Requests()
        let outcome = try await fx.importer(header: nil, requests: requests).refreshProgrammes(fx.source)

        #expect(outcome == .unavailable)
        #expect(requests.paths.isEmpty)
        #expect(try await fx.cache.programmes(sourceID: fx.source.id).map(\.title) == ["Alt"])
        #expect(fx.probe.accessCount == 0)
    }

    @Test func closedGateSilentRefreshOfADeletedPlaylistEndsLikeBefore() async throws {
        let fx = try Fixture()
        let context = ModelContext(fx.container)
        let id = fx.source.id
        try context.delete(model: Source.self, where: #Predicate { $0.id == id })
        try context.save()
        let requests = Requests()
        let importer = fx.importer(header: nil, requests: requests)
        var thrown: (any Error)?
        do { _ = try await importer.refreshProgrammes(fx.source) } catch { thrown = error }
        guard case ImportError.sourceRemoved? = thrown else {
            Issue.record("erwartet sourceRemoved, war \(String(describing: thrown))")
            return
        }
        #expect(requests.paths.isEmpty)
        #expect(fx.probe.accessCount == 0)
    }

    // MARK: - Matrix

    struct MatrixCase: Sendable, CustomTestStringConvertible {
        let name: String
        let secret: String
        let epgOverride: String?
        let header: String?
        let expectedPaths: [String]
        let expectedSkipped: Bool
        let expectedReason: ImportSummary.EPGSkipReason?
        let expectedPartial: Int
        var testDescription: String { name }
    }

    static let matrix: [MatrixCase] = [
        MatrixCase(
            name: "eigene Adresse", secret: "https://provider.example/playlist.m3u",
            epgOverride: "https://epg.example.test/own.xml", header: "https://epg.example.test/guide.xml",
            expectedPaths: ["/playlist.m3u", "/own.xml"], expectedSkipped: false, expectedReason: nil, expectedPartial: 0
        ),
        MatrixCase(
            name: "Kopf", secret: "https://provider.example/playlist.m3u", epgOverride: nil,
            header: "https://epg.example.test/guide.xml",
            expectedPaths: ["/playlist.m3u", "/guide.xml"], expectedSkipped: false, expectedReason: nil, expectedPartial: 0
        ),
        MatrixCase(
            name: "Ableitung", secret: "https://provider.example/get.php?username=a&password=b", epgOverride: nil,
            header: nil,
            expectedPaths: ["/get.php", "/xmltv.php"], expectedSkipped: false, expectedReason: nil, expectedPartial: 0
        ),
        MatrixCase(
            name: "keine", secret: "https://provider.example/playlist.m3u", epgOverride: nil, header: nil,
            expectedPaths: ["/playlist.m3u"], expectedSkipped: true, expectedReason: .noAddressInPlaylist, expectedPartial: 0
        ),
        MatrixCase(
            name: "unbrauchbar", secret: "https://provider.example/playlist.m3u", epgOverride: nil, header: "guide.xml",
            expectedPaths: ["/playlist.m3u"], expectedSkipped: true, expectedReason: .unusableAddress, expectedPartial: 0
        )
    ]

    @Test(arguments: matrix)
    func closedGateMatrixMatchesTheBaseline(_ item: MatrixCase) async throws {
        let fx = try Fixture(secret: item.secret, epgOverride: item.epgOverride)
        let requests = Requests()
        let summary = try await fx.importer(header: item.header, requests: requests).import(fx.source)

        #expect(requests.paths == item.expectedPaths)
        #expect(summary.epgSkipped == item.expectedSkipped)
        #expect(summary.epgSkipReason == item.expectedReason)
        #expect(summary.partialFailures.count == item.expectedPartial)
        #expect(try fx.attemptID() != nil, "Kennung wird in jedem Zweig erneuert")
        #expect(fx.probe.accessCount == 0)
    }
}
