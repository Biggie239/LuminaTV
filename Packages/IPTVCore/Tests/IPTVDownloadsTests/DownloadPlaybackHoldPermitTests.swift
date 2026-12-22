import Foundation
import Testing
import IPTVModels
@testable import IPTVSync
@testable import IPTVDownloads

/// Die Wiedergabe-Sperre unter einer widerrufbaren Startfreigabe (B-907 PR 3b): Zähler, Stapel und
/// Einrasten entstehen atomar unter `performIfValid`.
///
/// **Namensliste dieser Datei:**
/// 1. `aRevokedPermitAtTheLimitLookupLeavesNoCountStackOrSuspension` (T9)
/// 2. `aRevokedPermitWithoutALimitLeavesNoStackEntry` (T9, Grenze nicht 1)
/// 3. `aValidBoundHoldCountsPausesAndThenLatches`
/// 4. `aPermitRevokedDuringThePauseTakesTheWholeHoldBack`
/// 5. `anUnconditionalHoldNeverWritesTheSideTable`
/// 6. `theAssessmentCountsOnlyUnconditionalHolds` (S8-Auskunft)
/// 7. `aTransferAwaitingTheCancellationOfAConditionalHoldStillCountsAsRunning` (S8-Auskunft)
/// 8. `aRevokedAcquisitionRemovesItsOwnStackSlotEvenAfterTheLimitChanged`
/// 9. `aFailedPauseOfABoundAcquisitionRemovesItsOwnStackSlot`
/// 10. `aRevokedAcquisitionRemovesOnlyItsOwnSlotWhenTheAccountReturnsOnLaterSlots`
/// 11. `theAnonymousEndSkipsSlotsOfPendingBoundAcquisitions`
/// 12. `aStaleRowReadStillReportsTheTransferAfterTheHoldWasRevoked`
extension DownloadPlaybackHoldTests {

    /// **T9:** Der Widerruf fällt in die Grenzauskunft — vor dem Zählercommit. Nichts wird gezählt,
    /// nichts gestapelt, nichts pausiert.
    @Test func aRevokedPermitAtTheLimitLookupLeavesNoCountStackOrSuspension() async throws {
        let fixture = try await running()
        let harness = fixture.harness
        defer { harness.transport.finish(); fixture.task.cancel() }
        let gate = TestSignal()
        await harness.limits.setGate(gate)
        let source = PlaybackStartPermitSource()

        let beginning = Task {
            await harness.coordinator.beginPlaybackHold(sourceID: fixture.sourceID, permit: source.permit())
        }
        await waitUntil("Die Grenzauskunft hängt am Tor") { await harness.limits.isWaitingAtGate }
        source.revoke()
        await gate.open()
        await harness.limits.setGate(nil)

        #expect(await beginning.value == false)
        #expect(await harness.coordinator.playbackHolds.isEmpty)
        #expect(await harness.coordinator.holdAccountStacks.isEmpty)
        #expect(await harness.coordinator.conditionalHolds.isEmpty)
        #expect(await harness.transport.calls.contains(.suspend(fixture.attempt)) == false)
        #expect(try await harness.snapshot(fixture.row.id)?.status == .downloading)
    }

    /// Ohne Grenze 1 entsteht nur ein Stapel-Eintrag — auch der nur unter gültiger Freigabe.
    @Test func aRevokedPermitWithoutALimitLeavesNoStackEntry() async throws {
        let harness = try DownloadHarness()
        let sourceID = UUID()
        await harness.limits.set(.unknown, for: sourceID)
        let revoked = PlaybackStartPermitSource()
        revoked.revoke()
        let valid = PlaybackStartPermitSource()

        #expect(await harness.coordinator.beginPlaybackHold(sourceID: sourceID, permit: revoked.permit()) == false)
        #expect(await harness.coordinator.holdAccountStacks.isEmpty)

        #expect(await harness.coordinator.beginPlaybackHold(sourceID: sourceID, permit: valid.permit()))
        #expect(await harness.coordinator.holdAccountStacks[sourceID]?.count == 1)
        #expect(await harness.coordinator.playbackHolds.isEmpty)
    }

