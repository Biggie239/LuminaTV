import Foundation
import SwiftData
import Testing
import IPTVModels
@testable import IPTVSync

/// B-905 PR 5b, Plan §23.4 (K-21 bis K-23) und §23.11: Reset, Status, mehrere Fenster, Containerwechsel.
@Suite(.timeLimit(.minutes(3))) struct EPGRefreshCoordinatorStatusTests {
    private let now = CoordinatorWorld.now

    // MARK: - K-21: Reset

    @Test func aPassDuringAResetStartsNothing() async throws {
        let world = try CoordinatorWorld()
        let entry = try await world.addExternal()
        let playlist = UUID()
        try world.device.addPlaylist(playlist)
        let coordinator = world.coordinator()
        let gate = ActivityQuiesce()
        gate.engage()
        let nowCopy = now

        try await ActivityQuiesce.$current.withValue(gate) {
            #expect(await coordinator.runAutomaticPass(activePlaylist: playlist, network: .unmetered, now: nowCopy).isEmpty)
            #expect(await coordinator.syncNow(.external(entryID: entry)) == nil)
            let all = try await coordinator.syncAllNow(activePlaylist: playlist)
            #expect(all.isEmpty)
        }

        #expect(world.recorder.downloadCount == 0)
        #expect(world.recorder.providerCalls.isEmpty)
        #expect(await coordinator.status().isEmpty)
        #expect(try world.attempt(of: entry).at == nil)
    }

    @Test func aResetDuringARunWritesNothing() async throws {
        let world = try CoordinatorWorld()
        let entry = try await world.addExternal()
        let latch = CoordinatorLatch()
        let coordinator = world.coordinator(download: world.download(latch: latch))
        let gate = ActivityQuiesce()
        let target = EPGRefreshTarget.external(entryID: entry)
        let run = Task {
            await ActivityQuiesce.$current.withValue(gate) { await coordinator.syncNow(target) }
        }
        #expect(await coordinatorWaitUntil { world.recorder.downloadCount == 1 })

        gate.engage()
        latch.openUp()

        #expect(await run.value == nil, "ein Reset verwirft das Ergebnis")
        #expect(await coordinator.status()[target] == nil)
        #expect(try world.attempt(of: entry).word == nil)
        #expect(try await world.titles(entry).isEmpty, "nichts geschrieben")
        gate.release()
    }

    // MARK: - K-22, K-23: Status

    @Test func aLateProgressOfAnOldRunNeverChangesTheStatus() async throws {
        let world = try CoordinatorWorld()
        let entry = try await world.addExternal()
        let coordinator = world.coordinator()
        let target = EPGRefreshTarget.external(entryID: entry)
        #expect(await coordinator.syncNow(target) == .updated(count: 2, truncated: false))
        let finished = try #require(await coordinator.status()[target])

        await coordinator.reportProgress(target, runID: finished.runID, count: 999)
        await coordinator.reportProgress(target, runID: UUID(), count: 999)

        #expect(await coordinator.status()[target] == finished, "nach dem Abschluss ändert kein Fortschritt mehr etwas")
    }

    @Test func anOldRunResultNeverOverwritesANewerRunStatus() async throws {
        let pair = try await CoordinatorPair()
        let coordinator = pair.coordinator()
        let target = EPGRefreshTarget.external(entryID: pair.second)
        #expect(await coordinator.syncNow(target) == .updated(count: 2, truncated: false))
        let oldRun = try #require(await coordinator.status()[target]).runID

        let first = EPGRefreshTarget.external(entryID: pair.first)
        let newer = Task { await coordinator.syncNow(first) }
        #expect(await coordinatorAwaitRunning(coordinator, first))
        // Der Platz in der Warteschlange und der Bretteintrag „läuft“ entstehen in zwei Schritten; erst den
        // veröffentlichten Laufstatus abwarten, sonst liest der Test bisweilen noch „wartet“ (CI #902, 2026-12-07).
        #expect(await coordinatorWaitUntil { await coordinator.status()[first]?.phase == .running(count: 0) })
        let newerRun = try #require(await coordinator.status()[first]).runID
        await coordinator.apply(.finish(first, runID: oldRun, .failed(.write)))
        await coordinator.apply(.cancel(first, runID: oldRun))

        let status = try #require(await coordinator.status()[first])
        #expect(status.runID == newerRun)
        #expect(status.phase == .running(count: 0))
        pair.latch.openUp()
        _ = await newer.value
    }

    @Test func theStatusStreamStartsWithTheCurrentStateAndFollowsEveryChange() async throws {
        let world = try CoordinatorWorld()
        let entry = try await world.addExternal()
        let coordinator = world.coordinator()
        let target = EPGRefreshTarget.external(entryID: entry)
        var iterator = coordinator.statusUpdates.makeAsyncIterator()
        let initial = await iterator.next()
        #expect(initial?.isEmpty == true)

        #expect(await coordinator.syncNow(target) == .updated(count: 2, truncated: false))

        var last: EPGRunPhase?
        while let snapshot = await iterator.next() {
            last = snapshot[target]?.phase
            if case .finished = last { break }
        }
        #expect(last == .finished(.updated(count: 2, truncated: false)))
    }

    // MARK: - Zwei Fenster, Containerwechsel

    @Test func twoWindowsWithDifferentActivePlaylistsShareTheTurn() async throws {
        let world = try CoordinatorWorld()
        let externalID = try await world.addExternal()
        let externalTarget = EPGRefreshTarget.external(entryID: externalID)
        let first = UUID()
        let second = UUID()
        try world.device.addPlaylist(first)
        try world.device.addPlaylist(second)
        // Quellentor + Anbieter-Riegel statt 30-ms-Pause (B-961): Hält die externe Anmeldung
        // fest, bis beide Fenster ihren Anbieter-Abruf abgeschlossen und sich gemeinsam auf die externe Quelle
        // eingereiht haben (`wishCount == 2`), bevor `lastProgrammeAttemptAt` geschrieben wird.
        let providerLatch = CoordinatorLatch()
        let coordinator = world.coordinator(
            provider: world.provider(outcome: .refreshed(programmeCount: 3), latch: providerLatch)
        )
        let nowCopy = now

        let (one, two) = try await SourceWriteGate.withExclusiveAccess(sourceID: externalID, on: world.cache.sourceWriteGate) {
            let one = Task { await coordinator.runAutomaticPass(activePlaylist: first, network: .unmetered, now: nowCopy) }
            #expect(await coordinatorWaitUntil { world.recorder.providerCalls.count == 1 })
            let two = Task { await coordinator.runAutomaticPass(activePlaylist: second, network: .unmetered, now: nowCopy) }
            #expect(await coordinatorAwaitWishes(coordinator, .provider(playlist: second), 1))
            providerLatch.openUp()
            #expect(await coordinatorAwaitWishes(coordinator, externalTarget, 2))
            return (one, two)
        }
        let (left, right) = await (one.value, two.value)

        #expect(left.map(\.target).contains(.provider(playlist: first)))
        #expect(right.map(\.target).contains(.provider(playlist: second)))
        #expect(left.map(\.target).contains(externalTarget))
        #expect(right.map(\.target).contains(externalTarget))
        #expect(Set(world.recorder.providerCalls.map(\.playlist)) == [first, second])
        #expect(world.recorder.downloadCount == 1, "die externe Quelle lädt für beide Fenster nur einmal")
        #expect(world.recorder.maxInFlight == 1)
    }

    @Test func aLateCompletionAfterAContainerSwitchTouchesOnlyItsOwnCoordinator() async throws {
        let pair = try await CoordinatorPair()
        let coordinatorA = pair.coordinator()
        let target = EPGRefreshTarget.external(entryID: pair.first)
        let nowCopy = now
        let pass = Task { await coordinatorA.runAutomaticPass(activePlaylist: nil, network: .unmetered, now: nowCopy) }
        #expect(await coordinatorWaitUntil { pair.world.recorder.downloadCount == 1 })

        // Containerwechsel: Der neue Container bekommt seinen eigenen Koordinator und läuft vollständig durch.
        let other = try CoordinatorWorld()
        let otherEntry = try await other.addExternal()
        let coordinatorB = other.coordinator()
        #expect(await coordinatorB.syncNow(.external(entryID: otherEntry)) == .updated(count: 2, truncated: false))
        let before = await coordinatorB.status()

        pair.latch.openUp()
        _ = await pass.value

        #expect(await coordinatorB.status() == before, "der späte Abschluss des alten Containers ändert den neuen nicht")
        #expect(await coordinatorB.status()[target] == nil)
        #expect(await coordinatorA.status()[target]?.phase == .finished(.updated(count: 2, truncated: false)))
        #expect(try await other.titles(otherEntry).count == 2)
    }
}
