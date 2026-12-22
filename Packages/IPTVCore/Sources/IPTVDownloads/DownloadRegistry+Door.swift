import Foundation
import IPTVModels

// Die öffentlichen Schreibwege der Registry mit ihren Protokollzeilen (B-869).
//
// Jeder Schreibweg läuft durch genau eine dieser Funktionen, und genau hier entstehen
// `dl-transition` und `dl-writeFailed`. Mit dem einheitlichen Modell (2026-08-14) waren die
// Aufrufe verloren gegangen: Die Zeilen existierten, wurden aber nirgends mehr ausgelöst, und ein
// gescheiterter Schreibvorgang hielt den Ereignisstrom an, ohne eine Spur zu hinterlassen.
//
// **Getrennt von der Logik, nicht in sie hinein:** Die eigentlichen Übergänge stehen in
// `applyEvent`, `removeDownload` und `finalizeRemovalRow`. Die Hülle hier sieht nur deren
// Ergebnis oder Fehler — so kann kein Zweig der Logik an der Protokollzeile vorbeilaufen.
extension DownloadRegistry {
    @discardableResult
    public func apply(_ event: DownloadEvent, to id: UUID) throws -> DownloadApplyResult {
        let operation = DownloadDoorOperation.event(event)
        let result: DownloadApplyResult
        do {
            result = try applyEvent(event, to: id)
        } catch {
            logDownloadWriteFailed(id: id, operation: operation)
            throw error
        }
        logDownloadTransition(
            id: id, operation: operation, from: result.fromStatus,
            outcome: result.accepted
                ? .accepted(to: result.snapshot?.status)
                : .rejected(result.rejection),
            reason: result.accepted ? result.snapshot?.failureReason : nil
        )
        return result
    }

    public func remove(id: UUID) throws -> DownloadApplyResult {
        try removeThroughDoor(id: id, requiresIdle: false)
    }

    public func removeIfIdle(id: UUID) throws -> DownloadApplyResult {
        try removeThroughDoor(id: id, requiresIdle: true)
    }

    public func finalizeRemoval(id: UUID, attemptID: UUID?) throws -> DownloadApplyResult {
        let result: DownloadApplyResult
        do {
            result = try finalizeRemovalRow(id: id, attemptID: attemptID)
        } catch {
            logDownloadWriteFailed(id: id, operation: .finalizeRemoval)
            throw error
        }
        logRemoval(result, id: id, operation: .finalizeRemoval)
        return result
    }

    private func removeThroughDoor(id: UUID, requiresIdle: Bool) throws -> DownloadApplyResult {
        let result: DownloadApplyResult
        do {
            result = try removeDownload(id: id, requiresIdle: requiresIdle)
        } catch {
            logDownloadWriteFailed(id: id, operation: .removeRow)
            throw error
        }
        logRemoval(result, id: id, operation: .removeRow)
        return result
    }

    /// `to: nil` heißt „die Zeile ist danach fort" — für einen Löschvollzug der einzig ehrliche
    /// Zielzustand. Der Zustand im Ergebnis ist der Stand **vor** dem Löschen.
    private func logRemoval(
        _ result: DownloadApplyResult, id: UUID, operation: DownloadDoorOperation
    ) {
        logDownloadTransition(
            id: id, operation: operation, from: result.fromStatus,
            outcome: result.accepted ? .accepted(to: nil) : .rejected(result.rejection),
            reason: nil
        )
    }
}
