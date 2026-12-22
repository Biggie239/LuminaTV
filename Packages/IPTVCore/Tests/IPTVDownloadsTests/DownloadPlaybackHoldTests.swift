import Foundation
import os
import Testing
import IPTVModels
@testable import IPTVSync
@testable import IPTVDownloads

/// Die Wiedergabe-Sperre einer Quelle im Koordinator (B-859 PR 2): Eigene Wiedergabe hat Vorfahrt,
/// der Download wartet und setzt von selbst fort.
///
/// **Namensliste dieser Datei** (Zusage, gegen die die Testanzahl gehalten wird):
/// 1. `beginningAHoldPersistsTheIntentBeforeTheTransportIsAsked`
/// 2. `aHoldSuspendsOnlyTheRunningRowOfItsOwnSource`
/// 3. `aHeldSourceStartsNothingNewWhileOtherSourcesRun`
/// 4. `endingTheLastHoldResumesTheRowWithTheSameAttemptByItself`
/// 5. `nestedHoldsKeepTheSourceHeldUntilTheLastEnds`
/// 6. `endingAHoldDoesNotReleaseAnAccessContendedRow`
/// 7. `aHoldBeginningWithoutARunningRowOnlyBlocksTheClaim`
/// 8. `aHoldTakenWhileTheStartIsStillResolvingPreventsAnyTransportStart`
/// 9. `aHoldTakenInsideJobCreationWaitsForTheJobAndThenSuspendsIt`
/// 10.–12. stehen in `DownloadPlaybackHoldFailureTests.swift` (Dateilänge): unlesbarer Bestand,
/// nicht gespeicherte Absicht, zweiter Erwerber wartet auf die gemeinsame Pause.
@Suite struct DownloadPlaybackHoldTests {

    struct Running {
        let harness: DownloadHarness
        let task: Task<Void, Never>
        let row: DownloadSnapshot
        let attempt: UUID
        let sourceID: UUID
    }

    func running(streamID: String = "film", sourceID: UUID = UUID()) async throws -> Running {
        let harness = try DownloadHarness()
        let task = Task { await harness.coordinator.run() }
        let row = try await harness.enqueue(streamID: streamID, sourceID: sourceID)
        await harness.coordinator.networkClassChanged(.unrestricted)
        await harness.coordinator.schedulePass()
        await waitUntil("Zeile läuft") {
            (try? await harness.snapshot(row.id))?.status == .downloading
        }
        let attempt = try #require(try await harness.snapshot(row.id)?.currentAttemptID)
        harness.transport.emit(
            .progressed(attemptID: attempt, byteCount: 1_000, expectedByteCount: 10_000)
        )
        await waitUntil("Fortschritt ist verbucht") {
            (try? await harness.snapshot(row.id))?.byteCount == 1_000
        }
        return Running(harness: harness, task: task, row: row, attempt: attempt, sourceID: sourceID)
    }

    @Test func beginningAHoldPersistsTheIntentBeforeTheTransportIsAsked() async throws {
        let fixture = try await running()
        let harness = fixture.harness
        defer { harness.transport.finish(); fixture.task.cancel() }
        let gate = TestSignal()
        await harness.transport.setCancelGate(gate)

        let beginning = Task { await harness.coordinator.beginPlaybackHold(sourceID: fixture.sourceID) }
        await waitUntil("Der Transport wartet vor der Zurückstellung") {
            await harness.transport.isWaitingInCancel
        }

        let mid = try #require(try await harness.snapshot(fixture.row.id))
        #expect(mid.status == .preempting)
        #expect(mid.suspensionReason == .ownPlayback)
        #expect(await harness.transport.calls.contains(.suspend(fixture.attempt)) == false)

        await gate.open()
        _ = await beginning.value
        await waitUntil("Zeile wartet") {
            (try? await harness.snapshot(fixture.row.id))?.status == .suspended
        }
        let waiting = try #require(try await harness.snapshot(fixture.row.id))
        #expect(waiting.suspensionReason == .ownPlayback)
        #expect(waiting.currentAttemptID == fixture.attempt)
        #expect(await harness.transport.cancelledAttempts.isEmpty)
    }

