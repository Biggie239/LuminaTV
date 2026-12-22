import Foundation
import IPTVModels

extension DownloadCoordinator {
    /// Prüfen, verschieben, vermerken — die Fortsetzung von `fileStaged` und die einzige Stelle,
    /// an der aus `finishing` ein Ergebnis wird.
    ///
    /// Auch der Startabgleich ruft sie: Ein Prozess, der mitten im Verschieben starb, findet hier
    /// dieselbe Behandlung vor wie einer, der gerade erst fertig wurde.
    func finishStorage(_ result: DownloadApplyResult) async -> Bool {
        guard result.stagedFilesToPromote.count == 1,
              let promotion = result.stagedFilesToPromote.first,
              let rowID = result.snapshot?.id else { return false }
        return await finishStorage(promotion, rowID: rowID)
    }

    func finishStorage(_ row: DownloadSnapshot) async -> Bool {
        guard let attemptID = row.currentAttemptID,
              let relativeFilePath = row.relativeFilePath else { return false }
        return await finishStorage(
            DownloadStagedFilePromotion(
                attemptID: attemptID,
                relativeFilePath: relativeFilePath,
                expectedByteCount: row.expectedByteCount
            ),
            rowID: row.id
        )
    }

    private func finishStorage(
        _ promotion: DownloadStagedFilePromotion,
        rowID: UUID
    ) async -> Bool {
        guard ActivityQuiesce.current.mayStart() else { return false }
        let attemptID = promotion.attemptID
        do {
            let byteCount = try fileStore.promote(
                attemptID: attemptID,
                to: promotion.relativeFilePath,
                expectedByteCount: promotion.expectedByteCount
            )
            guard let result = await applyTerminalAndSettle(
                .stored(attemptID: attemptID, byteCount: byteCount), to: rowID
            ), result.accepted else { return false }
            await finishPendingRemoval(id: rowID)
            return true
        } catch {
            // Nur der typisierte Grund, nie der rohe Fehler (ADR 0002). Ein unerwarteter Fehler
            // gilt als Ablageproblem — die Ablage ist die einzige Stelle, die hier werfen kann.
            let reason = (error as? DownloadFileStoreError)?.reason ?? .storageUnavailable
            guard let result = await applyTerminalAndSettle(
                .storeFailed(attemptID: attemptID, reason: reason), to: rowID
            ), result.accepted else { return false }
            await finishPendingRemoval(id: rowID)
            guard let restored = result.snapshot else { return true }
            return await finishRestoredStagedFallbackIfPresent(
                restored, failedCandidateID: attemptID
            )
        }
    }
}
