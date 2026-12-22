import Foundation
import Testing
import IPTVModels
@testable import IPTVSync
@testable import IPTVDownloads

/// Die Pause einer gebundenen Sperre (B-907 PR 3b, S9, Weg B): Der Abbruch geschieht atomar unter
/// der Freigabe, die Rücknahme nur ohne ausgesprochenen Abbruch (R1), die Ablehnung am Start parkt.
///
/// **Namensliste dieser Datei:**
/// 1. `aRevokedPermitBeforeTheCancellationLeavesTheTransferRunning` (S9a)
/// 2. `aPermitRevokedWhileTheStartIsCreatedLeavesTheTransferRunning` (S9b)
/// 3. `aResumableTransferResumesByItselfWhenTheRevokeFollowsTheCancellation` (S9c1)
/// 4. `aResumableTransferResumesByItselfWhenTheCallbackComesAfterTheRevoke` (S9c2)
/// 5. `aNonResumableTransferRestartsWithTheSameAttemptAfterALateRevoke` (S9d)
/// 6. `anUnconditionalAcquirerJoiningTheBoundPauseGetsTheSuspension` (S9e)
/// 7. `anUnconditionalAcquirerAroundTheWithdrawalOnlyGetsTrueWhileThePausedTransfer` (S9e2, 3 Fälle)
/// 8. `aLatchedHoldSurvivesARevokeAndKeepsTheRowWaitingUntilItEnds` (S9f)
/// 9. `aStartRefusedByOnlyConditionalHoldsParksTheResumeInsteadOfDroppingIt` (S9g)
/// 10. `theParkingDoesNotDependOnTheValidityOfThePermit` (S9g2)
/// 11. `aFailedParkWriteResumesWithTheSameAttemptAndTheBlockAfterReconcile` (S9h)
/// 12. `aUserCancelBeforeTheReconcileDropsTheBlockAndTheMarker` (S9h2)
/// 13. `aFailingReconcileWriteKeepsTheMarkerAndNeverDiscards` (S9h3)
extension DownloadPlaybackHoldTests {

    private func attemptRow(_ fixture: Running) async throws -> DownloadSnapshot {
        try #require(try await fixture.harness.snapshot(fixture.row.id))
    }

    private func expectNothingCounted(_ harness: DownloadHarness) async {
        #expect(await harness.coordinator.playbackHolds.isEmpty)
        #expect(await harness.coordinator.holdAccountStacks.isEmpty)
        #expect(await harness.coordinator.conditionalHolds.isEmpty)
        #expect(await harness.coordinator.inFlightPauses.isEmpty)
    }

    /// **S9a:** Der Widerruf fällt vor den Abbruch im Transport. Nichts wird ausgesprochen, die
    /// Absicht wird zurückgenommen, Bytes und Kennung bleiben.
    @Test func aRevokedPermitBeforeTheCancellationLeavesTheTransferRunning() async throws {
        let fixture = try await running()
        let harness = fixture.harness
        defer { harness.transport.finish(); fixture.task.cancel() }
        let gate = TestSignal()
        await harness.transport.setCancelGate(gate)
        let source = PlaybackStartPermitSource()

        let beginning = Task {
            await harness.coordinator.beginPlaybackHold(sourceID: fixture.sourceID, permit: source.permit())
        }
        await waitUntil("Der Transport wartet vor dem Abbruch") { await harness.transport.isWaitingInCancel }
        #expect(try await attemptRow(fixture).status == .preempting)
        source.revoke()
        await gate.open()

        #expect(await beginning.value == false)
        let row = try await attemptRow(fixture)
        #expect(row.status == .downloading)
        #expect(row.byteCount == 1_000)
        #expect(row.currentAttemptID == fixture.attempt)
        #expect(await harness.transport.calls.contains(.suspend(fixture.attempt)) == false)
        await expectNothingCounted(harness)
    }

