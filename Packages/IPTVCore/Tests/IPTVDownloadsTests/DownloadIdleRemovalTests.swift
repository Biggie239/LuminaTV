import Foundation
import Testing
import IPTVModels
@testable import IPTVSync
@testable import IPTVDownloads

@Suite struct DownloadIdleRemovalTests {

    @Test("removeIfIdle entfernt nur ruhende Zustände und meldet ihre Artefakte")
    func registryRemovesIdleRows() async throws {
        let registry = DownloadRegistry(modelContainer: try makeDownloadContainer())

        let completed = try await makeCompletedRow(in: registry)
        let completedResult = try await registry.removeIfIdle(id: completed.id)
        #expect(completedResult.accepted)
        #expect(completedResult.storedFilePathsToRemove.count == 1)
        #expect(try await registry.download(id: completed.id) == nil)

        let failed = try await registry.enqueue(
            streamID: "failed", sourceID: UUID(), kind: .series, displayTitle: "Failed"
        )
        _ = try await registry.apply(.sourceUnavailable, to: failed.id)
        let failedResult = try await registry.removeIfIdle(id: failed.id)
        #expect(failedResult.accepted)
        #expect(try await registry.download(id: failed.id) == nil)
    }

    @Test("removeIfIdle weist aktive Zeilen unverändert ab")
    func registryRejectsEveryActiveStatus() async throws {
        let registry = DownloadRegistry(modelContainer: try makeDownloadContainer())
        let rows = try await makeActiveRows(in: registry)

        for row in rows {
            let before = try #require(try await registry.download(id: row.id))
            let result = try await registry.removeIfIdle(id: row.id)
            #expect(!result.accepted)
            #expect(result.rejection == .notApplicable)
            #expect(try await registry.download(id: row.id) == before)
        }
    }

    @Test("Interrupted mit currentAttemptID wird als Staging-Cleanup ruhend entfernt")
    func interruptedAttemptIsCleanupOrderNotActiveBlocker() async throws {
        let registry = DownloadRegistry(modelContainer: try makeDownloadContainer())
        let row = try await registry.enqueue(
            streamID: "interrupted", sourceID: UUID(), kind: .series, displayTitle: "Interrupted"
        )
        let attemptID = UUID()
        _ = try await registry.apply(.claimed(attemptID: attemptID), to: row.id)
        _ = try await registry.apply(.taskStarted(attemptID: attemptID, expectedByteCount: 10), to: row.id)
        _ = try await registry.apply(
            .reconciledTaskMissing(attemptID: attemptID), to: row.id
        )

        let interrupted = try #require(try await registry.download(id: row.id))
        #expect(interrupted.status == .interrupted)
        #expect(interrupted.currentAttemptID == attemptID)

        let result = try await registry.removeIfIdle(id: row.id)
        #expect(result.accepted)
        #expect(result.stagedAttemptIDsToRemove == [attemptID])
        #expect(result.storedFilePathsToRemove.isEmpty)
        #expect(try await registry.download(id: row.id) == nil)
    }

    @Test("Der Coordinator nutzt den ruhenden Löschpfad ohne Transport-Abbruch")
    func coordinatorSettlesIdleRemovalWithoutCancellation() async throws {
        let harness = try DownloadHarness()
        let sourceID = UUID()
        let row = try await harness.registry.enqueue(
            streamID: "series-completed", sourceID: sourceID, kind: .series,
            displayTitle: "Completed", containerExtension: "mp4"
        )
        let attemptID = UUID()
        _ = try await harness.registry.apply(.claimed(attemptID: attemptID), to: row.id)
        _ = try await harness.registry.apply(
            .taskStarted(attemptID: attemptID, expectedByteCount: 10), to: row.id
        )
        _ = try await harness.registry.apply(
            .fileStaged(attemptID: attemptID, containerExtension: "mp4"), to: row.id
        )
        let path = try #require(try await harness.snapshot(row.id)?.relativeFilePath)
        try harness.stage(attemptID, byteCount: 10)
        _ = try harness.fileStore.promote(
            attemptID: attemptID, to: path, expectedByteCount: 10
        )
        _ = try await harness.registry.apply(.stored(attemptID: attemptID, byteCount: 10), to: row.id)

        #expect(await harness.coordinator.removeIfIdle(id: row.id) == .done)
        #expect(try await harness.snapshot(row.id) == nil)
        #expect(!harness.fileStore.storedFileExists(relativeFilePath: path))
        #expect(await harness.transport.cancelledAttempts.isEmpty)
    }

