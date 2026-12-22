import Foundation
import Testing
import IPTVModels
@testable import IPTVSync
@testable import IPTVDownloads

/// Der Weg einer Zeile durch „Zugang wird gerade anderswo genutzt" im Koordinator (B-859):
/// Zurückstellen, Warten, Freigeben, Fortsetzen — mit dem Transport als Skript.
///
/// **Namensliste dieser Datei** (Zusage, gegen die die Testanzahl gehalten wird):
/// 1. `theSuspensionIsPersistedBeforeTheTransportIsAsked`
/// 2. `aResumableSuspensionKeepsAttemptAndBytes`
/// 3. `aSuspendedRowOnlyResumesAfterTheUserReleasedIt`
/// 4. `aProviderCutWithoutABlockZeroesTheBytes`
/// 5. `aClassBoundarySinceTheStartKeepsTheOldPath`
/// 6. `aContendedSourceBlocksItsSiblingsButNotOtherSources`
/// 7. `aColdStartKeepsASuspendedRowWhereItIs`
/// 8. `aColdStartAdoptsALiveTaskOfASuspendedRow`
/// 9. `aRejectedResumeStartsFreshWithANewAttempt`
/// 10. `cancellingASuspendedRowDiscardsItsBlock`
/// 11. `removingASuspendedRowDiscardsItsBlock`
/// 12. `aSuspensionEventWithoutARowDiscardsItsBlock`
@Suite struct DownloadSuspensionCoordinatorTests {

    /// Eine laufende Zeile mit 1.000 Byte und scharfer Zugangs-Wache.
    private struct Running {
        let harness: DownloadHarness
        let task: Task<Void, Never>
        let row: DownloadSnapshot
        let attempt: UUID
    }

    private func running(
        on networkClass: DownloadNetworkClass = .unrestricted
    ) async throws -> Running {
        let harness = try DownloadHarness(contentionWatch: true)
        let task = Task { await harness.coordinator.run() }
        let (row, attempt) = try await harness.startCellularDownload(on: networkClass)
        harness.transport.emit(
            .progressed(attemptID: attempt, byteCount: 1_000, expectedByteCount: 10_000)
        )
        await waitUntil("Fortschritt ist verbucht") {
            (try? await harness.snapshot(row.id))?.byteCount == 1_000
        }
        return Running(harness: harness, task: task, row: row, attempt: attempt)
    }

    /// Führt die Zeile über die Wache nach `suspended` — der Normalweg.
    private func suspendThroughTheWatch(_ fixture: Running) async {
        let harness = fixture.harness
        await harness.transport.setReceivedByteCount(1_000, for: fixture.attempt)
        await harness.transport.setResumable(fixture.attempt)
        await harness.contentionDeadlines.fire()
        await waitUntil("Zeile wartet") {
            (try? await harness.snapshot(fixture.row.id))?.status == .suspended
        }
    }

    @Test func theSuspensionIsPersistedBeforeTheTransportIsAsked() async throws {
        let fixture = try await running()
        let harness = fixture.harness
        defer { harness.transport.finish(); fixture.task.cancel() }
        await harness.transport.setReceivedByteCount(1_000, for: fixture.attempt)
        let gate = TestSignal()
        await harness.transport.setCancelGate(gate)

        let firing = Task { await harness.contentionDeadlines.fire() }
        await waitUntil("Der Transport wartet vor der Zurückstellung") {
            await harness.transport.isWaitingInCancel
        }

        // Der Transport hat noch nichts getan — und die Absicht steht schon im Speicher.
        let mid = try #require(try await harness.snapshot(fixture.row.id))
        #expect(mid.status == .preempting)
        #expect(mid.suspensionReason == .accessContended)
        #expect(await harness.transport.calls.contains(.suspend(fixture.attempt)) == false)

        await gate.open()
        await firing.value
        await waitUntil("Zeile wartet") {
            (try? await harness.snapshot(fixture.row.id))?.status == .suspended
        }
    }

    @Test func aResumableSuspensionKeepsAttemptAndBytes() async throws {
        let fixture = try await running()
        let harness = fixture.harness
        defer { harness.transport.finish(); fixture.task.cancel() }

        await suspendThroughTheWatch(fixture)

        let waiting = try #require(try await harness.snapshot(fixture.row.id))
        #expect(waiting.status == .suspended)
        #expect(waiting.currentAttemptID == fixture.attempt)
        #expect(waiting.byteCount == 1_000)
        #expect(waiting.suspensionReason == .accessContended)
        #expect(await harness.transport.holdsResumeData(fixture.attempt))
        // Der Transport ist nicht mit `cancel` beendet worden: Nur `suspend…` sichert den Block.
        #expect(await harness.transport.cancelledAttempts.isEmpty)
        try await harness.expectNoStalledOccupiedRows()
    }

