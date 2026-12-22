import Foundation
import IPTVModels
import Testing
@testable import IPTVSync
@testable import IPTVDownloads

/// Der dauerhafte Mobilfunk-Schalter gilt nicht nur für die sichtbare Queue: Auch ein bereits
/// vorbereiteter oder auf der WLAN-Sitzung geparkter Auftrag muss die neue Freigabe erhalten.
@Suite struct DownloadCellularPromotionTests {
    private struct AttemptNotStarted: Error {}

    private func startDownloading(
        _ harness: DownloadHarness, allowsCellular: Bool
    ) async throws -> (row: DownloadSnapshot, attempt: UUID) {
        let row = try await harness.enqueue(allowsCellular: allowsCellular)
        await harness.coordinator.networkClassChanged(.unrestricted)
        var attemptID: UUID?
        await waitUntil("Download startet") {
            guard let snapshot = try? await harness.snapshot(row.id),
                  snapshot.status == .downloading,
                  let attempt = snapshot.currentAttemptID else { return false }
            attemptID = attempt
            return true
        }
        guard let attempt = attemptID else { throw AttemptNotStarted() }
        return (row, attempt)
    }

    @Test func theCellularSettingPromotesAnActiveTransferOntoTheCellularPool() async throws {
        let harness = try DownloadHarness()
        let task = Task { await harness.coordinator.run() }
        defer { harness.transport.finish(); task.cancel() }

        let (row, firstAttempt) = try await startDownloading(harness, allowsCellular: false)

        // Der WLAN-Auftrag parkt auf dem teuren Pfad, weil niemandem eine Verdrängung hilft.
        await harness.coordinator.networkClassChanged(.expensive)
        let parked = try #require(try await harness.snapshot(row.id))
        #expect(parked.status == .downloading)
        #expect(parked.currentAttemptID == firstAttempt)
        #expect(parked.allowsCellular == false)

        // Der dauerhafte Schalter muss jetzt das Flag anheben UND den bereits laufenden
        // WLAN-Auftrag auf die Mobilfunk-Sitzung umziehen.
        await harness.coordinator.allowCellularForWaitingDownloads()
        let promoted = try #require(try await harness.snapshot(row.id))
        try #require(promoted.allowsCellular)

        await waitUntil("Die Zeile läuft auf dem Mobilfunk-Pool neu an") {
            guard let current = try? await harness.snapshot(row.id) else { return false }
            return current.status == .downloading && current.currentAttemptID != firstAttempt
        }
        #expect(await harness.transport.cancelledAttempts.contains(firstAttempt))
        let secondAttempt = try #require(try await harness.snapshot(row.id)?.currentAttemptID)
        #expect(await harness.transport.begunAttempts == [firstAttempt, secondAttempt])
    }

    @Test func theCellularSettingPromotesATransferDuringPreparation() async throws {
        let harness = try DownloadHarness()
        let row = try await harness.enqueue(allowsCellular: false)
        let attempt = UUID()
        _ = try await harness.registry.apply(.claimed(attemptID: attempt), to: row.id)

        await harness.coordinator.allowCellularForWaitingDownloads()

        let promoted = try #require(try await harness.snapshot(row.id))
        #expect(promoted.status == .preparing)
        #expect(promoted.allowsCellular)
    }
}
