import Foundation
import SwiftData
import Testing
import IPTVModels
@testable import IPTVSync
@testable import IPTVDownloads

@Suite struct DownloadUnifiedRegistryTests {
    enum ReplacementState: CaseIterable, Sendable, CustomTestStringConvertible {
        case queued
        case preparing
        case downloading
        case preempting
        case cancelling

        var testDescription: String { String(describing: self) }

        var visibleStatus: DownloadStatus {
            switch self {
            case .queued: .queued
            case .preparing: .preparing
            case .downloading: .downloading
            case .preempting: .preempting
            case .cancelling: .cancelling
            }
        }
    }

    @Test("Anlegen erzeugt eine Elternzeile mit genau einem aktuellen Versuch")
    func enqueueCreatesOneCurrentAttempt() async throws {
        let container = try makeDownloadContainer()
        let registry = DownloadRegistry(modelContainer: container)

        let snapshot = try await registry.enqueue(
            streamID: "movie", sourceID: UUID(), kind: .vod, displayTitle: "Film"
        )
        let context = ModelContext(container)
        let downloads = try context.fetch(FetchDescriptor<OfflineDownload>())
        let attempts = try context.fetch(FetchDescriptor<DownloadAttempt>())

        #expect(downloads.count == 1)
        #expect(attempts.count == 1)
        #expect(downloads[0].currentAttemptID == attempts[0].attemptID)
        #expect(snapshot.currentAttemptID == attempts[0].attemptID)
        #expect(snapshot.status == .queued)
    }

    @Test("Ein Kaltstartversuch bleibt als echte ältere Versuchszeile erhalten")
    func replacementKeepsTheAwaitingAttemptAsARow() async throws {
        let container = try makeDownloadContainer()
        let registry = DownloadRegistry(modelContainer: container)
        let row = try await registry.enqueue(
            streamID: "movie", sourceID: UUID(), kind: .vod, displayTitle: "Film"
        )
        let first = UUID()
        _ = try await registry.apply(.claimed(attemptID: first), to: row.id)
        _ = try await registry.apply(.reconciledTaskMissing(attemptID: first), to: row.id)

        let claimed = try #require(
            try await registry.claimNextRunnable(networkClass: .unrestricted).claimedRow
        )
        let context = ModelContext(container)
        let attempts = try context.fetch(FetchDescriptor<DownloadAttempt>())

