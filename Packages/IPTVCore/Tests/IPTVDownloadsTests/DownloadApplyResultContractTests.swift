import Foundation
import Testing
import IPTVModels
@testable import IPTVSync
@testable import IPTVDownloads

@Suite struct DownloadApplyResultContractTests {
    private func makeDownloadingRow(
        in registry: DownloadRegistry,
        attemptID: UUID,
        expectedByteCount: Int64 = 1_000
    ) async throws -> DownloadSnapshot {
        let row = try await registry.enqueue(
            streamID: "apply-result", sourceID: UUID(), kind: .vod,
            displayTitle: "Ergebnisvertrag", containerExtension: "mp4"
        )
        _ = try await registry.apply(.claimed(attemptID: attemptID), to: row.id)
        _ = try await registry.apply(
            .taskStarted(attemptID: attemptID, expectedByteCount: expectedByteCount), to: row.id
        )
        return row
    }

    @Test("Ein Abschluss nennt genau die konkrete Promotion und keinen Löschauftrag")
    func stagedCompletionProducesOnlyAConcretePromotion() async throws {
        let registry = DownloadRegistry(modelContainer: try makeDownloadContainer())
        let attemptID = UUID()
        let row = try await makeDownloadingRow(in: registry, attemptID: attemptID)

        let result = try await registry.apply(
            .fileStaged(attemptID: attemptID, containerExtension: "mkv"), to: row.id
        )
        let relativeFilePath = try #require(result.snapshot?.relativeFilePath)

        #expect(result.stagedFilesToPromote == [DownloadStagedFilePromotion(
            attemptID: attemptID,
            relativeFilePath: relativeFilePath,
            expectedByteCount: 1_000
        )])
        #expect(result.stagedAttemptIDsToRemove.isEmpty)
        #expect(result.storedFilePathsToRemove.isEmpty)
        #expect(result.attemptIDsToCancel.isEmpty)
    }

    @Test("Ein Ablagefehler nennt beide konkreten Dateien, aber keine Promotion")
    func failedStorageProducesOnlyConcreteRemovalOrders() async throws {
        let registry = DownloadRegistry(modelContainer: try makeDownloadContainer())
        let attemptID = UUID()
        let row = try await makeDownloadingRow(in: registry, attemptID: attemptID)
        let staged = try await registry.apply(
            .fileStaged(attemptID: attemptID, containerExtension: "mp4"), to: row.id
        )
        let relativeFilePath = try #require(staged.snapshot?.relativeFilePath)

        let result = try await registry.apply(
            .storeFailed(attemptID: attemptID, reason: .storageUnavailable), to: row.id
        )

        #expect(result.stagedFilesToPromote.isEmpty)
        #expect(result.stagedAttemptIDsToRemove == [attemptID])
        #expect(result.storedFilePathsToRemove == [relativeFilePath])
        #expect(result.attemptIDsToCancel.isEmpty)
    }

    @Test("Eine Abbruchabsicht nennt den Systemauftrag, aber keine Datei")
    func cancellationProducesOnlyAConcreteTransportOrder() async throws {
        let registry = DownloadRegistry(modelContainer: try makeDownloadContainer())
        let attemptID = UUID()
        let row = try await makeDownloadingRow(in: registry, attemptID: attemptID)

        let result = try await registry.apply(.userRequestedCancel, to: row.id)

        #expect(result.stagedFilesToPromote.isEmpty)
        #expect(result.stagedAttemptIDsToRemove.isEmpty)
        #expect(result.storedFilePathsToRemove.isEmpty)
        #expect(result.attemptIDsToCancel == [attemptID])
    }

    @Test("Der Coordinator führt einen konkreten Enddatei-Löschauftrag aus")
    func coordinatorConsumesTheConcreteStoredFileRemovalOrder() async throws {
        let harness = try DownloadHarness()
        let attemptID = UUID()
        try harness.stage(attemptID, byteCount: 700)
        let relativeFilePath = DownloadFileName(
            attemptID: attemptID, containerExtension: "mp4"
        ).value
        _ = try harness.fileStore.promote(
            attemptID: attemptID, to: relativeFilePath, expectedByteCount: 700
        )
        #expect(harness.fileStore.storedFileExists(relativeFilePath: relativeFilePath))

        let result = DownloadApplyResult(
            accepted: true,
            rejection: nil,
            storedFilePathsToRemove: [relativeFilePath],
            snapshot: nil,
            fromStatus: .completed
        )
        await harness.coordinator.settle(result)

        #expect(harness.fileStore.storedFileExists(relativeFilePath: relativeFilePath) == false)
    }

    @Test("Der Coordinator verschiebt ausschließlich den konkreten Promotionsauftrag")
    func coordinatorConsumesTheConcretePromotionOrder() async throws {
        let harness = try DownloadHarness()
        let attemptID = UUID()
        let row = try await makeDownloadingRow(
            in: harness.registry, attemptID: attemptID, expectedByteCount: 900
        )
        try harness.stage(attemptID, byteCount: 900)
        let result = try await harness.registry.apply(
            .fileStaged(attemptID: attemptID, containerExtension: "mp4"), to: row.id
        )

        #expect(await harness.coordinator.finishStorage(result))

        let completed = try #require(try await harness.snapshot(row.id))
        #expect(completed.status == .completed)
        let relativeFilePath = try #require(completed.relativeFilePath)
        #expect(harness.fileStore.storedByteCount(relativeFilePath: relativeFilePath) == 900)
    }
}
