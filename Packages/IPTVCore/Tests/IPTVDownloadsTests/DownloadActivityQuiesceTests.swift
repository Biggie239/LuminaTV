import Foundation
import IPTVModels
import Testing
@testable import IPTVDownloads
@testable import IPTVSync

/// Die Download-Fälle der Reset-Sperre (`ActivityQuiesce`). Aus `IPTVSyncTests/ActivityQuiesceTests`
/// herausgelöst (B-771), weil sie den `DownloadHarness` brauchen und der im Download-Testziel liegt.
@Suite struct DownloadActivityQuiesceTests {
    @Test func downloadRequestDoesNotEnqueueAfterEngage() async throws {
        let harness = try DownloadHarness()
        let gate = ActivityQuiesce()
        gate.engage()

        await ActivityQuiesce.$current.withValue(gate) {
            await #expect(throws: ActivityQuiesced.self) {
                _ = try await harness.coordinator.requestDownload(
                    DownloadRequest(
                        streamID: "movie-1",
                        sourceID: UUID(),
                        kind: .vod,
                        displayTitle: "Film"
                    )
                )
            }
        }
        #expect(try await harness.registry.all().isEmpty)
    }

    @Test func resetCancelDoesNotMarkTheSchedulerBroken() async throws {
        let harness = try DownloadHarness()
        let task = Task { await harness.coordinator.run() }
        defer { harness.transport.finish(); task.cancel() }
        _ = try await harness.startCellularDownload(on: .unrestricted)

        let gate = ActivityQuiesce()
        gate.engage()
        await ActivityQuiesce.$current.withValue(gate) {
            await harness.coordinator.cancelInFlightWork()
        }

        #expect(await harness.coordinator.eventPersistenceFailed == false)
        #expect(await harness.coordinator.activeAttempt == nil)
        #expect(await harness.coordinator.schedulerIsReady)
    }

    @Test func schedulerDoesNotStartAQueuedDownloadAfterEngage() async throws {
        let harness = try DownloadHarness()
        let gate = ActivityQuiesce()
        try await ActivityQuiesce.$current.withValue(gate) {
            let task = Task { await harness.coordinator.run() }
            defer { harness.transport.finish(); task.cancel() }
            let row = try await harness.enqueue(streamID: "movie-1")
            gate.engage()

            await harness.coordinator.networkClassChanged(.unrestricted)
            await harness.coordinator.schedulePass()

            let snapshot = try #require(try await harness.snapshot(row.id))
            #expect(snapshot.status == .queued)
            #expect(await harness.transport.begunAttempts.isEmpty)
        }
    }
}
