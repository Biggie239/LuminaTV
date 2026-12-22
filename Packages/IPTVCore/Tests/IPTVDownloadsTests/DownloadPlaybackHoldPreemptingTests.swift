import Foundation
import Testing
import IPTVModels
@testable import IPTVSync
@testable import IPTVDownloads

/// B-968: Eine Zeile in `preempting` gilt nur dann als „schon angehalten“, wenn für diesen
/// Versuch tatsächlich ein Abbruch am Transport ausgesprochen wurde.
///
/// **Namensliste dieser Datei:**
/// 1. `aLaterAcquirerSuspendsTheTransferAfterAnUnsavedWithdrawal`
/// 2. `aLaterAcquirerStillSuspendsWhileRegistryWritesKeepFailing`
/// 3. `aLaterBoundAcquirerRevokedHealsTheStuckPreemptingRow`
/// 4. `assessmentStillReportsTransferAfterUnsavedWithdrawal`
/// 5. `anUnspokenForeignPreemptingRowIsNotTreatedAsAlreadyPaused`
/// 6. `aPreemptingRowRejectedDuringApplyWithoutSpokenCancellationReturnsFalse`
/// 7. `aResumedAttemptWithTheSameIDIsSuspendedAgain`
/// 8. `aLateTransportResponseCannotMarkAResumedRunAsCancelled`
/// 9. `assessmentReportsForeignPreemptingUntilCancellationIsSpoken`
extension DownloadPlaybackHoldTests {

