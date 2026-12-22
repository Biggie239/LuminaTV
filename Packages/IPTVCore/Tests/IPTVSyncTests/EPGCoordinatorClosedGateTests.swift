import Foundation
import SwiftData
import Testing
import IPTVModels
import IPTVProviders
@testable import IPTVSync

/// B-905 PR 5b, Plan §22 „Rückweg Freigabeschalter“ und K-02: Bei geschlossenem Schalter läuft die stille
/// Erneuerung (M3U, Xtream, Stalker) den Weg von `release/2.0`, auch wenn B-905-Zeilen vorliegen.
///
/// **Diese Suite nutzt nur API, die es auch auf `fe21ba7a6` gibt.** Ihre Erwartungen wurden einmal in einem
/// eigenen Arbeitsbaum auf dieser Basis gemessen (identische Eingaben, identische beobachtbare Ausgaben) und gelten
/// unverändert auf dem Zweig. Sie berührt weder `.nothingToWrite` noch `.superseded` noch den Koordinator.
@Suite struct EPGCoordinatorClosedGateTests {
    private static let xmltv = """
    <tv><programme start="20990701120000 +0200" stop="20990701130000 +0200" channel="das.de"><title>Neue Sendung</title></programme></tv>
    """

    private final class Requests: @unchecked Sendable {
        private let lock = NSLock()
        private var stored: [String] = []
        var paths: [String] { lock.withLock { stored } }
        func add(_ path: String) { lock.withLock { stored.append(path) } }
    }

    /// Welche B-905-Zeilen im Container liegen — bei geschlossenem Schalter ohne jede Wirkung.
    enum Rows: String, Sendable, CaseIterable {
        case none, providerOff, providerOn
    }

    struct Case: Sendable, CustomTestStringConvertible {
        let name: String
        let kind: SourceKind
        let secret: String?
        let epgOverride: String?
        let origin: String?
        let download: Bool
        let expectedOutcome: ProgrammeRefreshOutcome
        let expectedPaths: [String]
        let expectsAttempt: Bool
        var testDescription: String { name }
    }

    static let derivable = "https://provider.example/get.php?username=u&password=p&type=m3u"

    static let matrix: [Case] = [
        Case(name: "M3U abgeleitet", kind: .m3uURL, secret: derivable, epgOverride: nil, origin: nil, download: true,
             expectedOutcome: .refreshed(programmeCount: 1), expectedPaths: ["/xmltv.php"], expectsAttempt: true),
        Case(name: "M3U eigene Adresse", kind: .m3uURL, secret: "https://provider.example/playlist.m3u",
             epgOverride: "https://epg.example.test/own.xml", origin: nil, download: true,
             expectedOutcome: .refreshed(programmeCount: 1), expectedPaths: ["/own.xml"], expectsAttempt: true),
        Case(name: "M3U Herkunft Kopf", kind: .m3uURL, secret: derivable, epgOverride: nil,
             origin: M3UEPGAddressResolution.Origin.playlistHeader.storageRaw, download: true,
             expectedOutcome: .unavailable, expectedPaths: [], expectsAttempt: false),
        Case(name: "M3U ohne Adresse", kind: .m3uURL, secret: "https://provider.example/playlist.m3u", epgOverride: nil,
             origin: nil, download: true, expectedOutcome: .unavailable, expectedPaths: [], expectsAttempt: false),
        Case(name: "M3U Abruf scheitert", kind: .m3uURL, secret: derivable, epgOverride: nil, origin: nil, download: false,
             expectedOutcome: .failed, expectedPaths: ["/xmltv.php"], expectsAttempt: true),
        Case(name: "Xtream", kind: .xtream, secret: nil, epgOverride: nil, origin: nil, download: true,
             expectedOutcome: .refreshed(programmeCount: 1), expectedPaths: ["/xmltv.php"], expectsAttempt: true),
        Case(name: "Xtream Abruf scheitert", kind: .xtream, secret: nil, epgOverride: nil, origin: nil, download: false,
             expectedOutcome: .failed, expectedPaths: ["/xmltv.php"], expectsAttempt: true),
        Case(name: "Stalker", kind: .stalker, secret: nil, epgOverride: nil, origin: nil, download: true,
             expectedOutcome: .unavailable, expectedPaths: [], expectsAttempt: false)
    ]