    /// **S9b:** Der Widerruf fällt in die Auftragserzeugung. Der Start läuft normal an.
    @Test func aPermitRevokedWhileTheStartIsCreatedLeavesTheTransferRunning() async throws {
        let harness = try DownloadHarness()
        let task = Task { await harness.coordinator.run() }
        defer { harness.transport.finish(); task.cancel() }
        let sourceID = UUID()
        let gate = TestSignal()
        await harness.transport.setBeginCreationGate(gate)
        let row = try await harness.enqueue(streamID: "creating", sourceID: sourceID)
        await harness.coordinator.networkClassChanged(.unrestricted)
        let pass = Task { await harness.coordinator.schedulePass() }
        await waitUntil("Der Auftrag wird gerade erzeugt") {
            await harness.transport.isWaitingBeforeTaskCreation
        }
        let source = PlaybackStartPermitSource()
        let holding = Task {
            await harness.coordinator.beginPlaybackHold(sourceID: sourceID, permit: source.permit())
        }
        await waitUntil("Die Sperre ist gezählt und wartet auf den Auftrag") {
            await harness.coordinator.conditionalHolds.count == 1
        }

        source.revoke()
        await gate.open()

        #expect(await holding.value == false)
        await pass.value
        await waitUntil("Der Transfer läuft normal") {
            (try? await harness.snapshot(row.id))?.status == .downloading
        }
        #expect(await harness.transport.calls.contains { if case .suspend = $0 { true } else { false } } == false)
        await expectNothingCounted(harness)
    }

    /// **S9c1:** Der Abbruch ist ausgesprochen und die Zeile `suspended`, dann fällt der Widerruf.
    /// Keine Rücknahme (R1): Die Zeile setzt von selbst fort, mit derselben Kennung und dem Block.
    @Test func aResumableTransferResumesByItselfWhenTheRevokeFollowsTheCancellation() async throws {
        let fixture = try await running()
        let harness = fixture.harness
        defer { harness.transport.finish(); fixture.task.cancel() }
        await harness.transport.setResumable(fixture.attempt)
        let gate = TestSignal()
        await harness.transport.setAfterSuspendGate(gate)
        let source = PlaybackStartPermitSource()

        let beginning = Task {
            await harness.coordinator.beginPlaybackHold(sourceID: fixture.sourceID, permit: source.permit())
        }
        await waitUntil("Der Abbruch ist ausgesprochen") { await harness.transport.isWaitingAfterSuspend }
        await waitUntil("Die Zeile wartet") {
            (try? await harness.snapshot(fixture.row.id))?.status == .suspended
        }
        source.revoke()
        await gate.open()

        #expect(await beginning.value == false)
        await waitUntil("Die Zeile läuft wieder") {
            (try? await harness.snapshot(fixture.row.id))?.status == .downloading
        }
        let resumed = try await attemptRow(fixture)
        #expect(resumed.currentAttemptID == fixture.attempt)
        #expect(resumed.suspensionReason == nil, "Nie `accessContended` durch eine Rücknahme nach dem Abbruch.")
        #expect(await harness.transport.begunWithResume == [fixture.attempt])
        await expectNothingCounted(harness)
    }

    /// **S9c2:** Wie S9c1, aber der Rückruf des Transports kommt erst nach dem Widerruf.
    @Test func aResumableTransferResumesByItselfWhenTheCallbackComesAfterTheRevoke() async throws {
        let fixture = try await running()
        let harness = fixture.harness
        defer { harness.transport.finish(); fixture.task.cancel() }
        await harness.transport.setResumable(fixture.attempt)
        await harness.transport.setDefersSuspensionEvent(true)
        let gate = TestSignal()
        await harness.transport.setAfterSuspendGate(gate)
        let source = PlaybackStartPermitSource()

        let beginning = Task {
            await harness.coordinator.beginPlaybackHold(sourceID: fixture.sourceID, permit: source.permit())
        }
        await waitUntil("Der Abbruch ist ausgesprochen") { await harness.transport.isWaitingAfterSuspend }
        #expect(try await attemptRow(fixture).status == .preempting)
        source.revoke()
        await gate.open()
        #expect(await beginning.value == false)
        #expect(try await attemptRow(fixture).status == .preempting, "Der Rückruf steht noch aus.")

        await harness.transport.releaseSuspensionEvent()

        await waitUntil("Die Zeile läuft wieder") {
            (try? await harness.snapshot(fixture.row.id))?.status == .downloading
        }
        let resumed = try await attemptRow(fixture)
        #expect(resumed.currentAttemptID == fixture.attempt)
        #expect(resumed.suspensionReason == nil)
        #expect(await harness.transport.begunWithResume == [fixture.attempt])
        await expectNothingCounted(harness)
    }