    @Test func aSuspendedRowOnlyResumesAfterTheUserReleasedIt() async throws {
        let fixture = try await running()
        let harness = fixture.harness
        defer { harness.transport.finish(); fixture.task.cancel() }
        await suspendThroughTheWatch(fixture)

        // Ohne Freigabe startet nichts, so oft der Scheduler auch läuft.
        await harness.coordinator.schedulePass()
        await harness.coordinator.networkClassChanged(.expensive)
        await harness.coordinator.networkClassChanged(.unrestricted)
        #expect(try await harness.snapshot(fixture.row.id)?.status == .suspended)
        #expect(await harness.transport.begunAttempts == [fixture.attempt])

        let outcome = await harness.coordinator.retry(id: fixture.row.id)
        #expect(outcome == .done)

        await waitUntil("Die Zeile läuft wieder") {
            (try? await harness.snapshot(fixture.row.id))?.status == .downloading
        }
        let resumed = try #require(try await harness.snapshot(fixture.row.id))
        #expect(resumed.currentAttemptID == fixture.attempt, "Dieselbe Kennung wird fortgesetzt.")
        #expect(resumed.suspensionReason == nil)
        #expect(await harness.transport.begunAttempts == [fixture.attempt, fixture.attempt])
        #expect(await harness.transport.begunWithResume == [fixture.attempt])
    }

    @Test func aProviderCutWithoutABlockZeroesTheBytes() async throws {
        let fixture = try await running()
        let harness = fixture.harness
        defer { harness.transport.finish(); fixture.task.cancel() }

        harness.transport.emit(.transferContended(
            attemptID: fixture.attempt, resumable: false, fallbackReason: .networkUnavailable
        ))
        await waitUntil("Zeile wartet") {
            (try? await harness.snapshot(fixture.row.id))?.status == .suspended
        }

        let waiting = try #require(try await harness.snapshot(fixture.row.id))
        #expect(waiting.byteCount == 0)
        #expect(waiting.currentAttemptID == fixture.attempt)
        #expect(waiting.suspensionReason == .accessContended)
        #expect(waiting.failureReason == nil)
    }

    @Test func aClassBoundarySinceTheStartKeepsTheOldPath() async throws {
        let fixture = try await running(on: .expensive)
        let harness = fixture.harness
        defer { harness.transport.finish(); fixture.task.cancel() }

        // Das Netz wechselt unter dem Auftrag; danach meldet der Transport die Kappung.
        await harness.coordinator.networkClassChanged(.unrestricted)
        harness.transport.emit(.transferContended(
            attemptID: fixture.attempt, resumable: true, fallbackReason: .networkUnavailable
        ))
        await waitUntil("Der gekappte Versuch ist beendet") {
            guard let snapshot = try? await harness.snapshot(fixture.row.id) else { return false }
            return snapshot.status != .downloading || snapshot.currentAttemptID != fixture.attempt
        }

        let after = try #require(try await harness.snapshot(fixture.row.id))
        #expect(after.status != .suspended, "Ein Netzwechsel ist kein fremd belegter Zugang.")
        #expect(after.status != .failed)
        #expect(after.suspensionReason == nil)
        #expect(await harness.transport.discardedResumeData.contains(fixture.attempt))
    }

    @Test func aContendedSourceBlocksItsSiblingsButNotOtherSources() async throws {
        let harness = try DownloadHarness(contentionWatch: true)
        let task = Task { await harness.coordinator.run() }
        defer { harness.transport.finish(); task.cancel() }
        let contendedSource = UUID()
        let first = try await harness.enqueue(streamID: "a", sourceID: contendedSource)
        await harness.coordinator.networkClassChanged(.unrestricted)
        await waitUntil("Erste Zeile läuft") {
            (try? await harness.snapshot(first.id))?.status == .downloading
        }
        let attempt = try #require(try await harness.snapshot(first.id)?.currentAttemptID)
        harness.transport.emit(.progressed(attemptID: attempt, byteCount: 500, expectedByteCount: nil))
        harness.transport.emit(.transferContended(
            attemptID: attempt, resumable: true, fallbackReason: .networkUnavailable
        ))
        await waitUntil("Erste Zeile wartet") {
            (try? await harness.snapshot(first.id))?.status == .suspended
        }

        let sibling = try await harness.enqueue(streamID: "b", sourceID: contendedSource)
        let other = try await harness.enqueue(streamID: "c", sourceID: UUID())
        await harness.coordinator.schedulePass()

        await waitUntil("Die andere Quelle läuft") {
            (try? await harness.snapshot(other.id))?.status == .downloading
        }
        #expect(try await harness.snapshot(sibling.id)?.status == .queued)
        #expect(try await harness.snapshot(first.id)?.status == .suspended)
    }