    @Test func aValidBoundHoldCountsPausesAndThenLatches() async throws {
        let fixture = try await running()
        let harness = fixture.harness
        defer { harness.transport.finish(); fixture.task.cancel() }
        let source = PlaybackStartPermitSource()

        let granted = await harness.coordinator.beginPlaybackHold(
            sourceID: fixture.sourceID, permit: source.permit()
        )

        #expect(granted)
        #expect(await harness.coordinator.conditionalHolds.isEmpty, "Eingerastet: kein bedingter Eintrag mehr.")
        #expect(await harness.coordinator.isPlaybackHeld(fixture.sourceID))
        #expect(await harness.transport.calls.contains(.suspend(fixture.attempt)))

        // Eingerastet ist die Sperre vorbehaltlos: Ein späterer Widerruf ändert nichts.
        source.revoke()
        #expect(await harness.coordinator.isPlaybackHeld(fixture.sourceID))
        await harness.coordinator.endPlaybackHold(sourceID: fixture.sourceID)
        #expect(await harness.coordinator.isPlaybackHeld(fixture.sourceID) == false)
    }

    /// Der Widerruf fällt in die Pause: Die Sperre rastet nicht ein, Zähler und Stapel sind danach
    /// vollständig zurückgenommen, die Antwort ist `false`.
    @Test func aPermitRevokedDuringThePauseTakesTheWholeHoldBack() async throws {
        let fixture = try await running()
        let harness = fixture.harness
        defer { harness.transport.finish(); fixture.task.cancel() }
        let gate = TestSignal()
        await harness.transport.setCancelGate(gate)
        let source = PlaybackStartPermitSource()

        let beginning = Task {
            await harness.coordinator.beginPlaybackHold(sourceID: fixture.sourceID, permit: source.permit())
        }
        await waitUntil("Die Pause hängt vor dem Transport") { await harness.transport.isWaitingInCancel }
        source.revoke()
        await gate.open()

        #expect(await beginning.value == false)
        #expect(await harness.coordinator.playbackHolds.isEmpty)
        #expect(await harness.coordinator.holdAccountStacks.isEmpty)
        #expect(await harness.coordinator.conditionalHolds.isEmpty)
        #expect(await harness.coordinator.inFlightPauses.isEmpty)
    }

    @Test func anUnconditionalHoldNeverWritesTheSideTable() async throws {
        let fixture = try await running()
        let harness = fixture.harness
        defer { harness.transport.finish(); fixture.task.cancel() }
        let gate = TestSignal()
        await harness.transport.setCancelGate(gate)

        let beginning = Task {
            await harness.coordinator.beginPlaybackHold(sourceID: fixture.sourceID, permit: .unconditional)
        }
        await waitUntil("Die Pause hängt vor dem Transport") { await harness.transport.isWaitingInCancel }
        #expect(await harness.coordinator.conditionalHolds.isEmpty)
        #expect(await harness.coordinator.playbackHolds.values.reduce(0, +) == 1)
        await gate.open()

        #expect(await beginning.value)
        #expect(await harness.coordinator.conditionalHolds.isEmpty)
    }

    /// **S8-Auskunft:** Eine gebundene, noch nicht eingerastete Sperre zählt in der Auskunft vor
    /// dem Start nicht. Der laufende Transfer bleibt sichtbar; nach dem Einrasten zählt die Sperre.
    @Test func theAssessmentCountsOnlyUnconditionalHolds() async throws {
        let fixture = try await running()
        let harness = fixture.harness
        defer { harness.transport.finish(); fixture.task.cancel() }
        let source = PlaybackStartPermitSource()
        let injected = await harness.coordinator.injectConditionalHold(
            sourceID: fixture.sourceID, account: fixture.sourceID.uuidString, permit: source.permit()
        )

        let before = await harness.coordinator.playbackStartAssessment(sourceID: fixture.sourceID)
        #expect(before.ownHoldCount == 0)
        #expect(before.transfer != nil, "Der laufende Transfer bleibt sichtbar.")

        await harness.coordinator.latchInjectedConditionalHold(id: injected)
        let after = await harness.coordinator.playbackStartAssessment(sourceID: fixture.sourceID)
        #expect(after.ownHoldCount == 1)
        await harness.coordinator.endPlaybackHold(sourceID: fixture.sourceID)
    }

