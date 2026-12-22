import Foundation
import SwiftData
import IPTVModels

extension AppResetEngine {
    func runLocked() async throws {
        // Wie `resumeIfNeeded`: Ein unlesbarer Marker darf die Sperre nicht offen lassen.
        ActivityQuiesce.current.engage(.resetIncomplete)
        var state = try loadPersistedState()
        try rejectEmergencyMarker(state)
        if !state.isRunning {
            state = try beginFreshRun()
        }
        ActivityQuiesce.current.engage(.resetInProgress)
        for participant in participants {
            await participant.cancelInFlightWork()
        }

        do {
            // Nur wenn dieser Eintritt schon hinter dem Nachfegen steht (gescheitertes
            // `clear()`), noch einmal fegen. Der normale Lauf fegt im Schritt selbst.
            // Der Scope des LAUFENDEN Markers gewinnt: Ein fortgesetzter Lauf behält seinen
            // Auftrag, auch wenn `run(scope:)` inzwischen etwas anderes gesetzt hat.
            let scope = state.scope
            let mustSweepBeforeClear = state.lastCompletedStep == AppResetPlan.steps(for: scope).last
            while let step = AppResetPlan.next(after: state.lastCompletedStep, scope: scope) {
                try await performResetStep(step, scope: scope)
                state.lastCompletedStep = step
                state.lastFailure = nil
                state.failedStep = nil
                state.failureCount = 0
                try stateStore.save(state)
                try await afterStep(step)
            }
            // **Leer und Marker weg sind ein Abschluss**, kein schon erledigter Schritt.
            // Nach einem gescheiterten `clear()` steht `lastCompletedStep` auf `.sweep`;
            // ohne erneutes Nachfegen wäre ein zweites `run()` ein stiller Erfolg über
            // Zeilen, die nach der Zählung noch gelandet sind.
            if mustSweepBeforeClear {
                try await reassertTerminalState(scope: scope)
            }
        } catch {
            // Ein fehlendes `next` nach `.sweep` ist das erneute Nachfegen, nicht Schritt 1.
            let failed = AppResetPlan.next(after: state.lastCompletedStep, scope: state.scope)
                ?? state.lastCompletedStep ?? .deleteSynced
            let mapped = AppResetError.wrap(error, during: failed)
            state.lastFailure = mapped
            // An der Schritt-Identität zählen, nicht am Fehlerwert: Derselbe Schritt zum
            // wiederholten Mal heißt „hier geht es nicht weiter"; ein anderer Schritt heißt
            // „es ging weiter, nur nicht bis zum Ende".
            state.failureCount = state.failedStep == failed ? state.failureCount + 1 : 1
            state.failedStep = failed
            try? stateStore.save(state)
            ActivityQuiesce.current.engage(.resetIncomplete)
            throw mapped
        }

        // **Erst festschreiben, dann freigeben** — dieselbe Reihenfolge wie `abandon()`.
        // Eine Freigabe vor dem Löschen des Markers macht `run()` zum Lügner: Der Aufrufer
        // sieht Erfolg, der Marker bleibt laufend, und ein zweites `run()` findet keinen
        // Restschritt mehr. Neue Zeilen überleben, die Sperre ist schon auf.
        //
        // Scheitert nur dieser Abschluss, ist das kein Löschschritt. `failedStep` bleibt
        // leer; `lastFailure` trägt `.markerClearFailed`. PR 3 darf hier nicht „Schritt 1"
        // anzeigen.
        // **Cursor vor `clear()`** (B-743, Fallstrick 3 des Plans). Ein ferngesteuerter Lauf,
        // dessen Marker fällt, bevor der Cursor steht, käme beim nächsten Start als „neues
        // Signal" wieder — und das immer wieder. Scheitert das Schreiben, bleibt die Sperre zu
        // und die Fehlerkarte steht: fail-closed statt eines „fertig", das den Neustart nicht
        // überlebt.
        try commitCursorIfRemote(state: &state)

        do {
            try stateStore.clear()
            ActivityQuiesce.current.release()
        } catch {
            let previous = state.lastFailure
            state.lastFailure = .markerClearFailed
            state.failureCount = previous == .markerClearFailed ? state.failureCount + 1 : 1
            state.failedStep = nil
            try? stateStore.save(state)
            ActivityQuiesce.current.engage(.resetIncomplete)
            throw AppResetError.markerClearFailed
        }
    }

    /// **Ein markierter Zettel gehört dem Notlöschen** (B-886, `AppResetEmergencyWipe`).
    ///
    /// Die Engine setzte sonst den ursprünglichen Cloud-Lauf auf einer wieder öffnenden Datenbank
    /// fort — mit Broadcast und objektweisen iCloud-Löschungen. Deshalb weist sie den Zettel ab,
    /// **bevor** ein Schritt läuft; die Sperre bleibt zu. `unreadableMarker` ist der passendste
    /// vorhandene Fall: „Die Engine kann diesen Zettel nicht verarbeiten, die Sperre bleibt zu"
    /// (kein Löschschritt-Fehler, kein Schreibfehler) — die Oberfläche routet markierte Zettel
    /// ohnehin nie hierher.
    func rejectEmergencyMarker(_ state: AppResetPersistedState) throws {
        guard state.emergencyWipe != nil else { return }
        ActivityQuiesce.current.engage(.resetIncomplete)
        throw AppResetError.unreadableMarker
    }

    private func reassertTerminalState(scope: AppResetScope?) async throws {
        if scope == .ownLocal {
            try await reassertLocalReset()
        } else {
            try sweepUntilEmpty(scope: scope)
        }
    }
}
