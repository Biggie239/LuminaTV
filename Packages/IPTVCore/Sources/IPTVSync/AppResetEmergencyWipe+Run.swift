import Foundation
import IPTVModels

extension AppResetEmergencyWipe {
    func runLocked(policy: AppResetEmergencyPolicy) async throws {
        let quiesce = ActivityQuiesce.current
        let prepared = try prepareMarker(policy: policy, quiesce: quiesce)
        var state = prepared.state
        let effective = prepared.policy

        // Schritt 2
        for participant in participants {
            await participant.cancelInFlightWork()
        }

        var stage = AppResetStep.disableCloudSync
        do {
            try await performDeletions(effective, stage: &stage)
            // Schritt 10: Cursor vor dem Marker, fail-closed (derselbe Weg wie die Engine).
            if let number = state.scope?.remoteNumber {
                stage = .sweep
                try ResetSignalCursorCommit.commit(number: number, to: cursorStore)
            }
        } catch {
            let mapped = AppResetError.wrap(error, during: stage)
            state.lastFailure = mapped
            state.failureCount = state.failedStep == stage ? state.failureCount + 1 : 1
            state.failedStep = stage
            try? stateStore.save(state)
            quiesce.engage(.resetIncomplete)
            Log.appReset.error(
                "emergency-wipe outcome=failed step=\(stage.rawValue, privacy: .public)"
            )
            throw mapped
        }

        // Schritt 11: Marker löschen, erst danach die Sperre öffnen.
        do {
            try stateStore.clear()
            quiesce.release()
        } catch {
            let previous = state.lastFailure
            state.lastFailure = .markerClearFailed
            state.failureCount = previous == .markerClearFailed ? state.failureCount + 1 : 1
            state.failedStep = nil
            try? stateStore.save(state)
            quiesce.engage(.resetIncomplete)
            Log.appReset.error("emergency-wipe outcome=marker-clear-failed")
            throw AppResetError.markerClearFailed
        }
        Log.appReset.info("emergency-wipe outcome=done")
    }

    /// Schritte 0 und 1: Zettel lesen, Komposition prüfen, Marker mit Policy schreiben.
    private func prepareMarker(
        policy: AppResetEmergencyPolicy, quiesce: ActivityQuiesce
    ) throws -> (state: AppResetPersistedState, policy: AppResetEmergencyPolicy) {
        // Ein Lesefehler heißt „unlesbar" und wird überschrieben.
        let loaded = try? stateStore.load()
        let markerPresent = loaded == nil || loaded?.isRunning == true
        var state = loaded.flatMap { $0.isRunning || $0.emergencyWipe != nil ? $0 : nil }
            ?? AppResetPersistedState(isRunning: true, lastCompletedStep: nil)
        // Ein bereits markierter Lauf behält seinen Auftrag.
        let effective = state.emergencyWipe ?? policy

        // Kompositionsfehler vor jeder Löschung: Die Policy verlangt die PIN, der Port fehlt.
        // Kein stiller Erfolg — die PIN bliebe sonst stehen, obwohl der Nutzer sie löschen ließ.
        if effective.deletesParentalControl, parentalControl == nil {
            if markerPresent { quiesce.engage(.resetIncomplete) }
            Log.appReset.error("emergency-wipe outcome=composition-error step=deleteParentalControl")
            throw AppResetError.stepFailed(step: .deleteParentalControl)
        }

        quiesce.engage(.resetIncomplete)

        // Marker mit Policy, vor der ersten Löschung. Scope, lastCompletedStep und
        // Fehlerzähler bleiben unverändert.
        state.isRunning = true
        state.emergencyWipe = effective
        do {
            try stateStore.save(state)
        } catch {
            let identity = AppResetError.sanitizedIdentity(of: error)
            Log.appReset.error("emergency-wipe outcome=marker-write-failed code=\(identity.code, privacy: .public)")
            throw AppResetError.markerWriteFailed(domain: identity.domain, code: identity.code)
        }
        quiesce.engage(.resetInProgress)
        return (state, effective)
    }

    /// Schritte 3 bis 9. `stage` zeigt bei einem Fehler auf den laufenden Schritt.
    private func performDeletions(
        _ policy: AppResetEmergencyPolicy, stage: inout AppResetStep
    ) async throws {
        // Schritt 3
        if policy.keepsCloudSyncDisabled {
            stage = .disableCloudSync
            userDefaults.disableCloudSync()
            try await afterStep(stage)
        }

        // Schritt 4: nicht fatal. Der Ausweg darf nicht an derselben klemmenden Datei hängen
        // bleiben, die den Lauf ursprünglich stoppte; Reste räumt ein späterer Reset.
        stage = .deleteFiles
        let leftoverRoots = files.removeResetFilesBestEffort()
        Log.appReset.info("emergency-wipe step=deleteFiles leftoverRoots=\(leftoverRoots, privacy: .public)")
        try await afterStep(stage)

        // Schritt 5: nur gerätelokale Zugänge.
        stage = .deleteLocalKeychain
        try keychain.deleteLocalCredentials()
        try await afterStep(stage)

        // Schritt 6
        if policy.keepsCloudSyncDisabled {
            stage = .deleteUserDefaultsKeepingSyncDisabled
            userDefaults.removePersistentDomainKeepingSyncDisabled()
        } else {
            stage = .deleteUserDefaults
            userDefaults.removePersistentDomain()
        }
        try await afterStep(stage)

        // Schritt 7
        stage = .eraseLocalStores
        // B-904: Löschen und Signal an einer gemeinsamen Stelle.
        try ProgrammeGenerationEvents.postAfterSuccessfulErase { try storeFiles.erase() }
        try await afterStep(stage)

        // Schritt 8: Nachbedingung. Die Dateien aus Schritt 4 zählen bewusst nicht mit.
        stage = .sweep
        let defaultsRemaining = policy.keepsCloudSyncDisabled
            ? userDefaults.remainingLocalResetCount() : userDefaults.remainingCount()
        let remaining = try keychain.remainingLocalCount() + defaultsRemaining + storeFiles.remainingCount()
        if remaining > 0 {
            throw AppResetError.keinFortschritt(verbleibend: remaining)
        }
        try await afterStep(stage)

        // Schritt 9: die PIN fällt als letzter Löschschritt.
        if policy.deletesParentalControl, let parentalControl {
            stage = .deleteParentalControl
            try parentalControl.deleteParentalControl()
            try await afterStep(stage)
        }
    }
}