    @Test func aHoldSuspendsOnlyTheRunningRowOfItsOwnSource() async throws {
        let fixture = try await running(streamID: "anbieter-b")
        let harness = fixture.harness
        defer { harness.transport.finish(); fixture.task.cancel() }

        // Eine zweite Quelle wartet auf den einzigen Platz und läuft erst, wenn er frei wird.
        let other = try await harness.enqueue(streamID: "anbieter-a", sourceID: UUID())

        // Die Sperre einer ANDEREN Quelle rührt den laufenden Transfer nicht an.
        await harness.coordinator.beginPlaybackHold(sourceID: UUID())
        #expect(try await harness.snapshot(fixture.row.id)?.status == .downloading)

        await harness.coordinator.beginPlaybackHold(sourceID: fixture.sourceID)
        await waitUntil("Die gesperrte Quelle wartet") {
            (try? await harness.snapshot(fixture.row.id))?.status == .suspended
        }
        // Der frei gewordene Platz geht an die andere Quelle.
        await waitUntil("Die andere Quelle läuft") {
            (try? await harness.snapshot(other.id))?.status == .downloading
        }
    }

    @Test func aHeldSourceStartsNothingNewWhileOtherSourcesRun() async throws {
        let harness = try DownloadHarness()
        let task = Task { await harness.coordinator.run() }
        defer { harness.transport.finish(); task.cancel() }
        let heldSource = UUID()
        await harness.coordinator.networkClassChanged(.unrestricted)
        await harness.awaitStartupPass()
        await harness.coordinator.beginPlaybackHold(sourceID: heldSource)

        let held = try await harness.enqueue(streamID: "held", sourceID: heldSource)
        let free = try await harness.enqueue(streamID: "free", sourceID: UUID())
        await harness.coordinator.schedulePass()

        await waitUntil("Die freie Quelle läuft") {
            (try? await harness.snapshot(free.id))?.status == .downloading
        }
        #expect(try await harness.snapshot(held.id)?.status == .queued)
        #expect(await harness.transport.begunAttempts.count == 1)
    }

    @Test func endingTheLastHoldResumesTheRowWithTheSameAttemptByItself() async throws {
        let fixture = try await running()
        let harness = fixture.harness
        defer { harness.transport.finish(); fixture.task.cancel() }
        await harness.transport.setResumable(fixture.attempt)

        await harness.coordinator.beginPlaybackHold(sourceID: fixture.sourceID)
        await waitUntil("Zeile wartet") {
            (try? await harness.snapshot(fixture.row.id))?.status == .suspended
        }
        // Solange gespielt wird, startet nichts, so oft der Scheduler auch läuft.
        await harness.coordinator.schedulePass()
        #expect(try await harness.snapshot(fixture.row.id)?.status == .suspended)
        #expect(await harness.transport.begunAttempts == [fixture.attempt])

        await harness.coordinator.endPlaybackHold(sourceID: fixture.sourceID)

        await waitUntil("Die Zeile läuft wieder") {
            (try? await harness.snapshot(fixture.row.id))?.status == .downloading
        }
        let resumed = try #require(try await harness.snapshot(fixture.row.id))
        #expect(resumed.currentAttemptID == fixture.attempt, "Dieselbe Kennung wird fortgesetzt.")
        #expect(resumed.suspensionReason == nil)
        #expect(await harness.transport.begunWithResume == [fixture.attempt])
    }

    @Test func nestedHoldsKeepTheSourceHeldUntilTheLastEnds() async throws {
        let fixture = try await running()
        let harness = fixture.harness
        defer { harness.transport.finish(); fixture.task.cancel() }

        await harness.coordinator.beginPlaybackHold(sourceID: fixture.sourceID)
        await harness.coordinator.beginPlaybackHold(sourceID: fixture.sourceID)
        await waitUntil("Zeile wartet") {
            (try? await harness.snapshot(fixture.row.id))?.status == .suspended
        }

        await harness.coordinator.endPlaybackHold(sourceID: fixture.sourceID)
        await harness.coordinator.schedulePass()
        #expect(try await harness.snapshot(fixture.row.id)?.status == .suspended)

        await harness.coordinator.endPlaybackHold(sourceID: fixture.sourceID)
        await waitUntil("Die Zeile läuft wieder") {
            (try? await harness.snapshot(fixture.row.id))?.status == .downloading
        }
    }

