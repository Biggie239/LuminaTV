import Foundation
import SwiftData
import Testing
import IPTVModels
import IPTVProviders
@testable import IPTVSync

/// B-905 PR 5b, Plan §23.4: Durchläufe des Koordinators gegen einen echten Container — Fälligkeit, Reihenfolge,
/// Zulassung. Die Läufe selbst (Beitritt, Abbruch, Platz) stehen in `EPGRefreshCoordinatorRunTests`.
@Suite(.timeLimit(.minutes(3))) struct EPGRefreshCoordinatorTests {
    private let now = CoordinatorWorld.now

    private func external(_ id: UUID, _ result: EPGRunResult?) -> EPGRunReport {
        EPGRunReport(target: .external(entryID: id), result: result)
    }

    // MARK: - K-01

    @Test func closedGateCoordinatorDoesNothing() async throws {
        let world = try CoordinatorWorld(gateOpen: false)
        let entry = try await world.addExternal()
        let playlist = UUID()
        try world.device.addPlaylist(playlist)
        let coordinator = world.coordinator()

        #expect(await coordinator.runAutomaticPass(activePlaylist: playlist, network: .unmetered, now: now).isEmpty)
        #expect(await coordinator.syncNow(.external(entryID: entry)) == .unavailable)
        #expect(await coordinator.syncNow(.provider(playlist: playlist)) == .unavailable)
        let all = try await coordinator.syncAllNow(activePlaylist: playlist)
        #expect(all.isEmpty)

        #expect(world.recorder.downloadCount == 0)
        #expect(world.recorder.providerCalls.isEmpty)
        #expect(world.recorder.logs.isEmpty)
        #expect(await coordinator.status().isEmpty)
        #expect(try world.attempt(of: entry).at == nil)
        #expect(try world.attempt(of: playlist).at == nil)
    }

    // MARK: - K-03, K-04, K-05, K-06

    @Test func automaticPassRefreshesTheDueProviderOfTheActivePlaylist() async throws {
        let world = try CoordinatorWorld()
        let playlist = UUID()
        try world.device.addPlaylist(playlist)
        let coordinator = world.coordinator(provider: world.provider(outcome: .refreshed(programmeCount: 7)))

        let reports = await coordinator.runAutomaticPass(activePlaylist: playlist, network: .unmetered, now: now)

        #expect(reports == [EPGRunReport(target: .provider(playlist: playlist), result: .updated(count: 7, truncated: false))])
        #expect(world.recorder.providerCalls.map(\.playlist) == [playlist])
        #expect(world.recorder.providerCalls.first?.allowsExpensive == false, "die Automatik lädt nie über teures Netz")
        let phase = await coordinator.status()[.provider(playlist: playlist)]?.phase
        #expect(phase == .finished(.updated(count: 7, truncated: false)))
    }

    @Test func aStoredAttemptWithinTheHourBlocksAcrossCoordinatorInstances() async throws {
        let world = try CoordinatorWorld()
        let entry = try await world.addExternal()

        let first = await world.coordinator().runAutomaticPass(activePlaylist: nil, network: .unmetered, now: now)
        #expect(first == [external(entry, .updated(count: 2, truncated: false))])
        #expect(try world.attempt(of: entry).at == now, "die Versuchszeit liegt gespeichert vor")

        // Neustart: eine neue Instanz auf demselben Container kennt nur die gespeicherte Versuchszeit.
        let restarted = world.coordinator()
        let blocked = await restarted.runAutomaticPass(
            activePlaylist: nil, network: .unmetered, now: now.addingTimeInterval(30 * 60)
        )
        #expect(blocked.isEmpty)
        #expect(world.recorder.downloadCount == 1)

        let later = await restarted.runAutomaticPass(
            activePlaylist: nil, network: .unmetered, now: now.addingTimeInterval(2 * 3600)
        )
        #expect(later == [external(entry, .updated(count: 2, truncated: false))])
        #expect(world.recorder.downloadCount == 2)
    }

    @Test func aFailedAttemptBlocksForTheHourWithoutTheSystemClock() async throws {
        let world = try CoordinatorWorld()
        let entry = try await world.addExternal()
        let failing = world.coordinator(download: world.download(fail: true))

        #expect(await failing.runAutomaticPass(activePlaylist: nil, network: .unmetered, now: now).count == 1)
        let restarted = world.coordinator(download: world.download(fail: true))
        let blocked = await restarted.runAutomaticPass(
            activePlaylist: nil, network: .unmetered, now: now.addingTimeInterval(30 * 60)
        )

        #expect(blocked.isEmpty, "ein gescheiterter Versuch sperrt eine Stunde, ohne den Erneuerungsstempel")
        #expect(world.recorder.downloadCount == 1)
        #expect(try world.attempt(of: entry).word == .download)
    }

    @Test func manualOnlyIsNeverAutomaticThroughThePass() async throws {
        let world = try CoordinatorWorld()
        let entry = try await world.addExternal()
        try await world.device.repository.setInterval(entryID: entry, hours: 0)
        let coordinator = world.coordinator()

        #expect(await coordinator.runAutomaticPass(activePlaylist: nil, network: .unmetered, now: now).isEmpty)
        #expect(world.recorder.downloadCount == 0)
    }

    @Test func manualOnlyStillSyncsByHand() async throws {
        let world = try CoordinatorWorld()
        let entry = try await world.addExternal()
        try await world.device.repository.setInterval(entryID: entry, hours: 0)

        let result = await world.coordinator().syncNow(.external(entryID: entry))

        #expect(result == .updated(count: 2, truncated: false))
    }

    @Test func syncNowIgnoresTheNetworkClass() async throws {
        let world = try CoordinatorWorld()
        let entry = try await world.addExternal()
        let coordinator = world.coordinator()

        #expect(await coordinator.runAutomaticPass(activePlaylist: nil, network: .metered, now: now).isEmpty)
        #expect(world.recorder.downloadCount == 0)

        #expect(await coordinator.syncNow(.external(entryID: entry)) == .updated(count: 2, truncated: false))
        #expect(world.recorder.downloads.map(\.allowsExpensive) == [true], "der Handstart darf auch über teures Netz laden")
    }

    @Test func theAutomaticPassNeverAllowsExpensiveNetwork() async throws {
        let world = try CoordinatorWorld()
        try await world.addExternal()

        _ = await world.coordinator().runAutomaticPass(activePlaylist: nil, network: .unmetered, now: now)

        #expect(world.recorder.downloads.map(\.allowsExpensive) == [false])
    }

    // MARK: - K-08

    @Test func syncNowOnAnIneffectiveSourceEndsSuperseded() async throws {
        let world = try CoordinatorWorld()
        let disabled = try await world.addExternal(name: "Aus")
        try await world.device.repository.setEnabled(entryID: disabled, enabled: false)
        let deleted = try await world.addExternal(name: "Weg", host: "weg.example.test")
        try await world.device.repository.delete(entryID: deleted)
        let coordinator = world.coordinator()

        #expect(await coordinator.syncNow(.external(entryID: disabled)) == .superseded)
        #expect(await coordinator.syncNow(.external(entryID: deleted)) == .superseded)
        #expect(await coordinator.syncNow(.provider(playlist: UUID())) == .superseded, "eine Playlist, die es nicht gibt")

        #expect(world.recorder.downloadCount == 0)
        #expect(world.recorder.providerCalls.isEmpty)
        #expect(await coordinator.status().isEmpty, "kein Status für ein Ziel, das nie lief")
        #expect(try world.attempt(of: disabled).at == nil)
        #expect(try world.attempt(of: disabled).word == nil)
    }

    // MARK: - K-09, K-10

    @Test func aSourceWithoutLocalAddressIsSkippedAutomatically() async throws {
        let world = try CoordinatorWorld()
        let entry = try await world.addExternal()
        try world.device.store.deleteAll(entryID: entry)

        let reports = await world.coordinator().runAutomaticPass(activePlaylist: nil, network: .unmetered, now: now)

        #expect(reports.isEmpty)
        #expect(world.recorder.downloadCount == 0)
        let stored = try world.attempt(of: entry)
        #expect(stored.at == nil, "bei der Automatik entsteht kein Versuch")
        #expect(stored.word == nil)
    }

    @Test func theAutomaticAdmissionDeniesBeforeTheAttemptIsWritten() async throws {
        // Die Adresse verschwindet zwischen Planung und Anmeldung: Die Zulassung sichert das unter dem Tor.
        let world = try CoordinatorWorld()
        let entry = try await world.addExternal()
        try world.device.store.deleteAll(entryID: entry)
        let denied = EPGAutomaticAdmission.DeniedFlag()
        let refresher = EPGSourceRefresher(
            cache: world.cache, loadAddress: { _ in "https://epg.example.test/guide.xml" },
            download: { _, _ in throw TransportFailure() },
            orderGuard: EPGAutomaticAdmission(
                base: world.cache.orderCheck, entryID: entry, container: world.container,
                addresses: world.device.store, deniedForAddress: denied
            ),
            clock: { CoordinatorWorld.now }
        )

        let outcome = try await refresher.refreshEPGSource(entryID: entry)

        #expect(outcome == .superseded)
        #expect(denied.isSet)
        #expect(try world.attempt(of: entry).at == nil)
        #expect(try world.attempt(of: entry).id == nil)
    }

    @Test func syncNowWithoutAddressRecordsAddressMissing() async throws {
        let world = try CoordinatorWorld()
        let entry = try await world.addExternal()
        try world.device.store.deleteAll(entryID: entry)

        let result = await world.coordinator().syncNow(.external(entryID: entry))

        #expect(result == .failed(.addressMissing))
        let stored = try world.attempt(of: entry)
        #expect(stored.word == .addressMissing, "der Handstart schreibt das Wort über die Prüfung")
        #expect(stored.at != nil)
        #expect(world.recorder.downloadCount == 0)
    }

    @Test func anUnreadableKeychainSkipsTheSourceWithoutAWord() async throws {
        let world = try CoordinatorWorld()
        let entry = try await world.addExternal()
        world.cache.setEPGAddressStoreForTesting(UnreadableVersionsStore(base: world.device.store))

        let reports = await world.coordinator().runAutomaticPass(activePlaylist: nil, network: .unmetered, now: now)

        #expect(reports.isEmpty)
        #expect(world.recorder.downloadCount == 0)
        let stored = try world.attempt(of: entry)
        #expect(stored.word == nil)
        #expect(stored.at == nil)
    }

    // MARK: - K-13, K-25, K-26, C24

    @Test func twoPassesNeverFetchConcurrently() async throws {
        let world = try CoordinatorWorld()
        for index in 0..<3 { try await world.addExternal(name: "Q\(index)", host: "q\(index).example.test") }
        let coordinator = world.coordinator(download: world.download(delay: .milliseconds(30)))
        let nowCopy = now

        async let first = coordinator.runAutomaticPass(activePlaylist: nil, network: .unmetered, now: nowCopy)
        async let second = coordinator.runAutomaticPass(activePlaylist: nil, network: .unmetered, now: nowCopy)
        _ = await (first, second)

        #expect(world.recorder.maxInFlight == 1, "ein Abruf zur Zeit")
        #expect(world.recorder.downloadCount == 3, "jedes Ziel genau einmal, der zweite Durchlauf schließt sich an")
    }

    @Test func aSecondLookupReturnsTheSameCoordinatorPerContainer() throws {
        let world = try CoordinatorWorld()
        let first = EPGRefreshCoordinator.shared(container: world.container, dependencies: world.dependencies())
        var built = false
        let second = EPGRefreshCoordinator.shared(container: world.container, dependencies: {
            built = true
            return world.dependencies()
        }())
        #expect(first === second)
        #expect(!built, "die Abhängigkeiten werden nur beim ersten Zugriff gebaut")
    }

    @Test func aNewContainerGetsItsOwnCoordinator() throws {
        let one = try CoordinatorWorld()
        let other = try CoordinatorWorld()
        let first = EPGRefreshCoordinator.shared(container: one.container, dependencies: one.dependencies())
        let second = EPGRefreshCoordinator.shared(container: other.container, dependencies: other.dependencies())
        #expect(first !== second)
    }

    @Test func oneFailingTargetDoesNotStopThePass() async throws {
        let world = try CoordinatorWorld()
        let bad = try await world.addExternal(name: "Kaputt", host: "bad.example.test")
        let good = try await world.addExternal(name: "Gut", host: "good.example.test")
        let coordinator = world.coordinator(download: world.download(failingHost: "bad.example.test"))

        let reports = await coordinator.runAutomaticPass(activePlaylist: nil, network: .unmetered, now: now)

        #expect(reports == [external(bad, .failed(.download)), external(good, .updated(count: 2, truncated: false))])
        #expect(try world.attempt(of: bad).word == .download)
    }

    @Test func theAutomaticPassWithoutAnActivePlaylistStillLoadsEffectiveExternalSources() async throws {
        let world = try CoordinatorWorld()
        let entry = try await world.addExternal()

        let reports = await world.coordinator().runAutomaticPass(activePlaylist: nil, network: .unmetered, now: now)

        #expect(reports == [external(entry, .updated(count: 2, truncated: false))])
        #expect(world.recorder.providerCalls.isEmpty)
    }
}