    @Test("Playback-Lease schützt removeIfIdle wie den breiten Löschpfad")
    func coordinatorRejectsRemovalDuringPlaybackLease() async throws {
        let harness = try DownloadHarness()
        let row = try await makeCompletedRow(in: harness)
        let path = try #require(try await harness.snapshot(row.id)?.relativeFilePath)

        guard case .acquired = await harness.coordinator.acquirePlaybackLease(id: row.id) else {
            Issue.record("Die fertige Zeile muss eine Wiedergabe-Lease erhalten.")
            return
        }
        #expect(
            await harness.coordinator.removeIfIdle(id: row.id) == .rejectedPlaybackActive
        )
        await harness.coordinator.releasePlaybackLease(id: row.id)
        #expect(await harness.coordinator.removeIfIdle(id: row.id) == .done)
        #expect(!harness.fileStore.storedFileExists(relativeFilePath: path))
    }

    private func makeCompletedRow(in harness: DownloadHarness) async throws -> DownloadSnapshot {
        let row = try await harness.registry.enqueue(
            streamID: "completed-\(UUID().uuidString)", sourceID: UUID(),
            kind: .series, displayTitle: "Completed", containerExtension: "mp4"
        )
        let attemptID = UUID()
        _ = try await harness.registry.apply(.claimed(attemptID: attemptID), to: row.id)
        _ = try await harness.registry.apply(
            .taskStarted(attemptID: attemptID, expectedByteCount: 10), to: row.id
        )
        _ = try await harness.registry.apply(
            .fileStaged(attemptID: attemptID, containerExtension: "mp4"), to: row.id
        )
        let path = try #require(try await harness.snapshot(row.id)?.relativeFilePath)
        try harness.stage(attemptID, byteCount: 10)
        _ = try harness.fileStore.promote(
            attemptID: attemptID, to: path, expectedByteCount: 10
        )
        _ = try await harness.registry.apply(.stored(attemptID: attemptID, byteCount: 10), to: row.id)
        return try #require(try await harness.snapshot(row.id))
    }

    private func makeCompletedRow(
        in registry: DownloadRegistry,
        sourceID: UUID = UUID()
    ) async throws -> DownloadSnapshot {
        let row = try await registry.enqueue(
            streamID: "completed-\(UUID().uuidString)", sourceID: sourceID,
            kind: .series, displayTitle: "Completed", containerExtension: "mp4"
        )
        let attemptID = UUID()
        _ = try await registry.apply(.claimed(attemptID: attemptID), to: row.id)
        _ = try await registry.apply(
            .taskStarted(attemptID: attemptID, expectedByteCount: 10), to: row.id
        )
        _ = try await registry.apply(
            .fileStaged(attemptID: attemptID, containerExtension: "mp4"), to: row.id
        )
        _ = try await registry.apply(.stored(attemptID: attemptID, byteCount: 10), to: row.id)
        return try #require(try await registry.download(id: row.id))
    }

    private func makeActiveRows(in registry: DownloadRegistry) async throws -> [DownloadSnapshot] {
        let queued = try await registry.enqueue(
            streamID: "queued", sourceID: UUID(), kind: .series, displayTitle: "Queued"
        )

        return try await [
            queued,
            try await makePreparingRow(in: registry),
            try await makeDownloadingRow(in: registry),
            try await makeFinishingRow(in: registry),
            try await makePreemptingRow(in: registry),
            try await makeCancellingRow(in: registry),
            try await makeRemovingRow(in: registry)
        ].asyncMap { try #require(await registry.download(id: $0.id)) }
    }

    private func makePreparingRow(in registry: DownloadRegistry) async throws -> DownloadSnapshot {
        let row = try await registry.enqueue(
            streamID: "preparing", sourceID: UUID(), kind: .series, displayTitle: "Preparing"
        )
        _ = try await registry.apply(.claimed(attemptID: UUID()), to: row.id)
        return row
    }

    private func makeDownloadingRow(in registry: DownloadRegistry) async throws -> DownloadSnapshot {
        let row = try await makePreparingRow(in: registry)
        let attemptID = try #require(try await registry.download(id: row.id)?.currentAttemptID)
        _ = try await registry.apply(
            .taskStarted(attemptID: attemptID, expectedByteCount: 10), to: row.id
        )
        return row
    }

    private func makeFinishingRow(in registry: DownloadRegistry) async throws -> DownloadSnapshot {
        let row = try await makeDownloadingRow(in: registry)
        let attemptID = try #require(try await registry.download(id: row.id)?.currentAttemptID)
        _ = try await registry.apply(
            .fileStaged(attemptID: attemptID, containerExtension: "mp4"), to: row.id
        )
        return row
    }

    private func makePreemptingRow(in registry: DownloadRegistry) async throws -> DownloadSnapshot {
        let row = try await makeDownloadingRow(in: registry)
        let attemptID = try #require(try await registry.download(id: row.id)?.currentAttemptID)
        _ = try await registry.apply(
            .preemptionRequested(attemptID: attemptID), to: row.id
        )
        return row
    }

    private func makeCancellingRow(in registry: DownloadRegistry) async throws -> DownloadSnapshot {
        let row = try await makeDownloadingRow(in: registry)
        _ = try await registry.apply(.userRequestedCancel, to: row.id)
        return row
    }

    private func makeRemovingRow(in registry: DownloadRegistry) async throws -> DownloadSnapshot {
        let row = try await makeDownloadingRow(in: registry)
        _ = try await registry.apply(.userRequestedRemove, to: row.id)
        return row
    }
}

private extension Array {
    func asyncMap<T>(_ transform: (Element) async throws -> T) async throws -> [T] {
        var result: [T] = []
        result.reserveCapacity(count)
        for element in self {
            result.append(try await transform(element))
        }
        return result
    }
}