    /// **S9d (benannte Grenze):** Ohne Fortsetzungsblock verliert die Zeile ihren Stand — die Pause
    /// wurde unter gültiger Freigabe ausgesprochen. Dieselbe Kennung läuft bei 0 neu an.
    @Test func aNonResumableTransferRestartsWithTheSameAttemptAfterALateRevoke() async throws {
        let fixture = try await running()
        let harness = fixture.harness
        defer { harness.transport.finish(); fixture.task.cancel() }
        let gate = TestSignal()
        await harness.transport.setAfterSuspendGate(gate)
        let source = PlaybackStartPermitSource()

        let beginning = Task {
            await harness.coordinator.beginPlaybackHold(sourceID: fixture.sourceID, permit: source.permit())
        }
        await waitUntil("Der Abbruch ist ausgesprochen") { await harness.transport.isWaitingAfterSuspend }
        await waitUntil("Die Zeile wartet") {
            (try? await harness.snapshot(fixture.row.id))?.status == .suspended
        }
        source.revoke()
        await gate.open()

        #expect(await beginning.value == false)
        await waitUntil("Die Zeile läuft wieder") {
            (try? await harness.snapshot(fixture.row.id))?.status == .downloading
        }
        let restarted = try await attemptRow(fixture)
        #expect(restarted.currentAttemptID == fixture.attempt)
        #expect(restarted.byteCount == 0, "Ohne Block beginnt der Download bei 0.")
        #expect(await harness.transport.begunWithResume.isEmpty)
        await expectNothingCounted(harness)
    }

    /// **S9e:** Ein ungebundener Erwerber tritt der Pause eines gebundenen bei, dann fällt dessen
    /// Widerruf. Die Pause trägt jetzt die vorbehaltlose Sperre und wird ausgesprochen.
    @Test func anUnconditionalAcquirerJoiningTheBoundPauseGetsTheSuspension() async throws {
        let fixture = try await running()
        let harness = fixture.harness
        defer { harness.transport.finish(); fixture.task.cancel() }
        let gate = TestSignal()
        await harness.transport.setCancelGate(gate)
        let source = PlaybackStartPermitSource()

        let bound = Task {
            await harness.coordinator.beginPlaybackHold(sourceID: fixture.sourceID, permit: source.permit())
        }
        await waitUntil("Die gebundene Pause hängt vor dem Transport") {
            await harness.transport.isWaitingInCancel
        }
        let unbound = Task {
            await harness.coordinator.beginPlaybackHold(sourceID: fixture.sourceID, permit: .unconditional)
        }
        await waitUntil("Der ungebundene Erwerb ist gezählt") {
            await harness.coordinator.playbackHolds.values.reduce(0, +) == 2
        }
        source.revoke()
        await gate.open()

        #expect(await bound.value == false)
        #expect(await unbound.value)
        #expect(await harness.transport.calls.contains(.suspend(fixture.attempt)))
        #expect(await harness.coordinator.playbackHolds.values.reduce(0, +) == 1)
        #expect(await harness.coordinator.conditionalHolds.isEmpty)
        await harness.coordinator.endPlaybackHold(sourceID: fixture.sourceID)
    }

