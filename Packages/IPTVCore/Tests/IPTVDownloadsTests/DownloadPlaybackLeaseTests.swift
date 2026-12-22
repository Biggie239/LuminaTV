import Foundation
import Testing
import IPTVModels
@testable import IPTVSync
@testable import IPTVDownloads

/// Die Wiedergabe-Freigabe (`DownloadCoordinator.acquirePlaybackLease` / `releasePlaybackLease`):
/// Nur eine abgeschlossene Zeile kann eine Freigabe erwerben, eine aktive Freigabe blockiert das
/// Entfernen, und ihre Rückgabe macht das Entfernen wieder möglich.
@Suite struct DownloadPlaybackLeaseTests {

    private struct AttemptNotStarted: Error {}

    /// Bringt eine frisch angelegte Zeile bis in `downloading` und liefert sie samt
    /// Versuchskennung — der gemeinsame Vorlauf fast aller Tests hier.
    private func startDownloading(
        _ harness: DownloadHarness, streamID: String = "movie-1", allowsCellular: Bool = false
    ) async throws -> (row: DownloadSnapshot, attempt: UUID) {
        let row = try await harness.enqueue(streamID: streamID, allowsCellular: allowsCellular)
        await harness.coordinator.networkClassChanged(.unrestricted)
        var attemptID: UUID?
        await waitUntil("Download für \(streamID) startet") {
            guard let snapshot = try? await harness.snapshot(row.id),
                  snapshot.status == .downloading else { return false }
            attemptID = snapshot.currentAttemptID
            return true
        }
        guard let attempt = attemptID else { throw AttemptNotStarted() }
        return (row, attempt)
    }

    @Test func acquireOnANonCompletedRowIsUnavailable() async throws {
        let harness = try DownloadHarness()
        let task = Task { await harness.coordinator.run() }
        defer { harness.transport.finish(); task.cancel() }

        // Die Reihenfolge trägt hier Bedeutung: Es gibt genau einen Transfer-Platz, und der
        // Scheduler nimmt die ÄLTESTE startbare Zeile. Würde die wartende Zeile zuerst angelegt,
        // bekäme sie den Platz — und die zweite käme nie nach `downloading`.
        let (downloadingRow, _) = try await startDownloading(harness, streamID: "movie-1")
        let downloadingOutcome = await harness.coordinator.acquirePlaybackLease(id: downloadingRow.id)
        #expect(downloadingOutcome == .unavailable)

        let queued = try await harness.enqueue(streamID: "movie-2")
        let queuedOutcome = await harness.coordinator.acquirePlaybackLease(id: queued.id)
        #expect(queuedOutcome == .unavailable)
    }

    @Test func removeDuringActiveLeaseIsRejectedTyped() async throws {
        let harness = try DownloadHarness()
        let task = Task { await harness.coordinator.run() }
        defer { harness.transport.finish(); task.cancel() }

        let (row, attempt) = try await startDownloading(harness)
        try harness.stage(attempt)
        harness.transport.emit(.fileStaged(attemptID: attempt, containerExtension: "mp4"))
        await waitUntil("Zeile abgeschlossen") {
            (try? await harness.snapshot(row.id))?.status == .completed
        }

        let lease = await harness.coordinator.acquirePlaybackLease(id: row.id)
        guard case .acquired = lease else {
            Issue.record("Erwartete eine erworbene Freigabe, bekam \(lease)")
            return
        }

        let outcome = await harness.coordinator.remove(id: row.id)
        #expect(outcome == .rejectedPlaybackActive)
        #expect(try await harness.registry.download(id: row.id) != nil)
    }

    @Test func releaseMakesRemovalPossible() async throws {
        let harness = try DownloadHarness()
        let task = Task { await harness.coordinator.run() }
        defer { harness.transport.finish(); task.cancel() }

        let (row, attempt) = try await startDownloading(harness)
        try harness.stage(attempt)
        harness.transport.emit(.fileStaged(attemptID: attempt, containerExtension: "mp4"))
        await waitUntil("Zeile abgeschlossen") {
            (try? await harness.snapshot(row.id))?.status == .completed
        }

        _ = await harness.coordinator.acquirePlaybackLease(id: row.id)
        await harness.coordinator.releasePlaybackLease(id: row.id)

        let outcome = await harness.coordinator.remove(id: row.id)
        #expect(outcome == .done)
        #expect(try await harness.registry.download(id: row.id) == nil)
    }

    @Test func removingAnActiveDownloadWaitsForItsCancellationEvent() async throws {
        let harness = try DownloadHarness()
        let task = Task { await harness.coordinator.run() }
        defer { harness.transport.finish(); task.cancel() }

        let (row, attempt) = try await startDownloading(harness)
        await harness.transport.setEmitsCancellationEvent(false)

        let outcome = await harness.coordinator.remove(id: row.id)
        #expect(outcome == .done)
        #expect((try await harness.snapshot(row.id))?.status == .removing)

        harness.transport.emit(.taskCancelled(attemptID: attempt))
        await waitUntil("Löschabsicht nach Abbruch vollzogen") {
            (try? await harness.snapshot(row.id)) == nil
        }
    }

    @Test func removingAnActiveDownloadRecordsItsIntentBeforeAnImmediateCancellationEvent() async throws {
        let harness = try DownloadHarness()
        let task = Task { await harness.coordinator.run() }
        defer { harness.transport.finish(); task.cancel() }

        let (row, _) = try await startDownloading(harness)

        // Der Standardtransport sendet die Abbruchmeldung direkt aus `cancel`. Der Coordinator
        // muss die Löschabsicht bereits kennen, wenn er während dieses `await` wieder eintritt.
        #expect(await harness.coordinator.remove(id: row.id) == .done)
        await waitUntil("Sofortiger Abbruch entfernt die Zeile") {
            (try? await harness.snapshot(row.id)) == nil
        }
    }

    @Test func pendingRemovalCompletesAfterAPromotionFailure() async throws {
        let harness = try DownloadHarness { FailingFileStore(base: $0, promoteFailure: .storageUnavailable) }
        let task = Task { await harness.coordinator.run() }
        defer { harness.transport.finish(); task.cancel() }

        let (row, attempt) = try await startDownloading(harness)
        await harness.transport.setEmitsCancellationEvent(false)
        #expect(await harness.coordinator.remove(id: row.id) == .done)
        try harness.stage(attempt)
        harness.transport.emit(.fileStaged(attemptID: attempt, containerExtension: "mp4"))

        await waitUntil("Löschabsicht nach fehlgeschlagener Ablage vollzogen") {
            (try? await harness.snapshot(row.id)) == nil
        }
    }
}
