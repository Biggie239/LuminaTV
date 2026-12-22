import Foundation
import IPTVModels

extension DownloadCoordinator {
    /// Beendet die verdrängte Startpipeline an ihrem ehrlichen Ausgang: Ohne Systemauftrag gibt
    /// es kein späteres Terminalereignis, das ihre Schatten- oder Barriermarke aufräumen könnte.
    func settleRetainedAttemptWithoutTask(
        _ match: DownloadAttemptMatch,
        attemptID: UUID
    ) async {
        let event: DownloadEvent?
        if match.awaitsTerminalEvent {
            event = .reconciledTaskMissing(attemptID: attemptID)
        } else if match.resumeStatus == .preparing {
            event = .preempted(attemptID: attemptID)
        } else {
            event = nil
        }
        if let event {
            _ = await applyTerminalAndSettle(event, to: match.snapshot.id)
        }
    }

    /// Eine während der Kandidatenprüfung eingetroffene Ersatzdatei wurde bewusst zurückgestellt.
    /// Nach der atomaren Wiederherstellung ist sie wieder aktuell und läuft anhand ihres bereits
    /// persistierten Ablageauftrags weiter. Ein zweites Transportereignis wird dafür weder erwartet
    /// noch erfunden.
    func finishRestoredStagedFallbackIfPresent(
        _ row: DownloadSnapshot,
        failedCandidateID: UUID
    ) async -> Bool {
        guard let attemptID = row.currentAttemptID,
              attemptID != failedCandidateID,
              fileStore.stagedFileExists(attemptID: attemptID) else { return true }
        guard row.status == .finishing else { return true }
        return await finishStorage(row)
    }
}