    /// **S9e2:** Ein ungebundener Erwerber rund um die Rücknahme (gelingt, scheitert einmal, scheitert
    /// ganz): In jeder Verschränkung bekommt er `true` nur, wenn der Transfer pausiert ist.
    @Test(arguments: [0, 1, 3])
    func anUnconditionalAcquirerAroundTheWithdrawalOnlyGetsTrueWhileThePausedTransfer(
        failedWrites: Int
    ) async throws {
        let fixture = try await running()
        let harness = fixture.harness
        defer { harness.transport.finish(); fixture.task.cancel() }
        let gate = TestSignal()
        await harness.transport.setCancelGate(gate)
        let source = PlaybackStartPermitSource()

        let bound = Task {
            await harness.coordinator.beginPlaybackHold(sourceID: fixture.sourceID, permit: source.permit())
        }
        await waitUntil("Die gebundene Pause hängt vor dem Transport") {
            await harness.transport.isWaitingInCancel
        }
        source.revoke()
        await harness.registry.failNextApplies(failedWrites)
        await gate.open()
        let unbound = Task {
            await harness.coordinator.beginPlaybackHold(sourceID: fixture.sourceID, permit: .unconditional)
        }

        #expect(await bound.value == false)
        let granted = await unbound.value
        if granted {
            #expect(await harness.transport.calls.contains(.suspend(fixture.attempt)), "`true` ohne Pause.")
        }
        #expect(await harness.coordinator.conditionalHolds.isEmpty)
        if granted { await harness.coordinator.endPlaybackHold(sourceID: fixture.sourceID) }
    }

    /// **S9f:** Der Erwerb gelingt, danach fällt der Widerruf. Die Sperre bleibt vorbehaltlos, bis
    /// `endPlaybackHold` kommt — auch bei einem Durchlauf des Schedulers.
    @Test func aLatchedHoldSurvivesARevokeAndKeepsTheRowWaitingUntilItEnds() async throws {
        let fixture = try await running()
        let harness = fixture.harness
        defer { harness.transport.finish(); fixture.task.cancel() }
        await harness.transport.setResumable(fixture.attempt)
        let source = PlaybackStartPermitSource()

        #expect(await harness.coordinator.beginPlaybackHold(sourceID: fixture.sourceID, permit: source.permit()))
        await waitUntil("Die Zeile wartet") {
            (try? await harness.snapshot(fixture.row.id))?.status == .suspended
        }
        source.revoke()
        await harness.coordinator.schedulePass()

        #expect(await harness.coordinator.isPlaybackHeld(fixture.sourceID))
        #expect(try await attemptRow(fixture).status == .suspended)

        await harness.coordinator.endPlaybackHold(sourceID: fixture.sourceID)
        await waitUntil("Die Zeile läuft wieder") {
            (try? await harness.snapshot(fixture.row.id))?.status == .downloading
        }
        #expect(await harness.transport.begunWithResume == [fixture.attempt])
    }

    /// Bringt eine pausierte Zeile in den Fortsetz-Start, der vor der letzten Sperrprüfung am Tor
    /// des Resolvers hängt.
    private func resumeStartHeldAtTheResolver(_ fixture: Running) async throws -> (gate: TestSignal, ending: Task<Void, Never>) {
        let harness = fixture.harness
        await harness.transport.setResumable(fixture.attempt)
        await harness.coordinator.beginPlaybackHold(sourceID: fixture.sourceID)
        await waitUntil("Die Zeile wartet") {
            (try? await harness.snapshot(fixture.row.id))?.status == .suspended
        }
        let gate = TestSignal()
        await harness.resolver.setGate(gate)
        let calls = await harness.resolver.callCount
        let ending = Task { await harness.coordinator.endPlaybackHold(sourceID: fixture.sourceID) }
        await waitUntil("Der Fortsetz-Start löst die Adresse auf") {
            await harness.resolver.callCount > calls
        }
        return (gate, ending)
    }

    private func expectParkedWithBlock(_ fixture: Running) async throws {
        let harness = fixture.harness
        await waitUntil("Die Zeile ist geparkt") {
            (try? await harness.snapshot(fixture.row.id))?.status == .suspended
        }
        let parked = try await attemptRow(fixture)
        #expect(parked.suspensionReason == .ownPlayback)
        #expect(parked.currentAttemptID == fixture.attempt)
        #expect(await harness.transport.holdsResumeData(fixture.attempt))
        #expect(await harness.transport.discardedResumeData.isEmpty)
    }

