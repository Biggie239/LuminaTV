import Foundation
import Synchronization
import Testing
import IPTVModels
@testable import IPTVSync
@testable import IPTVDownloads

/// Die Ereignistür muss Zustellung und Leitungswechsel als eine einzige Ordnung behandeln.
@Suite struct DownloadTransportEventPipelineTests {
    @Test func deliveryKeepsBoundaryLockedUntilEventIsEnqueued() async {
        let pipeline = DownloadTransportEventPipeline()
        let previousEvents = pipeline.events
        let attemptID = UUID()

        let boundaryWasLocked = pipeline.withCurrentContinuation { continuation in
            let boundaryWasAvailable = pipeline.state.withLockIfAvailable { _ in true } ?? false
            _ = continuation.yield(.taskCancelled(attemptID: attemptID))
            return !boundaryWasAvailable
        }
        pipeline.prepareForNewConsumer()

        #expect(boundaryWasLocked)
        #expect(await receivedAttemptIDs(in: previousEvents) == [attemptID])
    }

    private func receivedAttemptIDs(
        in events: AsyncStream<DownloadTransportEvent>
    ) async -> [UUID] {
        var result: [UUID] = []
        for await event in events {
            guard case let .taskCancelled(attemptID) = event else { continue }
            result.append(attemptID)
        }
        return result
    }
}
