import Foundation
import SwiftData
import Testing
import IPTVModels
import IPTVProviders
@testable import IPTVSync

enum CoordinatorSelectionFixtures {
    static let providerFeed = """
    <tv><programme start="20990701120000 +0200" stop="20990701130000 +0200" channel="das.de"><title>Anbieter</title></programme></tv>
    """
}

/// B-905 PR 5b, Plan §23.4 (K-12, K-28): Reihenfolge „Ersatz vor Anbieter“, „Alle jetzt“ und das Protokoll.
@Suite(.timeLimit(.minutes(3))) struct EPGRefreshCoordinatorSelectionTests {
    private let now = CoordinatorWorld.now

    private func external(_ id: UUID, _ result: EPGRunResult?) -> EPGRunReport {
        EPGRunReport(target: .external(entryID: id), result: result)
    }

    // MARK: - K-12, C11

    private func proxySetup() async throws -> (fx: AdoptionFixture, world: CoordinatorWorld) {
        let derivable = "https://provider.example/get.php?username=u&password=p&type=m3u"
        let fx = try AdoptionFixture(address: "https://epg.example.test/guide.xml", playlistURL: derivable)
        try await fx.seedOwnStore([("das.de", "Alt")], origin: .custom)
        try await fx.adoption.adopt(playlist: fx.playlist, action: .setProviderEnabled(true))
        let facts = try fx.facts()
        #expect(EPGStorePolicy.servesAsProxy(facts), "Ausgangslage: P ist Stellvertreter von E")
        return (fx, try CoordinatorWorld(device: fx.device))
    }

    private func importerProvider(
        _ fx: AdoptionFixture, _ world: CoordinatorWorld, requests: CoordinatorRecorder
    ) -> @Sendable (UUID, Bool) async throws -> ProgrammeRefreshOutcome {
        let cache = world.cache
        let credentials = fx.credentials
        let playlist = fx.playlist
        return { _, _ in
            let transport = HTTPTransport { url in
                requests.noteDownload(url, allowsExpensive: false)
                return Data(CoordinatorSelectionFixtures.providerFeed.utf8)
            }
            return try await SourceImporter(transport: transport, store: credentials, cache: cache).refreshProgrammes(playlist)
        }
    }

    @Test func c11TheReplacementLoadsBeforeTheProvider() async throws {
        let (fx, world) = try await proxySetup()
        let providerRequests = CoordinatorRecorder()
        let coordinator = world.coordinator(provider: importerProvider(fx, world, requests: providerRequests))

        let reports = await coordinator.runAutomaticPass(activePlaylist: fx.playlist.id, network: .unmetered, now: now)

        #expect(reports.map(\.target) == [.external(entryID: fx.entryID), .provider(playlist: fx.playlist.id)])
        #expect(reports.first?.result == .updated(count: 2, truncated: false))
        #expect(reports.last?.result == .updated(count: 1, truncated: false))
        #expect(world.recorder.downloadCount == 1)
        #expect(providerRequests.downloadCount == 1, "der Anbieter lädt erst, nachdem E einen eigenen Marker hat")
    }

    /// B-985: Ein überholter Auslöser nimmt kein Ziel mehr an. Gilt er schon vor dem ersten Ziel nicht mehr, läuft nichts; wird er nach
    /// dem ersten Ziel überholt, folgt kein zweites. Rot: die Frage `isTriggerCurrent` in `runPass` weglassen.
    @Test func anOvertakenTriggerAdmitsNoFurtherTarget() async throws {
        let (fx, world) = try await proxySetup()
        let providerRequests = CoordinatorRecorder()
        let coordinator = world.coordinator(provider: importerProvider(fx, world, requests: providerRequests))
        let none = await coordinator.runAutomaticPass(
            activePlaylist: fx.playlist.id, network: .unmetered, now: now, isTriggerCurrent: { false }
        )
        #expect(none.isEmpty && world.recorder.downloadCount == 0 && providerRequests.downloadCount == 0)

        let asked = CoordinatorTriggerCounter()
        let reports = await coordinator.runAutomaticPass(
            activePlaylist: fx.playlist.id, network: .unmetered, now: now, isTriggerCurrent: { asked.next() == 0 }
        )
        #expect(reports.map(\.target) == [.external(entryID: fx.entryID)], "nach dem Überholen kein zweites Ziel")
        #expect(providerRequests.downloadCount == 0)
    }

    @Test func c11AFailedReplacementLeavesTheProxyStoreUntouched() async throws {
        let (fx, world) = try await proxySetup()
        let providerRequests = CoordinatorRecorder()
        let before = try fx.meta(fx.playlist.id)?.activeProgrammeGeneration
        let coordinator = world.coordinator(
            provider: importerProvider(fx, world, requests: providerRequests), download: world.download(fail: true)
        )

        let reports = await coordinator.runAutomaticPass(activePlaylist: fx.playlist.id, network: .unmetered, now: now)

        #expect(reports == [external(fx.entryID, .failed(.download))])
        #expect(providerRequests.downloadCount == 0, "der Anbieter wartet weiter auf E")
        #expect(try fx.meta(fx.playlist.id)?.activeProgrammeGeneration == before)
        #expect(try await world.titles(fx.playlist.id) == ["Alt"], "der Bestand des Stellvertreters bleibt")
    }

    @Test func syncAllNowRunsEveryTargetOnceEvenWhenUnavailable() async throws {
        let world = try CoordinatorWorld()
        let missing = try await world.addExternal(name: "Ohne", host: "ohne.example.test")
        try world.device.store.deleteAll(entryID: missing)
        let good = try await world.addExternal(name: "Gut", host: "good.example.test")
        let playlist = UUID()
        try world.device.addPlaylist(playlist)
        let coordinator = world.coordinator(provider: world.provider(outcome: .unavailable))

        let reports = try await coordinator.syncAllNow(activePlaylist: playlist)

        #expect(Set(reports.map(\.target)).count == reports.count, "jedes Ziel höchstens einmal")
        #expect(reports.count == 3)
        #expect(reports.first { $0.target == .provider(playlist: playlist) }?.result == .unavailable)
        #expect(reports.first { $0.target == .external(entryID: missing) }?.result == .failed(.addressMissing))
        #expect(reports.first { $0.target == .external(entryID: good) }?.result == .updated(count: 2, truncated: false))
        #expect(world.recorder.providerCalls.count == 1)
    }

    // MARK: - K-28

    @Test func theCoordinatorLogsNoAddress() async throws {
        struct LeakyFailure: Error, CustomStringConvertible {
            var description: String { "https://user:pass@epg.example.test/guide.xml?token=geheim" }
        }
        let world = try CoordinatorWorld()
        let entry = try await world.addExternal()
        let coordinator = world.coordinator(download: { _, _, _ in throw LeakyFailure() })

        _ = await coordinator.runAutomaticPass(activePlaylist: nil, network: .unmetered, now: now)
        _ = await coordinator.syncNow(.external(entryID: entry))

        let secrets = ["geheim", "user:pass", "epg.example.test", "https://", "guide.xml"]
        let lines = world.recorder.logs
        #expect(!lines.isEmpty, "die Probe sieht Zeilen")
        for line in lines { for secret in secrets { #expect(!line.contains(secret), "\(line)") } }
        // Gegenprobe: Der Fehlertext enthielte die Adresse; die Prüfung erkennt eine Zeile, die sie trüge.
        let leaky = "epg-koordinator fehler=\(LeakyFailure())"
        #expect(secrets.contains { leaky.contains($0) })
        for result in [EPGRunResult.updated(count: 3, truncated: true), .failed(.blocked), .failed(nil), .nothingToWrite,
                       .superseded, .unavailable] {
            let line = EPGRefreshCoordinator.logLine(target: .external(entryID: entry), result: result)
            #expect(!line.contains(entry.uuidString), "auch keine Kennung der Quelle")
        }
    }
}

/// Zählt die Fragen nach dem Auslöser (B-985); `next()` gibt die bisherige Zahl zurück.
private final class CoordinatorTriggerCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    func next() -> Int { lock.withLock { defer { count += 1 }; return count } }
}
