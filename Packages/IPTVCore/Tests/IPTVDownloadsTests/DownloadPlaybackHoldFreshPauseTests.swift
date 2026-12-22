import Foundation
import os
import Testing
import IPTVModels
@testable import IPTVSync
@testable import IPTVDownloads

/// Zählt die Registry-Ablesungen und hält auf Wunsch eine davon **nach dem Lesen** an — der Zeilenstand,
/// den der Aufrufer danach bekommt, ist dann veraltet.
actor RegistryReadProbe {
    private(set) var reads = 0
    private var gate: TestSignal?
    private(set) var isWaiting = false

    /// Hält die nächste Ablesung an `gate` an.
    func arm(_ gate: TestSignal) { self.gate = gate }

    func onRead() async {
        reads += 1
        guard let gate else { return }
        self.gate = nil
        isWaiting = true
        await gate.wait()
        isWaiting = false
    }
}

/// B-931 PR 2, Restgrenze 3: Kein Erwerber verlässt sich auf eine Pause, deren Ablesung vor seinem
/// Aufruf begann.
///
/// **Namensliste dieser Datei** (RG3-1 bis RG3-7 des Plans):
/// 1. `aBoundAcquirerJoiningAfterTheReadingGetsAFreshPass` (RG3-1)
/// 2. `anUnboundAcquirerJoiningAfterTheReadingGetsAFreshPass` (RG3-2)
/// 3. `anAcquirerArrivingAtAFinishedPauseGetsAFreshPass` (RG3-3)
/// 4. `anAcquirerJoiningBeforeTheReadingSharesThePass` (RG3-4)
/// 5. `neverTwoPausesOfOneAccountRunAtTheSameTime` (RG3-5)
/// 6. `aFailedStalePassIsPassedOnToTheLaterAcquirer` (RG3-6)
/// 7. `thePauseSlotIsEmptyAfterEveryRun` (RG3-7)
extension DownloadPlaybackHoldTests {

    private func readyProbe(_ harness: DownloadHarness) async -> RegistryReadProbe {
        let probe = RegistryReadProbe()
        await harness.registry.setAfterAllReadHook { await probe.onRead() }
        return probe
    }

