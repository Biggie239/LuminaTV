import Foundation
import os
import Testing
import IPTVModels
@testable import IPTVSync
@testable import IPTVDownloads

/// Die Fremdbelegung durch andere eigene Geräte im Koordinator (B-860 PR 2a): Ein fremdes Gerät,
/// das dasselbe Anbieter-Konto spielt oder lädt, sperrt es wie die eigene Wiedergabe — der Claim
/// lässt es aus, ein laufender Transfer weicht bei fremder Wiedergabe, und alles setzt von selbst
/// fort, sobald die Belegung endet oder verfällt.
///
/// **Namensliste dieser Datei** (Zusage, gegen die die Testanzahl gehalten wird):
/// 1. `aRemotePlaybackArrivingWhileTheStartIsStillResolvingPreventsAnyTransportStart` (R1)
/// 2. `aRemotePlaybackArrivingInsideJobCreationWaitsForTheJobAndThenSuspendsIt` (R2)
/// 3. `blockReasonFollowsTheRemoteOccupancyAndEndsWithIt` (R3, nur die Prädikat-Seite — siehe unten)
/// 4. `anOlderRemoteSnapshotCannotRevertANewerOne` (R4)
/// 5. `anExpiredRemotePresenceReleasesTheQueuedRowByItself` (R5)
/// 6. `aRenewedRemotePresenceRearmsTheExpiryWithoutASchedulerPass` (R5)
/// 7. `theLaterDownloadYieldsToTheEarlierOneAndTiesBreakOnDeviceID` (R6, rein)
/// 8. `aForeignEarlierDownloadSuspendsOurRunningTransfer` (R6)
/// 9. `aForeignLaterDownloadLeavesOurRunningTransferAlone` (R6)
/// 10. `endingTheOwnHoldKeepsTheRowSuspendedWhileARemotePlaybackPersists` (R7)
/// 11. `aQueuedRowWaitsWhileAnotherDevicePlaysTheSameAccount` (R8)
/// 12. `aQueuedRowWaitsWhileAnotherDeviceDownloadsTheSameAccount` (R8)
/// 13. `anIdleSnapshotResumesTheWaitingRowWithTheSameAttempt` (R8)
/// 14. `aRemotePresenceOnAMultiConnectionAccountChangesNothing` (R9)
/// 15. `theOwnTransferClaimAppearsAtBeginAndVanishesAtSuspension` (R10)
/// 16. `anAdoptedTransferPublishesItsClaimAfterReconcile` (R10)
/// 17. `theBlockingDeviceNameReachesTheListForQueuedAndSuspendedRows` (Beobachterstrom, 6.3 b)
/// 18. `theOwnDeviceEchoedInASnapshotBlocksNothing`
///
/// Die Tests 7–9, 11–18 stehen als Erweiterung in `DownloadRemoteOccupancyClaimTests.swift`
/// (Typlänge); Tests 1–6 und 10 in dieser Datei.
///
/// **R3 ist nur zur Hälfte abgedeckt:** „Fremdsperre endet zwischen Persistieren der Absicht und
/// `transport.suspend`" bräuchte ein Tor in der Registry, und `DownloadHarness` hat keins (die
/// Registry ist der echte Aktor). Getestet ist deshalb nur das Prädikat, das den Guard an der
/// Mutation trägt (Test 3); die Rücknahme selbst (`withdrawPreemption`) belegt unverändert
/// `DownloadPlaybackHoldFailureTests`/`DownloadPreemptionWithdrawalTests`. Das Fenster selbst bleibt
/// ohne eigenen Test.
@Suite struct DownloadRemoteOccupancyTests {

    static let base = Date(timeIntervalSince1970: 1_700_000_000)
    /// Die feste Startzeit des eigenen Transfers (Wanduhr des Harness).
    static let ownStart = Date(timeIntervalSince1970: 1_700_000_100)

    struct Running {
        let harness: DownloadHarness
        let task: Task<Void, Never>
        let row: DownloadSnapshot
        let attempt: UUID
        let sourceID: UUID
    }

