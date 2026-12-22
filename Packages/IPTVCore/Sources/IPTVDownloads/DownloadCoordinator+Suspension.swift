import Foundation
import IPTVModels
import IPTVSync

/// Die terminalen Ereignisse der Zurückstellung (B-859): Sie führen eine Zeile nach `suspended`
/// oder, wenn der Fortsetzungsblock versagt, zurück in die Warteschlange.
///
/// **Jedes davon räumt den Fortsetzungsblock des Transports, sobald die Zeile ihn nicht mehr
/// braucht.** Er enthält die Adresse samt Zugangsdaten (ADR 0002, Addendum) und lebt nur im
/// Prozessspeicher; ein abgewiesenes oder zu einer anderen Zeile gewandertes Ereignis darf ihn
/// nicht zurücklassen.
extension DownloadCoordinator {

    func handleTaskSuspended(attemptID: UUID, resumable: Bool) async {
        await settleSuspensionEvent(.taskSuspended(attemptID: attemptID, resumable: resumable))
    }

    /// **Der bisherige Weg hat Vorrang vor dem Urteil.** Hat unter dem Auftrag das Netz gewechselt
    /// oder ist das Gerät offline, ist der Fehler kein Beleg für einen fremd belegten Zugang — dann
    /// läuft genau die Behandlung, die der Adapter ohne Urteil ausgelöst hätte
    /// (`networkClassChangedMidTransfer`, Wiedereinreihen, Fehlschlag).
    func handleTransferContended(
        attemptID: UUID, resumable: Bool, fallbackReason: DownloadFailureReason
    ) async {
        // **Nur bei Verbindungsgrenze 1** (B-859): Sonst ist -1005 oder eine Absage nach Bytes kein
        // Hinweis auf einen fremd belegten Zugang, und es gilt der Weg vor B-859.
        let limit = await limitForContendedAttempt(attemptID)
        let born = activeAttempt?.id == attemptID ? activeAttempt?.bornAtBoundaries : nil
        func log(_ handling: DownloadContendedHandling, boundaries: UInt64?) {
            logDownloadContendedHandling(
                attemptID: attemptID, handling: handling,
                networkClass: networkClass, bornBoundaries: born, sourceBoundaries: boundaries
            )
        }
        guard DownloadPolicy.contentionApplies(to: limit) else {
            // Der Grenzstand wird auf diesem Weg wie vor B-920 nicht erhoben.
            log(.limitNotSingle, boundaries: nil)
            await discardResumeBlock(attemptID: attemptID)
            await handleTransferFailed(attemptID: attemptID, reason: fallbackReason)
            return
        }
        let boundariesNow = sourceBoundaries()
        let networkChanged = boundariesNow > (born ?? .max)
        if networkChanged || networkClass == .offline {
            log(.networkPath, boundaries: boundariesNow)
            await discardResumeBlock(attemptID: attemptID)
            await handleTransferFailed(attemptID: attemptID, reason: fallbackReason)
            return
        }
        log(.suspensionRequested, boundaries: boundariesNow)
        await settleSuspensionEvent(
            .transferContended(attemptID: attemptID, resumable: resumable)
        )
    }

    /// Die Grenze hinter dem Versuch: aus dem Merker des aktiven Versuchs, sonst über die Zeile.
    /// Nicht bestimmbar heißt Verhalten vor B-859.
    private func limitForContendedAttempt(_ attemptID: UUID) async -> ConnectionLimit {
        var sourceID = attemptSources[attemptID]
        if sourceID == nil {
            sourceID = (try? await registry.attemptMatch(attemptID: attemptID))?.snapshot.sourceID
        }
        guard let sourceID else { return .unknown }
        return await connectionLimit(forSource: sourceID)
    }

    /// Der Fortsetzungsblock war unbrauchbar: zurück in die Warteschlange, dort startet der
    /// nächste Durchlauf frisch mit neuer Kennung. Je Kennung gibt es nur einen
    /// Fortsetzungsversuch — der Transport hat den Block beim `begin` verbraucht.
    func handleResumeRejected(attemptID: UUID) async {
        guard let match = await terminalAttempt(attemptID: attemptID) else { return }
        let row = match.snapshot
        guard let result = await applyTerminalAndSettle(
            .resumeRejected(attemptID: attemptID), to: row.id
        ), result.accepted else { return }
        clearActiveAttempt(attemptID)
        await finishPendingRemoval(id: row.id)
        await schedulePass()
    }

    private func settleSuspensionEvent(_ event: DownloadEvent) async {
        guard let attemptID = event.attemptID else { return }
        guard let match = await terminalAttempt(attemptID: attemptID) else {
            await discardResumeBlock(attemptID: attemptID)
            return
        }
        let row = match.snapshot
        let result = await applyTerminalAndSettle(event, to: row.id)
        guard let result, result.accepted else {
            await discardResumeBlock(attemptID: attemptID)
            return
        }
        // Landete die Zeile nicht in `suspended` (Nutzerabbruch, Löschen, Warteschlange), hat der
        // Block keinen Besitzer mehr.
        if result.snapshot?.status != .suspended || result.snapshot?.currentAttemptID != attemptID {
            await discardResumeBlock(attemptID: attemptID)
        }
        clearActiveAttempt(attemptID)
        await finishPendingRemoval(id: row.id)
        await schedulePass()
    }

    func clearActiveAttempt(_ attemptID: UUID) {
        guard let active = activeAttempt, active.id == attemptID else { return }
        disarmSynthesizedPathWatch(attemptID: attemptID)
        disarmProgressStallWatch(attemptID: attemptID)
        disarmContentionWatch(attemptID: attemptID)
        attemptSources.removeValue(forKey: attemptID)
        spokenCancellations.remove(active.runID)
        unsavedAccountBlockWithdrawals.remove(active.runID)
        activeAttempt = nil
        // Der eine Trichter aller Transfer-Ende-Pfade: Die Meldung nach außen endet hier (B-860).
        publishOwnTransferClaim()
    }
}