    private struct Rig {
        let container: ModelContainer
        let cache: ChannelCacheRepository
        let credentials = InMemoryCredentialStore()
        let source: SourceSnapshot
        let requests = Requests()

        init(_ item: Case, rows: Rows) async throws {
            let device = try EPGDevice()
            container = device.container
            cache = ChannelCacheRepository.make(modelContainer: container)
            cache.setSourcesGateForTesting(false)
            cache.setEPGAddressStoreForTesting(device.store)
            let reference = UUID()
            source = SourceSnapshot(
                id: UUID(), kind: item.kind, displayName: "Quelle", credentialRef: reference, createdAt: Date(),
                epgOverrideSetAt: item.epgOverride == nil ? nil : Date()
            )
            try seedSource(source, in: container)
            switch item.kind {
            case .m3uURL:
                let playlistURL = try #require(item.secret)
                let secret = try #require(M3UCredentialPayload.secretData(
                    playlistURL: playlistURL, epgOverrideURL: item.epgOverride
                ))
                try credentials.save(credentialRef: reference, secret: secret)
            case .xtream:
                try credentials.save(credentialRef: reference, secret: try XtreamCredentialPayload(
                    host: "provider.example", port: 8080, username: "demo_user", password: "secret", https: false
                ).encoded())
            case .stalker:
                break
            }
            try await cache.replaceProgrammes(
                sourceID: source.id,
                [CachedProgrammeDTO(
                    channelTvgID: "das.de", title: "Alt",
                    start: Date(timeIntervalSince1970: 1_000), stop: Date(timeIntervalSince1970: 2_000)
                )],
                epgOrigin: item.origin.map { .set($0) } ?? .unchanged
            )
            switch rows {
            case .none: break
            case .providerOff: try await device.repository.setProviderEnabled(playlist: source.id, enabled: false)
            case .providerOn: try await device.repository.setProviderEnabled(playlist: source.id, enabled: true)
            }
        }

        func importer(download: Bool) -> SourceImporter {
            let requests = requests
            let transport = HTTPTransport { url in
                requests.add(url.path)
                if !download { throw URLError(.notConnectedToInternet) }
                return Data(EPGCoordinatorClosedGateTests.xmltv.utf8)
            }
            return SourceImporter(transport: transport, store: credentials, cache: cache)
        }

        func attemptID() throws -> UUID? {
            try SourceMetaSelection.selectMetaRow(for: .programme, sourceID: source.id, in: ModelContext(container))?
                .lastProgrammeAttemptID
        }
    }

    // MARK: - K-02

    @Test(arguments: matrix, Rows.allCases)
    func closedGateSilentRefreshMatrixMatchesTheBaseline(_ item: Case, _ rows: Rows) async throws {
        let rig = try await Rig(item, rows: rows)
        #expect(!rig.cache.sourcesGateIsOpen, "der Schalter ist zu")

        let outcome = try await rig.importer(download: item.download).refreshProgrammes(rig.source)

        #expect(outcome == item.expectedOutcome, "\(item.name) / \(rows)")
        #expect(rig.requests.paths == item.expectedPaths, "\(item.name) / \(rows)")
        let hasAttempt = try rig.attemptID() != nil
        #expect(hasAttempt == item.expectsAttempt, "\(item.name) / \(rows)")
        let titles = try await rig.cache.programmes(sourceID: rig.source.id).map(\.title)
        #expect(titles == (outcome == .refreshed(programmeCount: 1) ? ["Neue Sendung"] : ["Alt"]), "\(item.name) / \(rows)")
    }

    @Test func closedGateSilentRefreshOfADeletedPlaylistEndsLikeBefore() async throws {
        let rig = try await Rig(Self.matrix[0], rows: .providerOff)
        let context = ModelContext(rig.container)
        let id = rig.source.id
        try context.delete(model: Source.self, where: #Predicate { $0.id == id })
        try context.save()

        var thrown: (any Error)?
        do { _ = try await rig.importer(download: true).refreshProgrammes(rig.source) } catch { thrown = error }

        guard case ImportError.sourceRemoved? = thrown else {
            Issue.record("erwartet sourceRemoved, war \(String(describing: thrown))")
            return
        }
        #expect(rig.requests.paths.isEmpty)
    }
}
