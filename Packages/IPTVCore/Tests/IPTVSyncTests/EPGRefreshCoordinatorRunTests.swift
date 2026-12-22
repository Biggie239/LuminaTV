import Foundation
import SwiftData
import Testing
import IPTVModels
import IPTVProviders
@testable import IPTVSync

/// B-905 PR 5b, Plan §23.4 und §23.11: der Lauf als eigenes Ding — Beitritt, Wartende, Abbruch, Platz,
/// überholte Aufträge, Reset, Status. Die Aufrufer (Fenster, Automatik, Handstart) tragen nur Wünsche ein.
@Suite(.timeLimit(.minutes(3))) struct EPGRefreshCoordinatorRunTests {
    private let now = CoordinatorWorld.now

    // MARK: - K-14: Beitritt in beiden Reihenfolgen

    @Test func syncNowJoinsARunningRunOfTheSameTarget() async throws {
        let pair = try await CoordinatorPair()
        let coordinator = pair.coordinator()
        let target = EPGRefreshTarget.external(entryID: pair.first)
        let nowCopy = now
        let pass = Task { await coordinator.runAutomaticPass(activePlaylist: nil, network: .unmetered, now: nowCopy) }
        #expect(await coordinatorAwaitRunning(coordinator, target))

        let manual = Task { await coordinator.syncNow(target) }
        #expect(await coordinatorAwaitWishes(coordinator, target, 2), "der Handstart schließt sich dem laufenden Lauf an")
        pair.latch.openUp()

        #expect(await manual.value == .updated(count: 2, truncated: false))
        let reports = await pass.value
        #expect(reports.first?.result == .updated(count: 2, truncated: false))
        #expect(pair.world.recorder.downloads.filter { $0.host == CoordinatorPair.firstHost }.count == 1, "ein Abruf für beide")
    }

    @Test func theAutomaticPassJoinsARunningHandstart() async throws {
        let pair = try await CoordinatorPair()
        let coordinator = pair.coordinator()
        let target = EPGRefreshTarget.external(entryID: pair.first)
        // Die Planung der Automatik lag vor der Anmeldung des Handstarts (Uhr 1 s davor), sonst sperrte dessen Versuchszeit.
        let nowCopy = now.addingTimeInterval(-1)
        let manual = Task { await coordinator.syncNow(target) }
        #expect(await coordinatorAwaitRunning(coordinator, target))

        let pass = Task { await coordinator.runAutomaticPass(activePlaylist: nil, network: .unmetered, now: nowCopy) }
        #expect(await coordinatorAwaitWishes(coordinator, target, 2))
        pair.latch.openUp()

        #expect(await manual.value == .updated(count: 2, truncated: false))
        #expect(await pass.value.first?.result == .updated(count: 2, truncated: false))
        #expect(pair.world.recorder.downloads.filter { $0.host == CoordinatorPair.firstHost }.count == 1)
    }

    // MARK: - E-3: Fenster und Handstart

    @Test func aVanishingWindowNeverEndsAHandstart() async throws {
        let pair = try await CoordinatorPair()
        let coordinator = pair.coordinator()
        let target = EPGRefreshTarget.external(entryID: pair.first)
        let nowCopy = now.addingTimeInterval(-1)
        let manual = Task { await coordinator.syncNow(target) }
        #expect(await coordinatorAwaitRunning(coordinator, target))
        let window = Task { await coordinator.runAutomaticPass(activePlaylist: nil, network: .unmetered, now: nowCopy) }
        #expect(await coordinatorAwaitWishes(coordinator, target, 2))

        window.cancel()
        _ = await window.value
        try await Task.sleep(for: .milliseconds(100))
        #expect(await coordinator.status()[target]?.phase == .running(count: 0), "der Handstart läuft weiter")
        pair.latch.openUp()

        #expect(await manual.value == .updated(count: 2, truncated: false))
    }

    @Test func aHandstartSurvivesItsCallerButNotTheBackground() async throws {
        let pair = try await CoordinatorPair()
        let coordinator = pair.coordinator()
        let target = EPGRefreshTarget.external(entryID: pair.first)
        let manual = Task { await coordinator.syncNow(target) }
        #expect(await coordinatorAwaitRunning(coordinator, target))

        manual.cancel()
        #expect(await manual.value == nil, "der Aufrufer zieht nur seinen Wunsch zurück")
        try await Task.sleep(for: .milliseconds(100))
        #expect(await coordinator.queueSnapshot().running == target, "der Lauf steht weiter")

        await coordinator.appDidEnterBackground()

        #expect(await coordinatorWaitUntil { await coordinator.queueSnapshot().running == nil })
        #expect(await coordinator.status()[target] == nil, "der Abbruch entfernt den Eintrag")
        #expect(try pair.world.attempt(of: pair.first).word == nil, "kein Wort nach einem Abbruch")
    }

    @Test func abortingByTheUserEndsAHandstart() async throws {
        let pair = try await CoordinatorPair()
        let coordinator = pair.coordinator()
        let target = EPGRefreshTarget.external(entryID: pair.first)
        let manual = Task { await coordinator.syncNow(target) }
        #expect(await coordinatorAwaitRunning(coordinator, target))

        await coordinator.cancel(target)

        #expect(await manual.value == nil)
        #expect(await coordinatorWaitUntil { await coordinator.queueSnapshot().running == nil })
        #expect(await coordinator.status()[target] == nil)
        #expect(try pair.world.attempt(of: pair.first).word == nil)
    }

    // MARK: - K-15: Wartende

    @Test func aCancelledWaiterNeverRuns() async throws {
        let pair = try await CoordinatorPair()
        let coordinator = pair.coordinator()
        let holding = EPGRefreshTarget.external(entryID: pair.first)
        let waiting = EPGRefreshTarget.external(entryID: pair.second)
        let holder = Task { await coordinator.syncNow(holding) }
        #expect(await coordinatorAwaitRunning(coordinator, holding))
        let waiter = Task { await coordinator.syncNow(waiting) }
        #expect(await coordinatorAwaitWishes(coordinator, waiting, 1))
        #expect(await coordinator.queueSnapshot().queued == [waiting])

        waiter.cancel()
        #expect(await waiter.value == nil)
        #expect(await coordinator.queueSnapshot().queued.isEmpty, "der Wartende ist aus der Schlange")
        pair.latch.openUp()
        _ = await holder.value

        #expect(pair.world.recorder.downloads.map(\.host) == [CoordinatorPair.firstHost], "der Abgebrochene lief nie")
        #expect(await coordinator.status()[waiting] == nil)
        #expect(try pair.world.attempt(of: pair.second).at == nil)
    }

    @Test func oneWaiterWithdrawingLeavesTheRunForTheOthers() async throws {
        let pair = try await CoordinatorPair()
        let coordinator = pair.coordinator()
        let holding = EPGRefreshTarget.external(entryID: pair.first)
        let waiting = EPGRefreshTarget.external(entryID: pair.second)
        let holder = Task { await coordinator.syncNow(holding) }
        #expect(await coordinatorAwaitRunning(coordinator, holding))
        let leaving = Task { await coordinator.syncNow(waiting) }
        let staying = Task { await coordinator.syncNow(waiting) }
        #expect(await coordinatorAwaitWishes(coordinator, waiting, 2))

        leaving.cancel()
        #expect(await leaving.value == nil)
        #expect(await coordinator.wishCount(for: waiting) == 1)
        pair.latch.openUp()
        _ = await holder.value

        #expect(await staying.value == .updated(count: 2, truncated: false))
        #expect(pair.world.recorder.downloads.filter { $0.host == CoordinatorPair.secondHost }.count == 1)
    }

    // MARK: - K-16: Abbruch der Automatik

    @Test func aCancelledPassWritesNoWordAndFreesTheTurn() async throws {
        let pair = try await CoordinatorPair()
        let coordinator = pair.coordinator()
        let holding = EPGRefreshTarget.external(entryID: pair.first)
        let nowCopy = now
        let pass = Task { await coordinator.runAutomaticPass(activePlaylist: nil, network: .unmetered, now: nowCopy) }
        #expect(await coordinatorAwaitRunning(coordinator, holding))

        pass.cancel()
        _ = await pass.value
        #expect(await coordinatorWaitUntil { await coordinator.queueSnapshot().running == nil }, "der Platz ist frei")

        #expect(await coordinator.status()[holding] == nil, "kein Fehlerstatus, der Eintrag entfällt")
        #expect(try pair.world.attempt(of: pair.first).word == nil)
        #expect(try await pair.world.titles(pair.first).isEmpty)
        // Der nächste Lauf bekommt den Platz.
        #expect(await coordinator.syncNow(.external(entryID: pair.second)) == .updated(count: 2, truncated: false))
    }

    // MARK: - K-17 bis K-20: überholte Aufträge

    struct SupersededRun {
        let world: CoordinatorWorld
        let entry: UUID
        let result: EPGRunResult?
        let coordinator: EPGRefreshCoordinator
    }

    /// Eine Quelle, deren Abruf am Riegel hält; `disturb` läuft, während er hält.
    private func supersededRun(
        disturb: @escaping @Sendable (CoordinatorWorld, UUID) async throws -> Void
    ) async throws -> SupersededRun {
        let world = try CoordinatorWorld()
        let entry = try await world.addExternal()
        let latch = CoordinatorLatch()
        let coordinator = world.coordinator(download: world.download(latch: latch))
        let run = Task { await coordinator.syncNow(.external(entryID: entry)) }
        #expect(await coordinatorWaitUntil { world.recorder.downloadCount == 1 })
        try await disturb(world, entry)
        latch.openUp()
        return SupersededRun(world: world, entry: entry, result: await run.value, coordinator: coordinator)
    }

    @Test func aFullImportDuringACoordinatorRunWins() async throws {
        let derivable = "https://provider.example/get.php?username=u&password=p&type=m3u"
        let fx = try AdoptionFixture(marker: false, address: nil, playlistURL: derivable)
        try await fx.seedOwnStore([("das.de", "Alt")], origin: .custom)
        let world = try CoordinatorWorld(device: fx.device)
        let latch = CoordinatorLatch()
        let cache = world.cache
        let credentials = fx.credentials
        let playlist = fx.playlist
        let provider: @Sendable (UUID, Bool) async throws -> ProgrammeRefreshOutcome = { _, _ in
            let transport = HTTPTransport { _ in
                try await latch.wait()
                return Data(CoordinatorSelectionFixtures.providerFeed.utf8)
            }
            return try await SourceImporter(transport: transport, store: credentials, cache: cache).refreshProgrammes(playlist)
        }
        let coordinator = world.coordinator(provider: provider)
        let target = EPGRefreshTarget.provider(playlist: playlist.id)
        let run = Task { await coordinator.syncNow(target) }
        #expect(await coordinatorWaitUntil { (try? world.attempt(of: playlist.id).id) != nil })

        // Ein Vollimport derselben Playlist meldet sich an: Sein Auftrag ersetzt den des Koordinatorlaufs.
        _ = try await cache.beginProgrammeAttempt(
            storeID: playlist.id, purpose: .import, at: Date(), orderGuard: cache.orderCheck
        )
        latch.openUp()

        #expect(await run.value == .superseded, "der neuere Auftrag gewinnt, ohne Wort und ohne Nachfolger im Koordinator")
        #expect(try await world.titles(playlist.id) == ["Alt"])
        #expect(try world.attempt(of: playlist.id).word == nil)
        #expect(await coordinator.status()[target]?.phase == .finished(.superseded))
        #expect(await coordinator.queueSnapshot().running == nil)
    }

    @Test func aRunSupersededByAnAddressChangeLeavesNoStatusError() async throws {
        let outcome = try await supersededRun { world, entry in
            try await world.cache.changeProgrammeAddress(storeID: entry) {}
        }
        #expect(outcome.result == .superseded)
        #expect(try outcome.world.attempt(of: outcome.entry).word == nil)
        #expect(try await outcome.world.titles(outcome.entry).isEmpty)
        #expect(await outcome.coordinator.status()[.external(entryID: outcome.entry)]?.phase == .finished(.superseded))
    }

    @Test func aRemoteDisableDuringARunEndsSupersededWithoutReconcile() async throws {
        let outcome = try await supersededRun { world, entry in
            try await world.device.deliver([epgRow(.enabled, entry, counter: 1, at: 100, flag: false)])
        }
        #expect(outcome.result == .superseded)
        #expect(try outcome.world.attempt(of: outcome.entry).word == nil)
        #expect(try await outcome.world.titles(outcome.entry).isEmpty)
    }

    @Test func aDeletedTargetEndsSupersededAndItsStatusDisappears() async throws {
        let outcome = try await supersededRun { world, entry in
            try await world.device.repository.delete(entryID: entry)
        }
        #expect(outcome.result == .superseded)
        #expect(await outcome.coordinator.status()[.external(entryID: outcome.entry)] == nil)
    }

    // MARK: - K-27: Neuprüfung vor dem Start

    @Test func eachTargetIsRecheckedRightBeforeItsRun() async throws {
        let pair = try await CoordinatorPair()
        // Die erste Quelle nur von Hand: Die Automatik plant allein die zweite.
        try await pair.world.device.repository.setInterval(entryID: pair.first, hours: 0)
        let coordinator = pair.coordinator()
        let holding = EPGRefreshTarget.external(entryID: pair.first)
        let planned = EPGRefreshTarget.external(entryID: pair.second)
        let nowCopy = now
        let holder = Task { await coordinator.syncNow(holding) }
        #expect(await coordinatorAwaitRunning(coordinator, holding))
        let pass = Task { await coordinator.runAutomaticPass(activePlaylist: nil, network: .unmetered, now: nowCopy) }
        #expect(await coordinatorAwaitWishes(coordinator, planned, 1))

        // Zwischen Planung und Start schaltet ein anderes Gerät die zweite Quelle aus.
        try await pair.world.device.deliver([epgRow(.enabled, pair.second, counter: 1, at: 100, flag: false)])
        pair.latch.openUp()
        _ = await holder.value

        #expect(await pass.value == [EPGRunReport(target: planned, result: .superseded)])
        #expect(pair.world.recorder.downloads.map(\.host) == [CoordinatorPair.firstHost], "die zweite Quelle lud nie")
        #expect(try pair.world.attempt(of: pair.second).at == nil)
    }
}
