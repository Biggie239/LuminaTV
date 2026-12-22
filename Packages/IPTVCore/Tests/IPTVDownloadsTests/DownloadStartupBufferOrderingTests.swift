import Foundation
import Testing
import IPTVModels
@testable import IPTVSync
@testable import IPTVDownloads

/// Die Startgrenze hält Datenrettung, Folgestart und Systemquittung in genau dieser Reihenfolge.
@Suite struct DownloadStartupBufferOrderingTests {
    @Test func bufferedCompletionStartsItsSuccessorBeforeAcknowledgement() async throws {
        let harness = try DownloadHarness()
        let first = try await harness.enqueue(streamID: "buffered-first")
        let oldAttempt = UUID()
        try await harness.registry.apply(.claimed(attemptID: oldAttempt), to: first.id)
        let successor = try await harness.enqueue(streamID: "buffered-successor")
        await harness.coordinator.networkClassChanged(.unrestricted)
        try harness.stage(oldAttempt, byteCount: 3_000)
        harness.transport.emit(.fileStaged(attemptID: oldAttempt, containerExtension: "mp4"))
        harness.transport.emit(.backgroundEventsFinished(pool: .wifiOnly))

        let runTask = Task { await harness.coordinator.run() }
        await waitUntil("der Folgestart ist vor der Systemquittung erfolgt") {
            await harness.transport.calls.contains(.acknowledge(.wifiOnly))
        }
        harness.transport.finish()
        await runTask.value

        #expect(try await harness.snapshot(first.id)?.status == .completed)
        #expect(try await harness.snapshot(successor.id)?.status == .downloading)
        let calls = await harness.transport.calls
        let beginIndex = try #require(calls.firstIndex {
            if case .begin = $0 { return true }
            return false
        })
        let acknowledgementIndex = try #require(
            calls.firstIndex(of: .acknowledge(.wifiOnly))
        )
        #expect(beginIndex < acknowledgementIndex)
    }

    @Test func missingAttemptWithoutBufferedEvidenceRestartsAutomatically() async throws {
        let harness = try DownloadHarness()
        let row = try await harness.enqueue(streamID: "missing-without-evidence")
        let oldAttempt = UUID()
        try await harness.registry.apply(.claimed(attemptID: oldAttempt), to: row.id)
        await harness.coordinator.networkClassChanged(.unrestricted)

        let runTask = Task { await harness.coordinator.run() }
        await waitUntil("nach der Puffergrenze beginnt ein neuer Versuch") {
            !(await harness.transport.begunAttempts).isEmpty
        }
        harness.transport.finish()
        await runTask.value

        let restarted = try #require(try await harness.snapshot(row.id))
        #expect(restarted.status == .downloading)
        #expect(restarted.currentAttemptID != oldAttempt)
    }
}