    /// **S8-Auskunft:** Hält die Pause einer gebundenen Sperre vor dem Abbruch, steht die
    /// Zeile in `preempting`. Der Transfer läuft noch: Die Auskunft meldet ihn (Prozent, fortsetzbar), und die
    /// Rückfrage vor der Pause bleibt. Nach dem Widerruf führt die Rücknahme die Zeile nach `downloading`.
    @Test func aTransferAwaitingTheCancellationOfAConditionalHoldStillCountsAsRunning() async throws {
        let fixture = try await running()
        let harness = fixture.harness
        defer { harness.transport.finish(); fixture.task.cancel() }
        let gate = TestSignal()
        await harness.transport.setCancelGate(gate)
        let source = PlaybackStartPermitSource()
        let beginning = Task {
            await harness.coordinator.beginPlaybackHold(sourceID: fixture.sourceID, permit: source.permit())
        }
        await waitUntil("Die Pause hängt vor dem Abbruch") { await harness.transport.isWaitingInCancel }
        #expect(try await harness.snapshot(fixture.row.id)?.status == .preempting)

        let assessment = await harness.coordinator.playbackStartAssessment(sourceID: fixture.sourceID)

        #expect(assessment.ownHoldCount == 0)
        let transfer = try #require(assessment.transfer, "Der Transfer läuft noch: Die Rückfrage bleibt.")
        #expect(transfer.percent == 10)

        source.revoke()
        await gate.open()
        #expect(await beginning.value == false)
        #expect(try await harness.snapshot(fixture.row.id)?.status == .downloading)
    }

    /// Der Widerruf eines gebundenen Erwerbs nimmt gezielt dessen eigenen Stapelplatz zurück —
    /// auch wenn inzwischen die Grenze wechselte und ein neuerer Erwerb einen leeren Eintrag darüberlegte.
    @Test func aRevokedAcquisitionRemovesItsOwnStackSlotEvenAfterTheLimitChanged() async throws {
        let fixture = try await running()
        let harness = fixture.harness
        defer { harness.transport.finish(); fixture.task.cancel() }
        let account = fixture.sourceID.uuidString
        let gate = TestSignal()
        await harness.transport.setCancelGate(gate)
        let source = PlaybackStartPermitSource()
        let beginning = Task {
            await harness.coordinator.beginPlaybackHold(sourceID: fixture.sourceID, permit: source.permit())
        }
        await waitUntil("Die Pause hängt vor dem Abbruch") { await harness.transport.isWaitingInCancel }

        await harness.limits.set(.multiple, for: fixture.sourceID)
        #expect(await harness.coordinator.beginPlaybackHold(sourceID: fixture.sourceID, permit: .unconditional))
        #expect(await harness.coordinator.holdAccountStacks[fixture.sourceID]?.map(\.account) == [account, nil])

        source.revoke()
        await gate.open()
        #expect(await beginning.value == false)

        #expect(await harness.coordinator.holdAccountStacks[fixture.sourceID]?.map(\.account) == [nil], "Bs Eintrag bleibt.")
        #expect(await harness.coordinator.playbackHolds.isEmpty, "As Zähler ist abgebaut.")
        #expect(await harness.coordinator.conditionalHolds.isEmpty)
        await harness.limits.set(.single(account: account), for: fixture.sourceID)
        #expect(await harness.coordinator.playbackStartAssessment(sourceID: fixture.sourceID).ownHoldCount == 0)
    }

    /// Auch das gescheiterte `pauseTransfers` eines gebundenen Erwerbs nimmt seinen eigenen
    /// Platz samt Zähler und Nebentabelle vollständig zurück.
    @Test func aFailedPauseOfABoundAcquisitionRemovesItsOwnStackSlot() async throws {
        let fixture = try await running()
        let harness = fixture.harness
        defer { harness.transport.finish(); fixture.task.cancel() }
        await harness.registry.failNextAllReads(1)

        let granted = await harness.coordinator.beginPlaybackHold(
            sourceID: fixture.sourceID, permit: PlaybackStartPermitSource().permit()
        )

        #expect(granted == false)
        #expect(await harness.coordinator.holdAccountStacks.isEmpty)
        #expect(await harness.coordinator.playbackHolds.isEmpty)
        #expect(await harness.coordinator.conditionalHolds.isEmpty)
    }