    // MARK: - Hilfen

    func occupant(
        _ sourceID: UUID, _ kind: RemoteOccupancyKind = .playback, device: String = "ipad",
        name: String = "iPad", started: Date = base, ttl: TimeInterval = 300
    ) -> RemoteAccountOccupant {
        RemoteAccountOccupant(
            account: sourceID.uuidString, kind: kind, deviceID: device, deviceName: name,
            startedAt: started, expiresAt: Self.base.addingTimeInterval(ttl)
        )
    }

    func snapshot(
        _ occupants: [RemoteAccountOccupant] = [], revision: UInt64
    ) -> RemoteOccupancySnapshot {
        RemoteOccupancySnapshot(
            ownDeviceID: "own", occupants: occupants, observedAt: Self.base, revision: revision
        )
    }

    func newHarness() throws -> DownloadHarness {
        let start = Self.ownStart
        return try DownloadHarness(wallClock: { start })
    }

    func running(streamID: String = "film", sourceID: UUID = UUID()) async throws -> Running {
        let harness = try newHarness()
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

    /// Eine Zeile unter Fremdbelegung bleibt `queued`. Kurz `preparing` sein darf sie, wenn ein
    /// gleichzeitiger Durchlauf sie mit dem (beweisbar veralteten) Claim-Vorfilter beansprucht hat —
    /// der Start-Guard vor `transport.begin` gibt sie dann zurück. Geprüft wird deshalb der
    /// ausgelaufene Zustand; dass dabei nie ein Auftrag entstand, sagen die Tests selbst.
    func expectQueued(
        _ row: DownloadSnapshot, in harness: DownloadHarness, sourceLocation: SourceLocation = #_sourceLocation
    ) async {
        await waitUntil("Die Zeile wartet in der Warteschlange", sourceLocation: sourceLocation) {
            (try? await harness.snapshot(row.id))?.status == .queued
        }
    }

    /// Sammelt, was ein Strom meldet — ohne zu blockieren.
    final class Collected<Value: Sendable>: Sendable {
        private let lock = OSAllocatedUnfairLock<[Value]>(initialState: [])
        var values: [Value] { lock.withLock { $0 } }
        func append(_ value: Value) { lock.withLock { $0.append(value) } }
    }

    func collect<Value: Sendable>(
        _ stream: AsyncStream<Value>
    ) -> (Collected<Value>, Task<Void, Never>) {
        let collected = Collected<Value>()
        let task = Task { for await value in stream { collected.append(value) } }
        return (collected, task)
    }

    // MARK: - Tests

    @Test func aRemotePlaybackArrivingWhileTheStartIsStillResolvingPreventsAnyTransportStart() async throws {
        let harness = try newHarness()
        let task = Task { await harness.coordinator.run() }
        defer { harness.transport.finish(); task.cancel() }
        let sourceID = UUID()
        let gate = TestSignal()
        await harness.resolver.setGate(gate)
        let row = try await harness.enqueue(streamID: "resolving", sourceID: sourceID)
        await harness.coordinator.networkClassChanged(.unrestricted)
        Task { await harness.coordinator.schedulePass() }
        await waitUntil("Die Auflösung hängt am Tor") { await harness.resolver.callCount == 1 }
        #expect(try await harness.snapshot(row.id)?.status == .preparing)

        // Der Claim hat „nicht gesperrt" gelesen; erst jetzt trifft die fremde Wiedergabe ein.
        await harness.coordinator.remoteOccupancyChanged(
            snapshot([occupant(sourceID)], revision: 1)
        )
        await gate.open()

        await waitUntil("Der Start wird zurückgegeben") {
            (try? await harness.snapshot(row.id))?.status == .queued
        }
        #expect(await harness.transport.begunAttempts.isEmpty, "Unter der Fremdsperre entsteht kein Auftrag.")
    }

    @Test func aRemotePlaybackArrivingInsideJobCreationWaitsForTheJobAndThenSuspendsIt() async throws {
        let harness = try newHarness()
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
        let arriving = Task {
            await harness.coordinator.remoteOccupancyChanged(
                snapshot([occupant(sourceID)], revision: 1)
            )
            finished.withLock { $0 = true }
        }
        for _ in 0..<200 { await Task.yield() }
        #expect(finished.withLock { $0 } == false, "Die Aufnahme wartet, solange der Auftrag entsteht.")

        await gate.open()
        await arriving.value
        await pass.value
        await waitUntil("Die Zeile wartet") {
            (try? await harness.snapshot(row.id))?.status == .suspended
        }
        let waiting = try #require(try await harness.snapshot(row.id))
        #expect(waiting.suspensionReason == .remoteDevice)
        let attempt = try #require(waiting.currentAttemptID)
        let suspends = await harness.transport.calls.filter { $0 == .suspend(attempt) }.count
        #expect(suspends == 1, "Genau ein Anhalten, auch wenn Aufnahme und Pipeline beide anhalten wollen.")
    }

    @Test func blockReasonFollowsTheRemoteOccupancyAndEndsWithIt() async throws {
        let harness = try newHarness()
        let sourceID = UUID()
        await harness.coordinator.connectionLimit(forSource: sourceID)
        let coordinator = harness.coordinator

        #expect(await coordinator.blockReason(forSource: sourceID, ownStart: nil) == nil)
        await coordinator.remoteOccupancyChanged(snapshot([occupant(sourceID)], revision: 1))
        #expect(await coordinator.blockReason(forSource: sourceID, ownStart: nil) == .remoteDevice)
        #expect(
            await coordinator.blockReason(forSource: sourceID, ownStart: Self.ownStart) == .remoteDevice,
            "Eine fremde Wiedergabe sperrt auch einen laufenden Transfer."
        )

        // Die eigene Sperre gewinnt den Grund.
        await coordinator.beginPlaybackHold(sourceID: sourceID)
        #expect(await coordinator.blockReason(forSource: sourceID, ownStart: nil) == .ownPlayback)
        await coordinator.endPlaybackHold(sourceID: sourceID)
        #expect(await coordinator.blockReason(forSource: sourceID, ownStart: nil) == .remoteDevice)

        // Ende der Belegung: Nichts sperrt mehr, sofort — ohne dass irgendein Wecker feuern musste.
        await coordinator.remoteOccupancyChanged(snapshot(revision: 2))
        #expect(await coordinator.blockReason(forSource: sourceID, ownStart: nil) == nil)
        #expect(await coordinator.blockReason(forSource: nil, ownStart: nil) == nil)
    }