    /// Ablesung steht in der Registry-Ablesung (Zeile in `preempting`: „Anhalten schon angefordert“, also
    /// `true`); danach läuft die Zeile wieder (`downloading`), und der Erwerber B kommt dazu.
    private func joinAfterAStaleReading(boundA: Bool, boundB: Bool) async throws {
        let fixture = try await running()
        let harness = fixture.harness
        defer { harness.transport.finish(); fixture.task.cancel() }
        let coordinator = harness.coordinator
        let account = fixture.sourceID.uuidString
        let probe = await readyProbe(harness)
        _ = try await harness.registry.apply(
            .suspensionRequested(attemptID: fixture.attempt, reason: .ownPlayback), to: fixture.row.id
        )
        // Simuliert ein `preempting` mit bereits ausgesprochenem Abbruch (B-968), damit Pass P
        // ein veraltetes `true` abliest, bevor die Zeile wieder nach `downloading` zurückkehrt.
        let runID = await coordinator.activeAttempt?.runID
        await coordinator.recordCancellationSpoken(attemptID: fixture.attempt, runID: runID)
        let gate = TestSignal()
        await probe.arm(gate)
        let sourceA = PlaybackStartPermitSource()
        let sourceB = PlaybackStartPermitSource()

        let first = Task {
            await coordinator.beginPlaybackHold(
                sourceID: fixture.sourceID, permit: boundA ? sourceA.permit() : .unconditional
            )
        }
        await waitUntil("Pass P steht in der Ablesung") { await probe.isWaiting }
        // Die Ablesung ist vorbei und hat „kein laufender Transfer“ gesehen; jetzt läuft die Zeile wieder.
        _ = try await harness.registry.apply(.preemptionWithdrawn(attemptID: fixture.attempt), to: fixture.row.id)
        #expect(try await harness.snapshot(fixture.row.id)?.status == .downloading)
        let second = Task {
            await coordinator.beginPlaybackHold(
                sourceID: fixture.sourceID, permit: boundB ? sourceB.permit() : .unconditional
            )
        }
        await waitUntil("B ist gezählt") { await coordinator.playbackHolds[account] == 2 }
        await gate.open()

        #expect(await second.value)
        #expect(await first.value)
        #expect(
            await harness.transport.calls.contains(.suspend(fixture.attempt)),
            "B darf erst nach einem frischen Pass `true` bekommen: Der Transfer läuft sonst weiter."
        )
        #expect(try await harness.snapshot(fixture.row.id)?.status != .downloading)
        #expect(await coordinator.inFlightPauses.isEmpty)
        await coordinator.endPlaybackHold(sourceID: fixture.sourceID)
        await coordinator.endPlaybackHold(sourceID: fixture.sourceID)
    }

    /// **RG3-1 (gebunden):** B bindet an eine Freigabe und tritt nach dem Ablesebeginn bei.
    @Test(.timeLimit(.minutes(1))) func aBoundAcquirerJoiningAfterTheReadingGetsAFreshPass() async throws {
        try await joinAfterAStaleReading(boundA: true, boundB: true)
    }

    /// **RG3-2 (ungebunden):** dasselbe mit `.unconditional`.
    @Test(.timeLimit(.minutes(1))) func anUnboundAcquirerJoiningAfterTheReadingGetsAFreshPass() async throws {
        try await joinAfterAStaleReading(boundA: false, boundB: false)
    }

    /// **RG3-3:** B tritt ein, nachdem die Pause fertig ist, der Platz aber noch nicht geräumt wurde.
    @Test(.timeLimit(.minutes(1))) func anAcquirerArrivingAtAFinishedPauseGetsAFreshPass() async throws {
        let fixture = try await running()
        let harness = fixture.harness
        defer { harness.transport.finish(); fixture.task.cancel() }
        let coordinator = harness.coordinator
        let source = PlaybackStartPermitSource()
        await coordinator.connectionLimit(forSource: fixture.sourceID)
        await coordinator.injectFinishedPause(account: fixture.sourceID.uuidString)

        let granted = await coordinator.beginPlaybackHold(sourceID: fixture.sourceID, permit: source.permit())

        #expect(granted)
        #expect(
            await harness.transport.calls.contains(.suspend(fixture.attempt)),
            "Eine fertige Pause hat den Transfer dieses Erwerbers nie angehalten."
        )
        #expect(try await harness.snapshot(fixture.row.id)?.status != .downloading)
        #expect(await coordinator.inFlightPauses.isEmpty)
        await coordinator.endPlaybackHold(sourceID: fixture.sourceID)
    }

    /// **RG3-4:** Beitritt vor dem Ablesebeginn: Der Pass wartet noch auf einen entstehenden Versuch.
    /// B teilt dessen Ergebnis — es gibt keine zweite Ablesung.
    @Test(.timeLimit(.minutes(1))) func anAcquirerJoiningBeforeTheReadingSharesThePass() async throws {
        let fixture = try await running()
        let harness = fixture.harness
        defer { harness.transport.finish(); fixture.task.cancel() }
        let coordinator = harness.coordinator
        let account = fixture.sourceID.uuidString
        await coordinator.connectionLimit(forSource: fixture.sourceID)
        let beginning = UUID()
        #expect(await coordinator.markBeginningUnlessHeld(attemptID: beginning, sourceID: fixture.sourceID))
        let probe = await readyProbe(harness)
        let gate = TestSignal()
        await probe.arm(gate)

        let first = Task { await coordinator.beginPlaybackHold(sourceID: fixture.sourceID) }
        let secondDone = OSAllocatedUnfairLock(initialState: false)
        let second = Task { () -> Bool in
            let granted = await coordinator.beginPlaybackHold(sourceID: fixture.sourceID)
            secondDone.withLock { $0 = true }
            return granted
        }
        await waitUntil("Beide sind gezählt und warten auf den entstehenden Versuch") {
            await coordinator.playbackHolds[account] == 2
        }
        #expect(await probe.reads == 0)
        await coordinator.finishBeginning(attemptID: beginning)
        await waitUntil("Der Pass liest") { await probe.isWaiting }
        await gate.open()

        #expect(await first.value)
        #expect(await second.value)
        #expect(secondDone.withLock { $0 })
        for _ in 0..<200 { await Task.yield() }
        #expect(await probe.reads == 1, "B teilt den Pass und braucht keine zweite Ablesung.")
        #expect(await harness.transport.calls.contains(.suspend(fixture.attempt)))
        await coordinator.endPlaybackHold(sourceID: fixture.sourceID)
        await coordinator.endPlaybackHold(sourceID: fixture.sourceID)
    }

    /// **RG3-5:** Während der Pass liest, startet B keinen eigenen: Es bleibt bei einer Ablesung.
    @Test(.timeLimit(.minutes(1))) func neverTwoPausesOfOneAccountRunAtTheSameTime() async throws {
        let fixture = try await running()
        let harness = fixture.harness
        defer { harness.transport.finish(); fixture.task.cancel() }
        let coordinator = harness.coordinator
        let account = fixture.sourceID.uuidString
        let probe = await readyProbe(harness)
        let gate = TestSignal()
        await probe.arm(gate)

        let first = Task { await coordinator.beginPlaybackHold(sourceID: fixture.sourceID) }
        await waitUntil("Der Pass steht in der Ablesung") { await probe.isWaiting }
        let secondDone = OSAllocatedUnfairLock(initialState: false)
        let second = Task { () -> Bool in
            let granted = await coordinator.beginPlaybackHold(sourceID: fixture.sourceID)
            secondDone.withLock { $0 = true }
            return granted
        }
        await waitUntil("B ist gezählt") { await coordinator.playbackHolds[account] == 2 }
        for _ in 0..<200 { await Task.yield() }
        #expect(await probe.reads == 1, "B hat keinen eigenen Pass gestartet.")
        #expect(secondDone.withLock { $0 } == false)

        await gate.open()
        #expect(await first.value)
        #expect(await second.value)
        await coordinator.endPlaybackHold(sourceID: fixture.sourceID)
        await coordinator.endPlaybackHold(sourceID: fixture.sourceID)
    }

    /// **RG3-6:** Der veraltete Pass scheitert (`false`, die Absicht ließ sich nicht speichern). B bekommt
    /// dieses `false` wie in der Basis und startet ohne Sperre; es gibt keinen frischen Pass. Ein frischer Pass
    /// könnte eine Zeile in `preempting` nach gescheiterter Rücknahme für angehalten halten (S9e2).
    @Test(.timeLimit(.minutes(1))) func aFailedStalePassIsPassedOnToTheLaterAcquirer() async throws {
        let fixture = try await running()
        let harness = fixture.harness
        defer { harness.transport.finish(); fixture.task.cancel() }
        let coordinator = harness.coordinator
        let account = fixture.sourceID.uuidString
        let probe = await readyProbe(harness)
        let gate = TestSignal()
        await probe.arm(gate)

        let first = Task { await coordinator.beginPlaybackHold(sourceID: fixture.sourceID) }
        await waitUntil("Der Pass steht in der Ablesung") { await probe.isWaiting }
        await harness.registry.failNextApplies(3)
        let second = Task { await coordinator.beginPlaybackHold(sourceID: fixture.sourceID) }
        await waitUntil("B ist gezählt") { await coordinator.playbackHolds[account] == 2 }
        await gate.open()

        #expect(await first.value == false)
        #expect(await second.value == false, "Ein gescheiterter Pass gilt auch für den späteren Erwerber.")
        #expect(!(await harness.transport.calls.contains(.suspend(fixture.attempt))))
        #expect(await coordinator.inFlightPauses.isEmpty)
        #expect(await coordinator.playbackHolds.isEmpty, "Beide Erwerbe sind zurückgenommen.")
    }

    /// **RG3-7:** Nach allen Läufen ist kein Platz belegt — auch nicht nach einem gemeinsamen Beitritt.
    @Test(.timeLimit(.minutes(1))) func thePauseSlotIsEmptyAfterEveryRun() async throws {
        let fixture = try await running()
        let harness = fixture.harness
        defer { harness.transport.finish(); fixture.task.cancel() }
        let coordinator = harness.coordinator

        async let first = coordinator.beginPlaybackHold(sourceID: fixture.sourceID)
        async let second = coordinator.beginPlaybackHold(sourceID: fixture.sourceID)
        #expect(await first)
        #expect(await second)

        #expect(await coordinator.inFlightPauses.isEmpty)
        await coordinator.endPlaybackHold(sourceID: fixture.sourceID)
        await coordinator.endPlaybackHold(sourceID: fixture.sourceID)
        #expect(await coordinator.inFlightPauses.isEmpty)
    }
}