    /// **Ablauf:** A bindet Konto K und wartet am Abbruchtor; die Grenze wechselt
    /// auf mehrere Verbindungen, B bucht einen leeren Platz; die Grenze kehrt zu K zurück, C bucht ebenfalls K.
    /// Der Widerruf von A entfernt genau As Platz: `[nil(B), K(C)]`. C endet vor B: Zähler null, nur Bs leerer
    /// Platz bleibt.
    @Test func aRevokedAcquisitionRemovesOnlyItsOwnSlotWhenTheAccountReturnsOnLaterSlots() async throws {
        let fixture = try await running()
        let harness = fixture.harness
        defer { harness.transport.finish(); fixture.task.cancel() }
        let account = fixture.sourceID.uuidString
        let gate = TestSignal()
        await harness.transport.setCancelGate(gate)
        let source = PlaybackStartPermitSource()
        let acquiringA = Task {
            await harness.coordinator.beginPlaybackHold(sourceID: fixture.sourceID, permit: source.permit())
        }
        await waitUntil("Die Pause hängt vor dem Abbruch") { await harness.transport.isWaitingInCancel }

        await harness.limits.set(.multiple, for: fixture.sourceID)
        #expect(await harness.coordinator.beginPlaybackHold(sourceID: fixture.sourceID, permit: .unconditional))
        await harness.limits.set(.single(account: account), for: fixture.sourceID)
        let acquiringC = Task {
            await harness.coordinator.beginPlaybackHold(sourceID: fixture.sourceID, permit: .unconditional)
        }
        await waitUntil("C ist gezählt") { await harness.coordinator.playbackHolds[account] == 2 }

        source.revoke()
        await gate.open()
        #expect(await acquiringA.value == false)
        #expect(await acquiringC.value)
        #expect(await harness.coordinator.holdAccountStacks[fixture.sourceID]?.map(\.account) == [nil, account])
        #expect(await harness.coordinator.playbackHolds[account] == 1, "Nur Cs Zähler bleibt.")

        await harness.coordinator.endPlaybackHold(sourceID: fixture.sourceID)
        #expect(await harness.coordinator.playbackHolds.isEmpty, "C endet vor B: Der Zähler ist null.")
        #expect(await harness.coordinator.holdAccountStacks[fixture.sourceID]?.map(\.account) == [nil])
        await harness.coordinator.endPlaybackHold(sourceID: fixture.sourceID)
        #expect(await harness.coordinator.holdAccountStacks.isEmpty)
    }

    /// **überlappende Freigabe:** Das anonyme Ende überspringt Plätze gebundener, noch nicht
    /// eingerasteter Erwerbe und nimmt den obersten vorbehaltlosen.
    @Test func theAnonymousEndSkipsSlotsOfPendingBoundAcquisitions() async throws {
        let fixture = try await running()
        let harness = fixture.harness
        defer { harness.transport.finish(); fixture.task.cancel() }
        let account = fixture.sourceID.uuidString
        await harness.coordinator.beginPlaybackHold(sourceID: fixture.sourceID)
        let source = PlaybackStartPermitSource()
        let injected = await harness.coordinator.injectConditionalHold(
            sourceID: fixture.sourceID, account: account, permit: source.permit()
        )

        await harness.coordinator.endPlaybackHold(sourceID: fixture.sourceID)

        let stack = await harness.coordinator.holdAccountStacks[fixture.sourceID]
        #expect(stack?.map(\.id) == [injected], "Der Platz des gebundenen Erwerbs bleibt.")
        #expect(await harness.coordinator.playbackHolds[account] == 1)

        await harness.coordinator.removeInjectedConditionalHold(id: injected, sourceID: fixture.sourceID)
        #expect(await harness.coordinator.playbackHolds.isEmpty)
    }

    /// B liest die Zeile als `preempting`, wartet am letzten Wartepunkt; A wird widerrufen, die
    /// Zeile geht zurück nach `downloading`, der bedingte Eintrag verschwindet. B meldet den Transfer trotzdem.
    @Test func aStaleRowReadStillReportsTheTransferAfterTheHoldWasRevoked() async throws {
        let fixture = try await running()
        let harness = fixture.harness
        defer { harness.transport.finish(); fixture.task.cancel() }
        let cancelGate = TestSignal()
        await harness.transport.setCancelGate(cancelGate)
        let source = PlaybackStartPermitSource()
        let acquiringA = Task {
            await harness.coordinator.beginPlaybackHold(sourceID: fixture.sourceID, permit: source.permit())
        }
        await waitUntil("Die Pause hängt vor dem Abbruch") { await harness.transport.isWaitingInCancel }
        #expect(try await harness.snapshot(fixture.row.id)?.status == .preempting)

        // Der zweite Aufruf der Auskunft (nach dem Lesen der Zeile) hält am Tor.
        let limitGate = TestSignal()
        await harness.limits.armGate(limitGate, onCall: 2)
        let asking = Task { await harness.coordinator.playbackStartAssessment(sourceID: fixture.sourceID) }
        await waitUntil("Bs Auskunft hält nach dem Lesen der Zeile") { await harness.limits.isWaitingAtGate }

        source.revoke()
        await cancelGate.open()
        #expect(await acquiringA.value == false)
        #expect(try await harness.snapshot(fixture.row.id)?.status == .downloading)
        #expect(await harness.coordinator.conditionalHolds.isEmpty)

        await limitGate.open()
        let assessment = await asking.value
        #expect(assessment.ownHoldCount == 0)
        #expect(assessment.transfer != nil, "Der Download läuft: Die Rückfrage bleibt.")
    }
}