    @Test func anOlderRemoteSnapshotCannotRevertANewerOne() async throws {
        let harness = try newHarness()
        let task = Task { await harness.coordinator.run() }
        defer { harness.transport.finish(); task.cancel() }
        let sourceID = UUID()
        await harness.coordinator.networkClassChanged(.unrestricted)

        await harness.coordinator.remoteOccupancyChanged(snapshot(revision: 2))
        // Die ältere Aufnahme („es wird gespielt") kommt vertauscht danach an.
        await harness.coordinator.remoteOccupancyChanged(snapshot([occupant(sourceID)], revision: 1))

        let row = try await harness.enqueue(streamID: "film", sourceID: sourceID)
        await harness.coordinator.schedulePass()
        await waitUntil("Die Zeile läuft") {
            (try? await harness.snapshot(row.id))?.status == .downloading
        }
    }

    @Test func anExpiredRemotePresenceReleasesTheQueuedRowByItself() async throws {
        let harness = try newHarness()
        let task = Task { await harness.coordinator.run() }
        defer { harness.transport.finish(); task.cancel() }
        let sourceID = UUID()
        await harness.coordinator.networkClassChanged(.unrestricted)
        await harness.coordinator.remoteOccupancyChanged(snapshot([occupant(sourceID)], revision: 1))
        let armed = try #require(harness.deadlines.lastArmedDuration)
        #expect(abs(armed - 300) < 1, "Der Wecker steht auf das Verfallsdatum, nicht auf einen Takt.")

        let row = try await harness.enqueue(streamID: "film", sourceID: sourceID)
        await harness.coordinator.schedulePass()
        await expectQueued(row, in: harness)

        // Die Gegenstelle ist verstummt; es kommt keine weitere Aufnahme. Nur die Zeit vergeht.
        harness.clock.advance(by: .seconds(301))
        await harness.deadlines.fire()

        await waitUntil("Die Zeile läuft nach dem Verfall") {
            (try? await harness.snapshot(row.id))?.status == .downloading
        }
    }