    @Test func aColdStartKeepsASuspendedRowWhereItIs() async throws {
        let vorlauf = try DownloadHarness(persistentStore: true)
        let row = try await vorlauf.enqueue(streamID: "cold-suspended")
        let attempt = UUID()
        try await vorlauf.registry.apply(.claimed(attemptID: attempt), to: row.id)
        try await vorlauf.registry.apply(.taskStarted(attemptID: attempt, expectedByteCount: nil), to: row.id)
        try await vorlauf.registry.apply(
            .suspensionRequested(attemptID: attempt, reason: .accessContended), to: row.id
        )
        try await vorlauf.registry.apply(.taskSuspended(attemptID: attempt, resumable: true), to: row.id)

        // Der Block ist mit dem Prozess gestorben; ein Auftrag lebt nicht mehr.
        let harness = try DownloadHarness(coldStartOf: vorlauf)
        await harness.coordinator.networkClassChanged(.unrestricted)
        let runTask = Task { await harness.coordinator.run() }
        defer { harness.transport.finish(); runTask.cancel() }
        await waitUntil("Der Startabgleich ist durch") {
            await harness.coordinator.schedulerIsReady
        }
        await harness.coordinator.schedulePass()

        let after = try #require(try await harness.snapshot(row.id))
        #expect(after.status == .suspended, "Wartend ist der Normalfall, nicht `interrupted`.")
        #expect(after.currentAttemptID == attempt)
        #expect(after.suspensionReason == .accessContended)
        #expect(await harness.transport.begunAttempts.isEmpty)
    }

    @Test func aColdStartAdoptsALiveTaskOfASuspendedRow() async throws {
        let vorlauf = try DownloadHarness(persistentStore: true)
        let row = try await vorlauf.enqueue(streamID: "cold-alive")
        let attempt = UUID()
        try await vorlauf.registry.apply(.claimed(attemptID: attempt), to: row.id)
        try await vorlauf.registry.apply(.taskStarted(attemptID: attempt, expectedByteCount: nil), to: row.id)
        try await vorlauf.registry.apply(
            .transferContended(attemptID: attempt, resumable: false), to: row.id
        )

        let harness = try DownloadHarness(coldStartOf: vorlauf)
        await harness.transport.setAlive([.wifiOnly: [attempt]])
        await harness.coordinator.networkClassChanged(.unrestricted)
        let runTask = Task { await harness.coordinator.run() }
        defer { harness.transport.finish(); runTask.cancel() }
        await waitUntil("Der Startabgleich ist durch") {
            await harness.coordinator.schedulerIsReady
        }

        #expect(try await harness.snapshot(row.id)?.status == .downloading)
        #expect(try await harness.snapshot(row.id)?.currentAttemptID == attempt)
    }

    @Test func aRejectedResumeStartsFreshWithANewAttempt() async throws {
        let fixture = try await running()
        let harness = fixture.harness
        defer { harness.transport.finish(); fixture.task.cancel() }
        await suspendThroughTheWatch(fixture)
        _ = await harness.coordinator.retry(id: fixture.row.id)
        await waitUntil("Die Fortsetzung läuft") {
            (try? await harness.snapshot(fixture.row.id))?.status == .downloading
        }

        // Der Block war unbrauchbar, es kam kein neues Byte.
        harness.transport.emit(.resumeRejected(attemptID: fixture.attempt))

        await waitUntil("Ein frischer Versuch läuft") {
            guard let snapshot = try? await harness.snapshot(fixture.row.id) else { return false }
            return snapshot.status == .downloading && snapshot.currentAttemptID != fixture.attempt
        }
        let fresh = try #require(try await harness.snapshot(fixture.row.id))
        #expect(fresh.currentAttemptID != fixture.attempt)
        #expect(await harness.transport.begunWithResume == [fixture.attempt], "Nur ein Fortsetzungsversuch.")
        #expect(await harness.transport.begunAttempts.count == 3)
    }

    @Test func cancellingASuspendedRowDiscardsItsBlock() async throws {
        let fixture = try await running()
        let harness = fixture.harness
        defer { harness.transport.finish(); fixture.task.cancel() }
        await suspendThroughTheWatch(fixture)

        let outcome = await harness.coordinator.cancel(id: fixture.row.id)

        #expect(outcome == .done)
        #expect(try await harness.snapshot(fixture.row.id)?.status == .cancelled)
        #expect(await harness.transport.discardedResumeData.contains(fixture.attempt))
        #expect(await harness.transport.holdsResumeData(fixture.attempt) == false)
    }

    @Test func removingASuspendedRowDiscardsItsBlock() async throws {
        let fixture = try await running()
        let harness = fixture.harness
        defer { harness.transport.finish(); fixture.task.cancel() }
        await suspendThroughTheWatch(fixture)

        let outcome = await harness.coordinator.remove(id: fixture.row.id)

        #expect(outcome == .done)
        #expect(try await harness.snapshot(fixture.row.id) == nil)
        #expect(await harness.transport.discardedResumeData.contains(fixture.attempt))
        #expect(await harness.transport.holdsResumeData(fixture.attempt) == false)
    }

    @Test func aSuspensionEventWithoutARowDiscardsItsBlock() async throws {
        let harness = try DownloadHarness(contentionWatch: true)
        let task = Task { await harness.coordinator.run() }
        defer { harness.transport.finish(); task.cancel() }
        await harness.coordinator.networkClassChanged(.unrestricted)
        let orphan = UUID()
        await harness.transport.setResumable(orphan)

        harness.transport.emit(.taskSuspended(attemptID: orphan, resumable: true))

        await waitUntil("Der herrenlose Block ist verworfen") {
            await harness.transport.discardedResumeData.contains(orphan)
        }
    }
}