    /// **S9g:** Der Fortsetz-Start erreicht die letzte Prüfung, während nur eine gebundene Sperre das
    /// Konto hält. Er wird geparkt — Kennung und Block bleiben —, und nach der Rücknahme der Sperre
    /// setzt er mit dem Block fort.
    @Test func aStartRefusedByOnlyConditionalHoldsParksTheResumeInsteadOfDroppingIt() async throws {
        let fixture = try await running()
        let harness = fixture.harness
        defer { harness.transport.finish(); fixture.task.cancel() }
        let (gate, ending) = try await resumeStartHeldAtTheResolver(fixture)
        let source = PlaybackStartPermitSource()
        let injected = await harness.coordinator.injectConditionalHold(
            sourceID: fixture.sourceID, account: fixture.sourceID.uuidString, permit: source.permit()
        )

        await gate.open()
        await ending.value
        try await expectParkedWithBlock(fixture)

        await harness.coordinator.removeInjectedConditionalHold(id: injected, sourceID: fixture.sourceID)
        await waitUntil("Die Zeile setzt mit dem Block fort") {
            (try? await harness.snapshot(fixture.row.id))?.status == .downloading
        }
        #expect(try await attemptRow(fixture).currentAttemptID == fixture.attempt)
        #expect(await harness.transport.begunWithResume == [fixture.attempt])
    }

    /// **S9g2:** Dasselbe mit bereits widerrufener Freigabe: Entschieden wird am Zustand, nicht an
    /// der Gültigkeit.
    @Test func theParkingDoesNotDependOnTheValidityOfThePermit() async throws {
        let fixture = try await running()
        let harness = fixture.harness
        defer { harness.transport.finish(); fixture.task.cancel() }
        let (gate, ending) = try await resumeStartHeldAtTheResolver(fixture)
        let source = PlaybackStartPermitSource()
        let injected = await harness.coordinator.injectConditionalHold(
            sourceID: fixture.sourceID, account: fixture.sourceID.uuidString, permit: source.permit()
        )
        source.revoke()

        await gate.open()
        await ending.value
        try await expectParkedWithBlock(fixture)

        await harness.coordinator.removeInjectedConditionalHold(id: injected, sourceID: fixture.sourceID)
        await waitUntil("Die Zeile setzt mit dem Block fort") {
            (try? await harness.snapshot(fixture.row.id))?.status == .downloading
        }
        #expect(await harness.transport.begunWithResume == [fixture.attempt])
    }

    /// Bringt eine Zeile in den Zustand „Park-Speichern gescheitert“: `preparing`, Kennung K, Block im Transport,
    /// Merker gesetzt, der Lauf beendet. Gibt die eingespritzte Sperre zurück (der Aufrufer nimmt sie zurück).
    private func failedParkState(_ fixture: Running) async throws -> UUID {
        let harness = fixture.harness
        let (gate, ending) = try await resumeStartHeldAtTheResolver(fixture)
        let source = PlaybackStartPermitSource()
        let injected = await harness.coordinator.injectConditionalHold(
            sourceID: fixture.sourceID, account: fixture.sourceID.uuidString, permit: source.permit()
        )
        source.revoke()
        await harness.registry.failNextApplies(3)
        await gate.open()
        await ending.value
        await sessionlessDrain()
        return injected
    }