    @Test func aRenewedRemotePresenceRearmsTheExpiryWithoutASchedulerPass() async throws {
        let harness = try newHarness()
        let task = Task { await harness.coordinator.run() }
        defer { harness.transport.finish(); task.cancel() }
        let sourceID = UUID()
        await harness.coordinator.networkClassChanged(.unrestricted)
        await harness.coordinator.remoteOccupancyChanged(snapshot([occupant(sourceID)], revision: 1))
        let row = try await harness.enqueue(streamID: "film", sourceID: sourceID)
        await harness.coordinator.schedulePass()
        let armedBefore = harness.deadlines.armedCount

        // Erneuerung alle zwei Minuten: dieselbe Belegung, späteres Verfallsdatum.
        await harness.coordinator.remoteOccupancyChanged(
            snapshot([occupant(sourceID, ttl: 600)], revision: 2)
        )
        #expect(harness.deadlines.armedCount == armedBefore + 1, "Genau ein neuer Wecker.")
        #expect(harness.deadlines.pendingCount == 1, "Der alte Wecker ist abbestellt, nichts stapelt sich.")
        #expect(abs((harness.deadlines.lastArmedDuration ?? 0) - 600) < 1)

        // Feuert der Wecker, ohne dass etwas verfallen ist, gibt es keinen Durchlauf: Die Zeile
        // bliebe auch bei einem Durchlauf stehen — der Wecker stellt sich aber neu und fällt nicht
        // aus.
        harness.clock.advance(by: .seconds(301))
        await harness.deadlines.fire()
        await expectQueued(row, in: harness)
        #expect(harness.deadlines.pendingCount == 1, "Der Wecker steht für das spätere Verfallsdatum neu.")
        #expect(await harness.transport.begunAttempts.isEmpty)

        harness.clock.advance(by: .seconds(300))
        await harness.deadlines.fire()
        await waitUntil("Die Zeile läuft nach dem späteren Verfall") {
            (try? await harness.snapshot(row.id))?.status == .downloading
        }
    }

    @Test func endingTheOwnHoldKeepsTheRowSuspendedWhileARemotePlaybackPersists() async throws {
        let fixture = try await running()
        let harness = fixture.harness
        defer { harness.transport.finish(); fixture.task.cancel() }
        await harness.transport.setResumable(fixture.attempt)

        await harness.coordinator.beginPlaybackHold(sourceID: fixture.sourceID)
        await waitUntil("Zeile wartet") {
            (try? await harness.snapshot(fixture.row.id))?.status == .suspended
        }
        await harness.coordinator.remoteOccupancyChanged(
            snapshot([occupant(fixture.sourceID)], revision: 1)
        )

        await harness.coordinator.endPlaybackHold(sourceID: fixture.sourceID)
        await harness.coordinator.schedulePass()
        let still = try #require(try await harness.snapshot(fixture.row.id))
        #expect(still.status == .suspended)
        #expect(still.suspensionReason == .ownPlayback, "Die eigene Sperre hatte den Grund gewonnen.")
        #expect(await harness.transport.begunAttempts == [fixture.attempt])

        await harness.coordinator.remoteOccupancyChanged(snapshot(revision: 2))
        await waitUntil("Die Zeile läuft wieder") {
            (try? await harness.snapshot(fixture.row.id))?.status == .downloading
        }
    }

}