    @Test func endingAHoldDoesNotReleaseAnAccessContendedRow() async throws {
        let fixture = try await running()
        let harness = fixture.harness
        defer { harness.transport.finish(); fixture.task.cancel() }
        harness.transport.emit(.transferContended(
            attemptID: fixture.attempt, resumable: true, fallbackReason: .networkUnavailable
        ))
        await waitUntil("Zeile wartet wegen des Zugangs") {
            (try? await harness.snapshot(fixture.row.id))?.suspensionReason == .accessContended
        }

        await harness.coordinator.beginPlaybackHold(sourceID: fixture.sourceID)
        await harness.coordinator.endPlaybackHold(sourceID: fixture.sourceID)
        await harness.coordinator.schedulePass()

        let after = try #require(try await harness.snapshot(fixture.row.id))
        #expect(after.status == .suspended)
        #expect(after.suspensionReason == .accessContended, "Nur „Jetzt fortsetzen“ gibt sie frei.")
        #expect(await harness.transport.begunAttempts == [fixture.attempt])
    }

    @Test func aHoldBeginningWithoutARunningRowOnlyBlocksTheClaim() async throws {
        let harness = try DownloadHarness()
        let task = Task { await harness.coordinator.run() }
        defer { harness.transport.finish(); task.cancel() }
        let sourceID = UUID()
        await harness.coordinator.networkClassChanged(.unrestricted)
        await harness.awaitStartupPass()

        await harness.coordinator.beginPlaybackHold(sourceID: sourceID)
        #expect(await harness.transport.calls == [.acknowledge(.allowsCellular)])

        let row = try await harness.enqueue(streamID: "later", sourceID: sourceID)
        await harness.coordinator.schedulePass()
        #expect(try await harness.snapshot(row.id)?.status == .queued)

        await harness.coordinator.endPlaybackHold(sourceID: sourceID)
        await waitUntil("Die Zeile läuft nach dem Ende der Sperre") {
            (try? await harness.snapshot(row.id))?.status == .downloading
        }
    }

    @Test func aHoldTakenWhileTheStartIsStillResolvingPreventsAnyTransportStart() async throws {
        let harness = try DownloadHarness()
        let task = Task { await harness.coordinator.run() }
        defer { harness.transport.finish(); task.cancel() }
        let sourceID = UUID()
        let gate = TestSignal()
        await harness.resolver.setGate(gate)
        let row = try await harness.enqueue(streamID: "resolving", sourceID: sourceID)
        await harness.coordinator.networkClassChanged(.unrestricted)
        Task { await harness.coordinator.schedulePass() }
        await waitUntil("Die Auflösung hängt am Tor") {
            await harness.resolver.callCount == 1
        }
        #expect(try await harness.snapshot(row.id)?.status == .preparing)

        // Der Versuch ist beansprucht, aber es gibt weder aktiven Versuch noch Systemauftrag.
        #expect(await harness.coordinator.beginPlaybackHold(sourceID: sourceID))
        await gate.open()

        await waitUntil("Der Start wird wegen eigener Wiedergabe geparkt") {
            (try? await harness.snapshot(row.id))?.status == .suspended
        }
        #expect(try await harness.snapshot(row.id)?.suspensionReason == .ownPlayback)
        #expect(await harness.transport.begunAttempts.isEmpty, "Unter der Sperre entsteht kein Auftrag.")

        await harness.coordinator.endPlaybackHold(sourceID: sourceID)
        await waitUntil("Die Zeile läuft nach dem Ende der Sperre") {
            (try? await harness.snapshot(row.id))?.status == .downloading
        }
    }

    @Test func aHoldTakenInsideJobCreationWaitsForTheJobAndThenSuspendsIt() async throws {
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

        let finished = OSAllocatedUnfairLock(initialState: false)
        let holding = Task { () -> Bool in
            let granted = await harness.coordinator.beginPlaybackHold(sourceID: sourceID)
            finished.withLock { $0 = true }
            return granted
        }
        for _ in 0..<200 { await Task.yield() }
        #expect(finished.withLock { $0 } == false, "Die Sperre meldet nichts, solange der Auftrag entsteht.")

        await gate.open()
        #expect(await holding.value)
        await pass.value
        await waitUntil("Die Zeile wartet") {
            (try? await harness.snapshot(row.id))?.status == .suspended
        }
        let waiting = try #require(try await harness.snapshot(row.id))
        #expect(waiting.suspensionReason == .ownPlayback)
        #expect(await harness.transport.calls.contains(.suspend(try #require(waiting.currentAttemptID))))
    }
}