    /// **S9h:** Scheitert das Speichern des Park-Übergangs, bleiben Kennung K, Stand und
    /// Block erhalten (kein Verwerfen, kein Abbruch); der Merker steht. Der Wiederabgleich führt die Zeile mit K
    /// nach `suspended`, der Claim setzt mit dem Block fort: gleiche Kennung, `begunWithResume == [K]`.
    @Test func aFailedParkWriteResumesWithTheSameAttemptAndTheBlockAfterReconcile() async throws {
        let fixture = try await running()
        let harness = fixture.harness
        defer { harness.transport.finish(); fixture.task.cancel() }
        let injected = try await failedParkState(fixture)

        let row = try await attemptRow(fixture)
        #expect(row.currentAttemptID == fixture.attempt, "Die Kennung bleibt.")
        #expect(row.status == .preparing, "Der Park-Übergang ist nicht gespeichert; die Zeile bleibt auflösbar.")
        #expect(await harness.transport.discardedResumeData.isEmpty, "Der Block bleibt erhalten.")
        #expect(await harness.transport.holdsResumeData(fixture.attempt))
        #expect(await harness.transport.cancelledAttempts.isEmpty)
        #expect(await harness.coordinator.unsavedParks == [fixture.attempt])

        await harness.coordinator.removeInjectedConditionalHold(id: injected, sourceID: fixture.sourceID)
        let rerun = Task { await harness.coordinator.run() }
        defer { rerun.cancel() }
        await waitUntil("Die Zeile läuft wieder") {
            (try? await harness.snapshot(fixture.row.id))?.status == .downloading
        }
        let resumed = try await attemptRow(fixture)
        #expect(resumed.currentAttemptID == fixture.attempt, "Dieselbe Kennung.")
        #expect(await harness.transport.begunWithResume == [fixture.attempt], "Der Block wurde verbraucht.")
        #expect(await harness.transport.discardedResumeData.isEmpty)
        #expect(await harness.coordinator.unsavedParks.isEmpty, "Der Merker endet nach dem Abgleich.")
    }

    /// **S9h2:** Bricht die Nutzerin vor der Wiederaufnahme ab, sind Block und Merker weg, und es entsteht kein
    /// Auftrag.
    @Test func aUserCancelBeforeTheReconcileDropsTheBlockAndTheMarker() async throws {
        let fixture = try await running()
        let harness = fixture.harness
        defer { harness.transport.finish(); fixture.task.cancel() }
        let injected = try await failedParkState(fixture)
        let begunBefore = await harness.transport.begunAttempts

        #expect(await harness.coordinator.cancel(id: fixture.row.id) == .done)
        await harness.coordinator.removeInjectedConditionalHold(id: injected, sourceID: fixture.sourceID)
        let rerun = Task { await harness.coordinator.run() }
        defer { rerun.cancel() }
        await waitUntil("Die Zeile ist abgebrochen") {
            (try? await harness.snapshot(fixture.row.id))?.status == .cancelled
        }

        #expect(await harness.coordinator.unsavedParks.isEmpty, "Der Merker ist weg.")
        #expect(await harness.transport.holdsResumeData(fixture.attempt) == false, "Der Block ist weg.")
        #expect(await harness.transport.begunAttempts == begunBefore, "Es entsteht kein Auftrag.")
        #expect(await harness.transport.begunWithResume.isEmpty)
    }

    /// **S9h3:** Scheitert das Speichern im Abgleich erneut, bleibt der Merker, und nichts wird verworfen. Ein
    /// späterer Lauf löst ihn ein.
    @Test func aFailingReconcileWriteKeepsTheMarkerAndNeverDiscards() async throws {
        let fixture = try await running()
        let harness = fixture.harness
        defer { harness.transport.finish(); fixture.task.cancel() }
        let injected = try await failedParkState(fixture)
        await harness.coordinator.removeInjectedConditionalHold(id: injected, sourceID: fixture.sourceID)

        // Der Abgleich schreibt ohne Wiederholung: Ein Fehlschlag genügt.
        await harness.registry.failNextApplies(1)
        let failing = Task { await harness.coordinator.run() }
        await failing.value

        #expect(await harness.coordinator.unsavedParks == [fixture.attempt], "Der Merker bleibt.")
        #expect(await harness.transport.discardedResumeData.isEmpty)
        #expect(await harness.transport.holdsResumeData(fixture.attempt))
        #expect(try await attemptRow(fixture).currentAttemptID == fixture.attempt)

        let rerun = Task { await harness.coordinator.run() }
        defer { rerun.cancel() }
        await waitUntil("Die Zeile läuft mit dem Block") {
            (try? await harness.snapshot(fixture.row.id))?.status == .downloading
        }
        #expect(await harness.transport.begunWithResume == [fixture.attempt])
    }

    private func sessionlessDrain() async {
        for _ in 0..<200 { await Task.yield() }
    }
}
