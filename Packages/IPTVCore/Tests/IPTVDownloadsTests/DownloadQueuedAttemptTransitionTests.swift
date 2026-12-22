import Foundation
import Testing
import IPTVModels
@testable import IPTVSync
@testable import IPTVDownloads

/// Die Tabellenzusagen der vorübergehend versuchsgebundenen Warteschlange (B-641).
@Suite struct DownloadQueuedAttemptTransitionTests {
    private let attempt = UUID()

    private func accepted(
        _ status: DownloadStatus, _ event: DownloadEvent
    ) -> DownloadTransitionOutcome? {
        guard case let .accepted(outcome) = DownloadTransition.outcome(
            from: status, currentAttemptID: attempt, event: event
        ) else { return nil }
        return outcome
    }

    @Test func missingPreparingTaskRequeuesWithoutReleasingItsAttempt() {
        let outcome = accepted(.preparing, .reconciledTaskMissing(attemptID: attempt))
        #expect(outcome?.nextStatus == .queued)
        #expect(outcome?.attemptAction == .keep)
    }

    @Test func missingPreemptingTaskRequeuesWithoutReleasingItsAttempt() {
        let outcome = accepted(.preempting, .reconciledTaskMissing(attemptID: attempt))
        #expect(outcome?.nextStatus == .queued)
        #expect(outcome?.attemptAction == .keep)
    }

    @Test func queuedAttemptAcceptsItsBufferedCompletion() {
        let outcome = accepted(
            .queued, .fileStaged(attemptID: attempt, containerExtension: "mp4")
        )
        #expect(outcome?.nextStatus == .finishing)
        #expect(outcome?.attemptAction == .keep)
    }

    @Test func replacingTheReconcileAttemptDropsItsOldAddressMarker() async throws {
        let harness = try DownloadHarness()
        let row = try await harness.enqueue(allowsCellular: true)
        _ = try await harness.registry.apply(.claimed(attemptID: attempt), to: row.id)
        _ = try await harness.registry.apply(
            .startWillUseSynthesizedAddress(attemptID: attempt), to: row.id
        )

        let waiting = try await harness.registry.apply(
            .reconciledTaskMissing(attemptID: attempt), to: row.id
        )
        #expect(waiting.snapshot?.currentAttemptID == attempt)
        #expect(waiting.snapshot?.cellularSynthesized == true)

        let replacement = try await harness.registry.apply(
            .claimed(attemptID: UUID()), to: row.id
        )
        #expect(replacement.snapshot?.cellularSynthesized == false)
    }
}
