import Foundation
import os
import Testing
import IPTVModels
@testable import IPTVSync
@testable import IPTVDownloads

/// Fortsetzung von `DownloadPlaybackHoldTests` (B-859 PR 2): Fehlerwege und gemeinsame Pause.
extension DownloadPlaybackHoldTests {

    @Test func anUnreadableRegistryRefusesTheHoldAndLeavesNoCount() async throws {
        let fixture = try await running()
        let harness = fixture.harness
        defer { harness.transport.finish(); fixture.task.cancel() }
        await harness.registry.failNextAllReads(1)

        let granted = await harness.coordinator.beginPlaybackHold(sourceID: fixture.sourceID)

        #expect(granted == false)
        #expect(await harness.coordinator.isPlaybackHeld(fixture.sourceID) == false, "Kein Zähler bleibt zurück.")
        #expect(try await harness.snapshot(fixture.row.id)?.status == .downloading)
        #expect(await harness.transport.calls.contains(.suspend(fixture.attempt)) == false)
    }

    @Test func aFailedPersistenceRefusesTheHoldAndLeavesNoCount() async throws {
        let fixture = try await running()
        let harness = fixture.harness
        defer { harness.transport.finish(); fixture.task.cancel() }
        await harness.registry.failNextApplies(3)

        let granted = await harness.coordinator.beginPlaybackHold(sourceID: fixture.sourceID)

        #expect(granted == false)
        #expect(await harness.coordinator.isPlaybackHeld(fixture.sourceID) == false)
        #expect(await harness.transport.calls.contains(.suspend(fixture.attempt)) == false)
        #expect(try await harness.snapshot(fixture.row.id)?.status == .downloading)
    }

    @Test func aSecondAcquirerWaitsForTheSharedPauseToReachTheTransport() async throws {
        let fixture = try await running()
        let harness = fixture.harness
        defer { harness.transport.finish(); fixture.task.cancel() }
        let gate = TestSignal()
        await harness.transport.setCancelGate(gate)

        let first = Task { await harness.coordinator.beginPlaybackHold(sourceID: fixture.sourceID) }
        await waitUntil("Die erste Pause hängt vor dem Transport") {
            await harness.transport.isWaitingInCancel
        }
        // Die Absicht steht, der Abbruch ist aber noch nicht ausgelöst.
        #expect(try await harness.snapshot(fixture.row.id)?.status == .preempting)

        let secondDone = OSAllocatedUnfairLock(initialState: false)
        let second = Task { () -> Bool in
            let granted = await harness.coordinator.beginPlaybackHold(sourceID: fixture.sourceID)
            secondDone.withLock { $0 = true }
            return granted
        }
        for _ in 0..<200 { await Task.yield() }
        #expect(secondDone.withLock { $0 } == false, "`preempting` allein ist kein Beleg.")

        await gate.open()
        #expect(await first.value)
        #expect(await second.value)
        #expect(await harness.transport.calls.contains(.suspend(fixture.attempt)))

        // Zwei Erwerbe, zwei Freigaben: erst die zweite gibt die Quelle frei.
        await harness.coordinator.endPlaybackHold(sourceID: fixture.sourceID)
        #expect(await harness.coordinator.isPlaybackHeld(fixture.sourceID))
        await harness.coordinator.endPlaybackHold(sourceID: fixture.sourceID)
        #expect(await harness.coordinator.isPlaybackHeld(fixture.sourceID) == false)
    }
}