        #expect(attempts.count == 2)
        #expect(attempts.first(where: { $0.attemptID == first })?.status == .queued)
        #expect(claimed.currentAttemptID != first)
        #expect(claimed.retainedAttemptIDs == [first])
    }

    @Test("Ein später Altabschluss wird über dieselbe Versuchstür zum Kandidaten")
    func lateOlderCompletionBecomesCurrentCandidate() async throws {
        let registry = DownloadRegistry(modelContainer: try makeDownloadContainer())
        let row = try await registry.enqueue(
            streamID: "movie", sourceID: UUID(), kind: .vod, displayTitle: "Film"
        )
        let first = UUID()
        _ = try await registry.apply(.claimed(attemptID: first), to: row.id)
        _ = try await registry.apply(.reconciledTaskMissing(attemptID: first), to: row.id)
        let replacement = try #require(
            try await registry.claimNextRunnable(networkClass: .unrestricted).claimedRow
        )

        let result = try await registry.apply(
            .fileStaged(attemptID: first, containerExtension: "mp4"), to: row.id
        )

        #expect(result.accepted)
        #expect(result.snapshot?.status == .finishing)
        #expect(result.snapshot?.currentAttemptID == first)
        #expect(result.snapshot?.retainedAttemptIDs == Set(
            [replacement.currentAttemptID].compactMap { $0 }
        ))
        #expect(result.stagedFilesToPromote.first?.attemptID == first)
    }

    @Test("Eine fremde aktuelle Kennung lässt keinen Schreibvorgang passieren")
    func invalidCurrentAttemptRollsBackTheWrite() async throws {
        let container = try makeDownloadContainer()
        let registry = DownloadRegistry(modelContainer: container)
        let row = try await registry.enqueue(
            streamID: "movie", sourceID: UUID(), kind: .vod, displayTitle: "Film"
        )
        let context = ModelContext(container)
        let download = try #require(context.fetch(FetchDescriptor<OfflineDownload>()).first)
        download.currentAttemptID = UUID()
        try context.save()

        await #expect(throws: DownloadRegistryError.invalidCurrentAttempt) {
            _ = try await registry.apply(.userRequestedCancel, to: row.id)
        }
    }

    @Test("Ein Kaltstart nimmt die bereits vorgemerkte Datei erneut in die Endablage")
    func reconcileResumesTheStoredPromotionOrder() async throws {
        let registry = DownloadRegistry(modelContainer: try makeDownloadContainer())
        let row = try await registry.enqueue(
            streamID: "movie", sourceID: UUID(), kind: .vod, displayTitle: "Film"
        )
        let attemptID = UUID()
        _ = try await registry.apply(.claimed(attemptID: attemptID), to: row.id)
        _ = try await registry.apply(
            .fileStaged(attemptID: attemptID, containerExtension: "mp4"), to: row.id
        )

        let resumed = try await registry.apply(
            .reconciledStagedFilePresent(attemptID: attemptID), to: row.id
        )

        #expect(resumed.accepted)
        #expect(resumed.stagedFilesToPromote.first?.attemptID == attemptID)
        #expect(resumed.snapshot?.status == .finishing)
    }

    @Test("Eine verspätete Datei des abgebrochenen Verlierers wird nach dem Sieg verworfen")
    func lateLosingFileIsDiscardedAfterWinnerCompleted() async throws {
        let registry = DownloadRegistry(modelContainer: try makeDownloadContainer())
        let row = try await registry.enqueue(
            streamID: "movie", sourceID: UUID(), kind: .vod, displayTitle: "Film"
        )
        let winner = UUID()
        _ = try await registry.apply(.claimed(attemptID: winner), to: row.id)
        _ = try await registry.apply(.reconciledTaskMissing(attemptID: winner), to: row.id)
        let loser = try #require(
            try await registry.claimNextRunnable(networkClass: .unrestricted)
                .claimedRow?.currentAttemptID
        )
        _ = try await registry.apply(
            .taskStarted(attemptID: loser, expectedByteCount: 4_000), to: row.id
        )
        _ = try await registry.apply(
            .fileStaged(attemptID: winner, containerExtension: "mp4"), to: row.id
        )
        _ = try await registry.apply(.stored(attemptID: winner, byteCount: 4_000), to: row.id)

        let lateLoser = try await registry.apply(
            .fileStaged(attemptID: loser, containerExtension: "mp4"), to: row.id
        )

        #expect(lateLoser.accepted)
        #expect(lateLoser.snapshot?.status == .completed)
        #expect(lateLoser.snapshot?.currentAttemptID == winner)
        #expect(lateLoser.snapshot?.retainedAttemptIDs.isEmpty == true)
        #expect(lateLoser.stagedFilesToPromote.isEmpty)
        #expect(lateLoser.stagedAttemptIDsToRemove == [loser])
    }

    @Test(
        "Ein gescheiterter Altdatei-Kandidat stellt den echten Ersatz samt Zustand wieder her",
        arguments: ReplacementState.allCases
    )
    func failedOlderCandidateRestoresExactReplacementState(
        _ replacementState: ReplacementState
    ) async throws {
        let registry = DownloadRegistry(modelContainer: try makeDownloadContainer())
        let row = try await registry.enqueue(
            streamID: "movie-\(replacementState.testDescription)", sourceID: UUID(),
            kind: .vod, displayTitle: "Film"
        )
        let candidate = UUID()
        _ = try await registry.apply(.claimed(attemptID: candidate), to: row.id)
        _ = try await registry.apply(.reconciledTaskMissing(attemptID: candidate), to: row.id)
        let replacement = try #require(
            try await registry.claimNextRunnable(networkClass: .unrestricted)
                .claimedRow?.currentAttemptID
        )
        switch replacementState {
        case .queued:
            _ = try await registry.apply(
                .reconciledTaskMissing(attemptID: replacement), to: row.id
            )
        case .preparing:
            break
        case .downloading:
            _ = try await registry.apply(
                .taskStarted(attemptID: replacement, expectedByteCount: 4_000), to: row.id
            )
        case .preempting:
            _ = try await registry.apply(
                .taskStarted(attemptID: replacement, expectedByteCount: 4_000), to: row.id
            )
            _ = try await registry.apply(
                .preemptionRequested(attemptID: replacement), to: row.id
            )
        case .cancelling:
            _ = try await registry.apply(
                .taskStarted(attemptID: replacement, expectedByteCount: 4_000), to: row.id
            )
            _ = try await registry.apply(.userRequestedCancel, to: row.id)
        }
        _ = try await registry.apply(
            .fileStaged(attemptID: candidate, containerExtension: "mp4"), to: row.id
        )

        let failedCandidate = try await registry.apply(
            .storeFailed(attemptID: candidate, reason: .storageUnavailable), to: row.id
        )

        #expect(failedCandidate.accepted)
        #expect(failedCandidate.snapshot?.currentAttemptID == replacement)
        #expect(failedCandidate.snapshot?.status == replacementState.visibleStatus)
        #expect(failedCandidate.snapshot?.retainedAttemptIDs.isEmpty == true)
        #expect(failedCandidate.stagedAttemptIDsToRemove == [candidate])
    }

    @Test("Auch eine beim Kaltstart fehlende Kandidatendatei stellt den Ersatz exakt wieder her")
    func missingCandidateFileRestoresExactReplacement() async throws {
        let registry = DownloadRegistry(modelContainer: try makeDownloadContainer())
        let row = try await registry.enqueue(
            streamID: "movie-missing-candidate", sourceID: UUID(),
            kind: .vod, displayTitle: "Film"
        )
        let candidate = UUID()
        _ = try await registry.apply(.claimed(attemptID: candidate), to: row.id)
        _ = try await registry.apply(.reconciledTaskMissing(attemptID: candidate), to: row.id)
        let replacement = try #require(
            try await registry.claimNextRunnable(networkClass: .unrestricted)
                .claimedRow?.currentAttemptID
        )
        _ = try await registry.apply(
            .taskStarted(attemptID: replacement, expectedByteCount: 4_000), to: row.id
        )
        _ = try await registry.apply(
            .fileStaged(attemptID: candidate, containerExtension: "mp4"), to: row.id
        )

        let missingCandidate = try await registry.apply(
            .reconciledStagedFileMissing(attemptID: candidate), to: row.id
        )

        #expect(missingCandidate.accepted)
        #expect(missingCandidate.snapshot?.currentAttemptID == replacement)
        #expect(missingCandidate.snapshot?.status == .downloading)
        #expect(missingCandidate.snapshot?.retainedAttemptIDs.isEmpty == true)
        #expect(missingCandidate.stagedAttemptIDsToRemove == [candidate])
    }

    @Test("Die exakte Ruecksprungkante eines Dateikandidaten ueberlebt den Kaltstart")
    func candidateFallbackPersistsAcrossColdStart() async throws {
        let directory = try makeTemporaryDirectory()
        let storeURL = directory.appending(path: "candidate-fallback.store")
        let rowID: UUID
        let candidate = UUID()
        let replacement: UUID

        do {
            let registry = DownloadRegistry(modelContainer: try makeDownloadContainer(at: storeURL))
            let row = try await registry.enqueue(
                streamID: "movie-persisted-candidate", sourceID: UUID(),
                kind: .vod, displayTitle: "Film"
            )
            rowID = row.id
            _ = try await registry.apply(.claimed(attemptID: candidate), to: row.id)
            _ = try await registry.apply(.reconciledTaskMissing(attemptID: candidate), to: row.id)
            replacement = try #require(
                try await registry.claimNextRunnable(networkClass: .unrestricted)
                    .claimedRow?.currentAttemptID
            )
            _ = try await registry.apply(
                .taskStarted(attemptID: replacement, expectedByteCount: 4_000), to: row.id
            )
            _ = try await registry.apply(
                .fileStaged(attemptID: candidate, containerExtension: "mp4"), to: row.id
            )
        }

        let reopened = DownloadRegistry(modelContainer: try makeDownloadContainer(at: storeURL))
        let failedCandidate = try await reopened.apply(
            .storeFailed(attemptID: candidate, reason: .storageUnavailable), to: rowID
        )

        #expect(failedCandidate.accepted)
        #expect(failedCandidate.snapshot?.currentAttemptID == replacement)
        #expect(failedCandidate.snapshot?.status == .downloading)
        #expect(failedCandidate.snapshot?.retainedAttemptIDs.isEmpty == true)
    }

    @Test("Mehrere Dateikandidaten fallen lueckenlos auf den aktiven Ersatz zurueck")
    func multipleCandidatesPreserveTheFullFallbackChain() async throws {
        let registry = DownloadRegistry(modelContainer: try makeDownloadContainer())
        let row = try await registry.enqueue(
            streamID: "movie-candidate-chain", sourceID: UUID(),
            kind: .vod, displayTitle: "Film"
        )
        let secondCandidate = UUID()
        _ = try await registry.apply(.claimed(attemptID: secondCandidate), to: row.id)
        _ = try await registry.apply(
            .reconciledTaskMissing(attemptID: secondCandidate), to: row.id
        )
        let firstCandidate = try #require(
            try await registry.claimNextRunnable(networkClass: .unrestricted)
                .claimedRow?.currentAttemptID
        )
        _ = try await registry.apply(
            .reconciledTaskMissing(attemptID: firstCandidate), to: row.id
        )
        let replacement = try #require(
            try await registry.claimNextRunnable(networkClass: .unrestricted)
                .claimedRow?.currentAttemptID
        )
        _ = try await registry.apply(
            .taskStarted(attemptID: replacement, expectedByteCount: 4_000), to: row.id
        )
        _ = try await registry.apply(
            .fileStaged(attemptID: firstCandidate, containerExtension: "mp4"), to: row.id
        )
        _ = try await registry.apply(
            .fileStaged(attemptID: secondCandidate, containerExtension: "mp4"), to: row.id
        )

        let firstFailure = try await registry.apply(
            .storeFailed(attemptID: firstCandidate, reason: .storageUnavailable), to: row.id
        )
        #expect(firstFailure.snapshot?.currentAttemptID == secondCandidate)
        #expect(firstFailure.snapshot?.status == .finishing)

        let secondFailure = try await registry.apply(
            .storeFailed(attemptID: secondCandidate, reason: .storageUnavailable), to: row.id
        )
        #expect(secondFailure.snapshot?.currentAttemptID == replacement)
        #expect(secondFailure.snapshot?.status == .downloading)
        #expect(secondFailure.snapshot?.retainedAttemptIDs.isEmpty == true)
    }
}
