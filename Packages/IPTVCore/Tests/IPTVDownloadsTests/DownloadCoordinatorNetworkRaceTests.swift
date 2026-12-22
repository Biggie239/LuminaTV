import Foundation
import Testing
import IPTVModels
@testable import IPTVSync
@testable import IPTVDownloads

@Suite struct DownloadCoordinatorNetworkRaceTests {
    @Test func aWiFiOnlyResolutionDeniedAfterANetworkChangeIsRequeued() async throws {
        let harness = try DownloadHarness()
        let task = Task { await harness.coordinator.run() }
        defer { harness.transport.finish(); task.cancel() }

        let row = try await harness.enqueue(allowsCellular: false)
        let gate = TestSignal()
        await harness.resolver.setGate(gate)
        await harness.resolver.setResult(.failure(.network(.dataNotAllowed)))

        async let starting: Void = harness.coordinator.networkClassChanged(.unrestricted)
        await waitUntil("Auflösung für WLAN-Auftrag läuft") { await harness.resolver.callCount == 1 }
        await harness.coordinator.networkClassChanged(.expensive)
        await gate.open()
        _ = await starting

        await waitUntil("Mobilfunkgesperrter Auftrag wartet erneut") {
            guard let snapshot = try? await harness.snapshot(row.id) else { return false }
            return snapshot.status == .queued
        }
        let requeued = try #require(try await harness.snapshot(row.id))
        #expect(requeued.failureReason == nil)
        #expect(await harness.transport.begunAttempts.isEmpty)
    }

    @Test func aSupersededNetworkPassRequeuesItsClaimBeforeStartingYoungerWork() async throws {
        let harness = try DownloadHarness()
        let task = Task { await harness.coordinator.run() }
        defer { harness.transport.finish(); task.cancel() }

        let wifiOnly = try await harness.enqueue(streamID: "wifi-first", allowsCellular: false)
        let cellular = try await harness.enqueue(streamID: "cellular-second", allowsCellular: true)
        let gate = TestSignal()
        await harness.resolver.setGate(gate)

        async let starting: Void = harness.coordinator.networkClassChanged(.expensive)
        await waitUntil("Jüngerer Mobilfunk-Auftrag wurde beansprucht") {
            await harness.resolver.callCount == 1
        }
        await harness.coordinator.networkClassChanged(.unrestricted)
        await gate.open()
        _ = await starting

        await waitUntil("Älterer WLAN-Auftrag startet nach dem Netzwechsel") {
            (try? await harness.snapshot(wifiOnly.id))?.status == .downloading
        }
        let requeuedCellular = try #require(try await harness.snapshot(cellular.id))
        #expect(requeuedCellular.status == .queued)
        #expect(requeuedCellular.currentAttemptID != nil)
    }
}
