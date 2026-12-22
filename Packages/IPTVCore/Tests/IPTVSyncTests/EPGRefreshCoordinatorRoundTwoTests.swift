import Foundation
import SwiftData
import Testing
import IPTVModels
@testable import IPTVSync

/// B-905 PR 5b: Reset zwischen Schleifenprüfung und Aufnahme, Schlüsselbund
/// einer wartenden Quelle. Die Registry-Wege (Rückkehr zu Container A) stehen in `EPGRefreshCoordinatorRegistryTests`.
@Suite(.timeLimit(.minutes(3))) struct EPGRefreshCoordinatorRoundTwoTests {
    private let now = CoordinatorWorld.now

    struct QueuedRun {
        let coordinator: EPGRefreshCoordinator
        let pass: Task<[EPGRunReport], Never>
        let holder: Task<EPGRunResult?, Never>
    }

    /// Ein Reset, der genau zwischen der Schleifenprüfung und der Auftragsaufnahme beginnt und endet (die injizierte
    /// Uhr wird dort gelesen), lässt den alten Durchlauf kein Ziel mehr aufnehmen.
    @Test func aResetBetweenTheLoopCheckAndTheAdmissionStartsNoRun() async throws {
        let world = try CoordinatorWorld()
        let entry = try await world.addExternal()
        let gate = ActivityQuiesce()
        let fired = ClockHook(gate)
        let coordinator = world.coordinator(clock: { fired.tick(); return CoordinatorWorld.now })

        let reports = try await ActivityQuiesce.$current.withValue(gate) { try await coordinator.syncAllNow(activePlaylist: nil) }

        #expect(fired.didFire)
        #expect(reports.allSatisfy { $0.result == nil }, "kein Lauf")
        #expect(world.recorder.downloadCount == 0, "kein Abruf")
        #expect(await coordinator.status().isEmpty, "kein Status")
        #expect(try world.attempt(of: entry).at == nil)
    }

    @Test func aResetBetweenTheEntryAndTheAdmissionStartsNoHandstart() async throws {
        let world = try CoordinatorWorld()
        let entry = try await world.addExternal()
        let gate = ActivityQuiesce()
        let fired = ClockHook(gate)
        let coordinator = world.coordinator(clock: { fired.tick(); return CoordinatorWorld.now })

        let result = await ActivityQuiesce.$current.withValue(gate) { await coordinator.syncNow(.external(entryID: entry)) }

        #expect(fired.didFire)
        #expect(result == nil)
        #expect(world.recorder.downloadCount == 0)
        #expect(await coordinator.status().isEmpty)
    }

    // MARK: - Schlüsselbund der wartenden Quelle

    private func queuedBehindAHolder(
        _ pair: CoordinatorPair
    ) async throws -> QueuedRun {
        try await pair.world.device.repository.setInterval(entryID: pair.first, hours: 0)
        let coordinator = pair.coordinator()
        let holding = EPGRefreshTarget.external(entryID: pair.first)
        let nowCopy = now
        let holder = Task { await coordinator.syncNow(holding) }
        #expect(await coordinatorAwaitRunning(coordinator, holding))
        let pass = Task { await coordinator.runAutomaticPass(activePlaylist: nil, network: .unmetered, now: nowCopy) }
        #expect(await coordinatorAwaitWishes(coordinator, .external(entryID: pair.second), 1))
        return QueuedRun(coordinator: coordinator, pass: pass, holder: holder)
    }

    @Test func aQueuedSourceWhoseKeychainTurnsUnreadableFailsInsteadOfSuperseding() async throws {
        let pair = try await CoordinatorPair()
        let queued = try await queuedBehindAHolder(pair)

        pair.world.cache.setEPGAddressStoreForTesting(UnreadableVersionsStore(base: pair.world.device.store))
        pair.latch.openUp()
        _ = await queued.holder.value

        #expect(await queued.pass.value.first?.result == .failed(nil), "ein Lesefehler ist kein überholter Auftrag")
        #expect(pair.world.recorder.downloads.map(\.host) == [CoordinatorPair.firstHost], "kein Abruf der zweiten Quelle")
        #expect(try pair.world.attempt(of: pair.second).at == nil, "kein Versuchsstempel")
        #expect(try pair.world.attempt(of: pair.second).word == nil)
    }

    @Test func aQueuedSourceWhoseAddressDisappearsIsSupersededNotFailed() async throws {
        let pair = try await CoordinatorPair()
        let queued = try await queuedBehindAHolder(pair)

        try pair.world.device.store.deleteAll(entryID: pair.second)
        pair.latch.openUp()
        _ = await queued.holder.value

        #expect(await queued.pass.value.first?.result == .superseded, "Gegenprobe: bestätigt fehlend ist nicht unlesbar")
        #expect(pair.world.recorder.downloads.map(\.host) == [CoordinatorPair.firstHost])
        #expect(try pair.world.attempt(of: pair.second).at == nil)
    }

    @Test func theAutomaticAdmissionReportsAnUnreadableKeychainAsAnErrorNotADenial() async throws {
        let world = try CoordinatorWorld()
        let entry = try await world.addExternal()
        let denied = EPGAutomaticAdmission.DeniedFlag()
        let refresher = EPGSourceRefresher(
            cache: world.cache, loadAddress: { _ in "https://epg.example.test/guide.xml" },
            download: { _, _ in throw TransportFailure() },
            orderGuard: EPGAutomaticAdmission(
                base: world.cache.orderCheck, entryID: entry, container: world.container,
                addresses: UnreadableVersionsStore(base: world.device.store), deniedForAddress: denied
            ),
            clock: { CoordinatorWorld.now }
        )

        var thrown: EPGRefreshError?
        do { _ = try await refresher.refreshEPGSource(entryID: entry) } catch let error as EPGRefreshError { thrown = error }

        #expect(thrown == .unreadable)
        #expect(!denied.isSet, "keine Absage wegen fehlender Adresse")
        #expect(try world.attempt(of: entry).at == nil, "vor dem Schreiben der Versuchszeit")
    }
}