    /// Bringt die laufende Zeile durch eine widerrufene gebundene Pause mit gescheiterter Rücknahme
    /// in den Zustand `preempting(.ownPlayback)` — ohne dass ein Abbruch ausgesprochen wurde.
    private func leaveInPreemptingAfterUnsavedWithdrawal(
        _ fixture: Running, failedWrites: Int = 3
    ) async throws {
        let harness = fixture.harness
        let gate = TestSignal()
        await harness.transport.setCancelGate(gate)
        let source = PlaybackStartPermitSource()

        let bound = Task {
            await harness.coordinator.beginPlaybackHold(
                sourceID: fixture.sourceID, permit: source.permit()
            )
        }
        await waitUntil("Die gebundene Pause hängt vor dem Transport") {
            await harness.transport.isWaitingInCancel
        }
        source.revoke()
        await harness.registry.failNextApplies(failedWrites)
        await gate.open()

        #expect(await bound.value == false)
        #expect(try await harness.snapshot(fixture.row.id)?.status == .preempting)
        #expect(
            await harness.transport.calls.contains(.suspend(fixture.attempt)) == false,
            "Die widerrufene Pause darf keinen Abbruch ausgesprochen haben."
        )
        #expect(await harness.coordinator.playbackHolds.isEmpty)
        #expect(await harness.coordinator.conditionalHolds.isEmpty)
    }

    /// **B968-1:** Nach gescheiterter Rücknahme bleibt die Zeile in `preempting`, der Transfer
    /// läuft weiter. Ein späterer Erwerber darf nicht `true` ohne Abbruch melden, sondern muss
    /// den laufenden Transfer anhalten.
    @Test(.timeLimit(.minutes(1)))
    func aLaterAcquirerSuspendsTheTransferAfterAnUnsavedWithdrawal() async throws {
        let fixture = try await running()
        let harness = fixture.harness
        defer { harness.transport.finish(); fixture.task.cancel() }
        try await leaveInPreemptingAfterUnsavedWithdrawal(fixture)

        let granted = await harness.coordinator.beginPlaybackHold(
            sourceID: fixture.sourceID, permit: .unconditional
        )

        #expect(granted)
        #expect(
            await harness.transport.calls.contains(.suspend(fixture.attempt)),
            "Ohne Abbruch am Transport öffnete der Player eine zweite Verbindung."
        )
        await waitUntil("Zeile landet in suspended(.ownPlayback)") {
            (try? await harness.snapshot(fixture.row.id))?.status == .suspended
        }
        #expect(try await harness.snapshot(fixture.row.id)?.suspensionReason == .ownPlayback)
        await harness.coordinator.endPlaybackHold(sourceID: fixture.sourceID)
    }

    /// **B968-2:** Auch wenn die Registry weiter Schreibfehler wirft, steht `.suspensionRequested`
    /// bereits dauerhaft an der Zeile: Der spätere Erwerber spricht den Abbruch direkt aus.
    @Test(.timeLimit(.minutes(1)))
    func aLaterAcquirerStillSuspendsWhileRegistryWritesKeepFailing() async throws {
        let fixture = try await running()
        let harness = fixture.harness
        defer { harness.transport.finish(); fixture.task.cancel() }
        try await leaveInPreemptingAfterUnsavedWithdrawal(fixture, failedWrites: 6)

        let granted = await harness.coordinator.beginPlaybackHold(
            sourceID: fixture.sourceID, permit: .unconditional
        )

        #expect(granted)
        #expect(
            await harness.transport.calls.contains(.suspend(fixture.attempt)),
            "Trotz anhaltender Schreibfehler muss der laufende Transfer angehalten werden."
        )
        await harness.coordinator.endPlaybackHold(sourceID: fixture.sourceID)
    }

    /// **B968-3:** Wird ein späterer gebundener Erwerber ebenfalls vor dem Abbruch widerrufen und
    /// die Registry ist wieder beschreibbar, heilt seine Rücknahme die steckengebliebene Zeile
    /// zurück nach `downloading`.
    @Test(.timeLimit(.minutes(1)))
    func aLaterBoundAcquirerRevokedHealsTheStuckPreemptingRow() async throws {
        let fixture = try await running()
        let harness = fixture.harness
        defer { harness.transport.finish(); fixture.task.cancel() }
        try await leaveInPreemptingAfterUnsavedWithdrawal(fixture)

        let gate = TestSignal()
        await harness.transport.setCancelGate(gate)
        let source = PlaybackStartPermitSource()
        let second = Task {
            await harness.coordinator.beginPlaybackHold(
                sourceID: fixture.sourceID, permit: source.permit()
            )
        }
        await waitUntil("Der zweite gebundene Erwerber hängt vor dem Transport") {
            await harness.transport.isWaitingInCancel
        }
        source.revoke()
        await gate.open()

        #expect(await second.value == false)
        #expect(try await harness.snapshot(fixture.row.id)?.status == .downloading)
        #expect(await harness.transport.calls.contains(.suspend(fixture.attempt)) == false)
    }

    /// **B968-4:** Solange die Zeile nach gescheiterter Rücknahme weiterläuft, meldet die
    /// Auskunft vor dem Wiedergabestart den laufenden Transfer weiterhin.
    @Test(.timeLimit(.minutes(1)))
    func assessmentStillReportsTransferAfterUnsavedWithdrawal() async throws {
        let fixture = try await running()
        let harness = fixture.harness
        defer { harness.transport.finish(); fixture.task.cancel() }
        try await leaveInPreemptingAfterUnsavedWithdrawal(fixture)

        let assessment = await harness.coordinator.playbackStartAssessment(
            sourceID: fixture.sourceID
        )

        #expect(assessment.ownHoldCount == 0)
        #expect(assessment.transfer != nil, "Der laufende Transfer bleibt für die Rückfrage sichtbar.")
    }

    /// **B968-5:** Steht die Zeile aus einem fremden Grund (etwa Netzverdrängung oder Wache) in
    /// `preempting`, ohne dass ein Abbruch ausgesprochen wurde, darf `beginPlaybackHold` weder
    /// `true` ohne Abbruch melden noch in den fremden Ablauf eingreifen — es liefert `false`.
    @Test(.timeLimit(.minutes(1)))
    func anUnspokenForeignPreemptingRowIsNotTreatedAsAlreadyPaused() async throws {
        let fixture = try await running()
        let harness = fixture.harness
        defer { harness.transport.finish(); fixture.task.cancel() }
        _ = try await harness.registry.apply(
            .preemptionRequested(attemptID: fixture.attempt), to: fixture.row.id
        )
        #expect(try await harness.snapshot(fixture.row.id)?.status == .preempting)

        let granted = await harness.coordinator.beginPlaybackHold(
            sourceID: fixture.sourceID, permit: .unconditional
        )

        #expect(granted == false, "Ohne ausgesprochenen Abbruch darf die Pause nicht `true` melden.")
        #expect(await harness.transport.calls.contains(.suspend(fixture.attempt)) == false)
        #expect(await harness.coordinator.playbackHolds.isEmpty)
    }

    /// **B968-6:** Kippt die Zeile zwischen Ablesung (`downloading`) und `.suspensionRequested`
    /// in ein fremdes `preempting` ohne ausgesprochenen Abbruch, weist die Registry den Übergang
    /// ab — `suspendForAccountBlock` darf das nicht als „schon angehalten“ (`true`) werten.
    @Test(.timeLimit(.minutes(1)))
    func aPreemptingRowRejectedDuringApplyWithoutSpokenCancellationReturnsFalse() async throws {
        let fixture = try await running()
        let harness = fixture.harness
        defer { harness.transport.finish(); fixture.task.cancel() }
        let probe = RegistryReadProbe()
        await harness.registry.setAfterAllReadHook { await probe.onRead() }
        let gate = TestSignal()
        await probe.arm(gate)

        let acquiring = Task {
            await harness.coordinator.beginPlaybackHold(
                sourceID: fixture.sourceID, permit: .unconditional
            )
        }
        await waitUntil("Die Pause steht nach dem Lesen von `downloading`") {
            await probe.isWaiting
        }
        _ = try await harness.registry.apply(
            .preemptionRequested(attemptID: fixture.attempt), to: fixture.row.id
        )
        await gate.open()

        #expect(
            await acquiring.value == false,
            "Abgewiesenes `.suspensionRequested` auf unausgesprochenem `preempting` ist kein `true`."
        )
        #expect(await harness.transport.calls.contains(.suspend(fixture.attempt)) == false)
        #expect(await harness.coordinator.playbackHolds.isEmpty)
    }

    /// **B968-7:** Wird ein pausierter Versuch nach Ende der Sperre mit derselben Versuchskennung
    /// fortgesetzt, darf kein alter Abbruch-Vermerk aus dem ersten Lauf übrig sein.
    @Test(.timeLimit(.minutes(1)))
    func aResumedAttemptWithTheSameIDIsSuspendedAgain() async throws {
        let fixture = try await running()
        let harness = fixture.harness
        defer { harness.transport.finish(); fixture.task.cancel() }
        await harness.transport.setResumable(fixture.attempt)

        #expect(await harness.coordinator.beginPlaybackHold(sourceID: fixture.sourceID))
        await waitUntil("Erste Pause angekommen") {
            (try? await harness.snapshot(fixture.row.id))?.status == .suspended
        }
        await harness.coordinator.endPlaybackHold(sourceID: fixture.sourceID)
        await waitUntil("Versuch mit derselben Kennung wieder aktiv") {
            (try? await harness.snapshot(fixture.row.id))?.status == .downloading
        }
        #expect(await harness.transport.begunWithResume == [fixture.attempt])

        let suspendCountBefore = await harness.transport.calls.filter {
            $0 == .suspend(fixture.attempt)
        }.count
        #expect(await harness.coordinator.beginPlaybackHold(sourceID: fixture.sourceID))
        let suspendCountAfter = await harness.transport.calls.filter {
            $0 == .suspend(fixture.attempt)
        }.count
        #expect(suspendCountAfter == suspendCountBefore + 1)
        await harness.coordinator.endPlaybackHold(sourceID: fixture.sourceID)
    }

    /// **B968-8:** Hält eine durch Fremdbelegung ausgelöste Zurückstellung
    /// ihre Transportantwort zurück, während ihr terminales Ereignis bereits verarbeitet, die
    /// Fremdbelegung beendet und der Auftrag mit **derselben `attemptID`** fortgesetzt wird, darf
    /// die echte verspätete Rückkehr des ersten Transportaufrufs den neuen Lauf nicht als
    /// abgebrochen markieren.
    @Test(.timeLimit(.minutes(1)))
    func aLateTransportResponseCannotMarkAResumedRunAsCancelled() async throws {
        let fixture = try await running()
        let harness = fixture.harness
        defer { harness.transport.finish(); fixture.task.cancel() }
        await harness.transport.setResumable(fixture.attempt)
        let firstRunID = try #require(await harness.coordinator.activeAttempt?.runID)
        let account = fixture.sourceID.uuidString
        let now = Date()

        // Erster Lauf: Fremdbelegung löst `transport.suspend` aus; der Transport liefert
        // `.taskSuspended`, hält aber seine Rückkehr am `afterSuspendGate` fest.
        let afterSuspendGate = TestSignal()
        await harness.transport.setAfterSuspendGate(afterSuspendGate)
        let occupant = RemoteAccountOccupant(
            account: account, kind: .playback, deviceID: "apple-tv", deviceName: "Apple TV",
            startedAt: now, expiresAt: now.addingTimeInterval(60)
        )
        let firstRemote = Task {
            await harness.coordinator.remoteOccupancyChanged(
                RemoteOccupancySnapshot(
                    ownDeviceID: "iphone", occupants: [occupant], observedAt: now, revision: 1
                )
            )
        }
        await waitUntil("Erster Lauf wartet nach dem Transport-Abbruch") {
            await harness.transport.isWaitingAfterSuspend
        }
        await waitUntil("Erster Lauf ist in suspended angekommen") {
            (try? await harness.snapshot(fixture.row.id))?.status == .suspended
        }

        // Fremdbelegung endet, während der erste Transportaufruf noch blockiert ist:
        // Der Auftrag setzt mit derselben `attemptID`, aber neuer `runID` fort.
        await harness.transport.setAfterSuspendGate(nil)
        await harness.coordinator.remoteOccupancyChanged(
            RemoteOccupancySnapshot(
                ownDeviceID: "iphone", occupants: [], observedAt: now.addingTimeInterval(1), revision: 2
            )
        )
        await waitUntil("Fortgesetzter Lauf ist wieder in downloading") {
            (try? await harness.snapshot(fixture.row.id))?.status == .downloading
        }
        #expect(await harness.transport.begunWithResume == [fixture.attempt])
        let resumedRunID = try #require(await harness.coordinator.activeAttempt?.runID)
        #expect(resumedRunID != firstRunID)

        // Jetzt kehrt der echte alte `transport.suspend`-Aufruf aus dem ersten Lauf zurück.
        await afterSuspendGate.open()
        #expect(await firstRemote.value)
        #expect(await harness.coordinator.spokenCancellations.contains(resumedRunID) == false)

        // Steht der fortgesetzte Lauf in unausgesprochenem `preempting`, darf er nicht als angehalten gelten.
        _ = try await harness.registry.apply(
            .preemptionRequested(attemptID: fixture.attempt), to: fixture.row.id
        )
        let granted = await harness.coordinator.beginPlaybackHold(
            sourceID: fixture.sourceID, permit: .unconditional
        )
        #expect(granted == false, "Eine verspätete Antwort darf den fortgesetzten Lauf nicht als angehalten markieren.")
        #expect(await harness.coordinator.playbackHolds.isEmpty)
    }

    /// **B968-9:** Bei fremdem `preempting` ohne ausgesprochenen Abbruch
    /// meldet `playbackStartAssessment` den laufenden Transfer, damit die Rückfrage vor dem
    /// Wiedergabestart nicht ausfällt. Sobald der Abbruch für diesen Lauf ausgesprochen ist,
    /// lässt die Auskunft ihn aus.
    @Test(.timeLimit(.minutes(1)))
    func assessmentReportsForeignPreemptingUntilCancellationIsSpoken() async throws {
        let fixture = try await running()
        let harness = fixture.harness
        defer { harness.transport.finish(); fixture.task.cancel() }
        _ = try await harness.registry.apply(
            .preemptionRequested(attemptID: fixture.attempt), to: fixture.row.id
        )
        #expect(try await harness.snapshot(fixture.row.id)?.status == .preempting)

        let before = await harness.coordinator.playbackStartAssessment(sourceID: fixture.sourceID)
        #expect(before.ownHoldCount == 0)
        #expect(
            before.transfer != nil,
            "Ohne ausgesprochenen Abbruch läuft der Transfer noch: Die Rückfrage muss bleiben."
        )

        let runID = try #require(await harness.coordinator.activeAttempt?.runID)
        await harness.coordinator.recordCancellationSpoken(attemptID: fixture.attempt, runID: runID)

        let after = await harness.coordinator.playbackStartAssessment(sourceID: fixture.sourceID)
        #expect(after.ownHoldCount == 0)
        #expect(after.transfer == nil, "Nach ausgesprochenem Abbruch ist der Transfer nicht mehr laufend.")
    }
}
