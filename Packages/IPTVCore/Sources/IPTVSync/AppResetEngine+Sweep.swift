import Foundation
import SwiftData
import IPTVModels

extension AppResetEngine {
    func performResetStep(_ step: AppResetStep, scope: AppResetScope?) async throws {
        switch step {
        case .sweep:
            try sweepUntilEmpty(scope: scope)
        case .broadcast:
            try broadcastResetSignal(scope: scope)
        case .deleteLocalKeychain:
            try await deleteLocalKeychain()
        case .disableCloudSync, .deleteUserDefaultsKeepingSyncDisabled, .eraseLocalStores:
            try performLocalDeletion(step)
        case .deleteSynced, .deleteLocal, .deleteFiles, .deleteKeychain, .deleteUserDefaults:
            try performFullDeletion(step)
        case .deleteCatalogCaches, .deleteCatalogFiles, .deleteOrphanedKeychain,
             .deleteSourceScopedDefaults:
            try performScopedDeletion(step)
        case .deletePresenceZone:
            try await deletePresenceZone()
        case .deleteParentalControl:
            try deleteParentalControl()
        }
    }

    /// B-860: Ohne verdrahteten Port (Tests, Engine ohne Cloud-Anbindung) ein No-op.
    private func deletePresenceZone() async throws {
        guard let presenceZone else {
            Log.appReset.notice("Präsenz-Zone: kein Port verdrahtet, Schritt übersprungen")
            return
        }
        try await presenceZone.deletePresenceZone()
    }

    /// B-876: Ohne verdrahteten Port (Tests, Engine ohne Jugendschutz) ein No-op.
    private func deleteParentalControl() throws {
        guard let parentalControl else {
            Log.appReset.notice("Jugendschutz: kein Port verdrahtet, Schritt übersprungen")
            return
        }
        try parentalControl.deleteParentalControl()
    }

    private func performLocalDeletion(_ step: AppResetStep) throws {
        switch step {
        case .disableCloudSync: userDefaults.disableCloudSync()
        case .deleteUserDefaultsKeepingSyncDisabled:
            userDefaults.removePersistentDomainKeepingSyncDisabled()
        case .eraseLocalStores: try eraseLocalStoreAndSignal()
        default: throw AppResetError.stepFailed(step: step)
        }
    }

    /// **Erst die EPG-Vermerke klären, dann die lokalen Konten löschen** (B-905 PR 5c, R3-2a): Die lokale Löschung nimmt
    /// die Vermerke mit, nicht aber die synchronisierten Fassungen. Scheitert die Klärung, scheitert der Schritt
    /// wiederholbar — es wird dann nichts gelöscht. Beide Wege (der Schritt und `reassertLocalReset()`) laufen hier durch.
    private func deleteLocalKeychain() async throws {
        try await epgRecovery?.recoverPendingEPGWrites()
        try keychain.deleteLocalCredentials()
    }

    /// Der eine Löschaufruf des lokalen Stores: Löschen und Signal an einer gemeinsamen Stelle
    /// (B-904). Beide Wege — der Schritt `.eraseLocalStores` und die Wiederholung in
    /// `reassertLocalReset()` — laufen hier durch; das Signal folgt nur dem erfolgreichen Löschen.
    private func eraseLocalStoreAndSignal() throws {
        try ProgrammeGenerationEvents.postAfterSuccessfulErase { try storeEraser.erase() }
    }

    /// Wiederholt nach einem fehlgeschlagenen Marker-Abschluss ausschließlich die lokalen
    /// B-803-Nachbedingungen. Insbesondere darf hier nie `deleteSynced()` auftauchen.
    func reassertLocalReset() async throws {
        userDefaults.disableCloudSync()
        try files.removeResetFiles()
        try await deleteLocalKeychain()
        userDefaults.removePersistentDomainKeepingSyncDisabled()
        try eraseLocalStoreAndSignal()
        let remaining = try files.remainingCount()
            + keychain.remainingLocalCount()
            + userDefaults.remainingLocalResetCount()
        if remaining > 0 {
            throw AppResetError.keinFortschritt(verbleibend: remaining)
        }
    }

    /// Die breiten Löschungen des eigenen und des vollen ferngesteuerten Laufs.
    ///
    /// Getrennt von den gescopten, weil elf Fälle in einem Zweig die Komplexitätsgrenze des
    /// Projekts reißen — und weil die beiden Gruppen zwei verschiedene Zusagen tragen.
    private func performFullDeletion(_ step: AppResetStep) throws {
        switch step {
        case .deleteSynced: try deleteSynced()
        case .deleteLocal: try deleteLocal()
        case .deleteFiles: try files.removeResetFiles()
        case .deleteKeychain: try keychain.deleteAllCredentials()
        case .deleteUserDefaults: userDefaults.removePersistentDomain()
        default: throw AppResetError.stepFailed(step: step)
        }
    }

    /// Die schmalen Löschungen des Aufräum-Wegs: Katalog statt allem, Poster statt aller
    /// Dateien, verwaiste statt aller Zugänge, quellenbezogene statt aller Einstellungen.
    private func performScopedDeletion(_ step: AppResetStep) throws {
        switch step {
        case .deleteCatalogCaches: try deleteCatalogCaches()
        case .deleteCatalogFiles: try files.removeCatalogFiles()
        case .deleteOrphanedKeychain: try keychain.deleteOrphanedCredentials()
        case .deleteSourceScopedDefaults: userDefaults.removeSourceScopedKeys()
        default: throw AppResetError.stepFailed(step: step)
        }
    }

    /// Ob dieser Lauf nur aufräumt — dann fasst das Nachfegen weniger an.
    private static func isCleanup(_ scope: AppResetScope?) -> Bool {
        if case .remoteCleanup = scope { return true }
        return false
    }

    /// Zwei Löschläufe plus Zählung. Ein Rest nach dem ersten Durchgang ist das Fenster
    /// zwischen Sperrprüfung und Speichern; ein Rest nach dem zweiten ist ein echter
    /// Fehlschlag, kein „wird schon leer sein".
    ///
    /// Gezählt werden Tabellen, Dateien, Schlüsselbund und UserDefaults — dieselbe
    /// Nachbedingung, die der Schritt behauptet. Ein Nachzügler in der gelöschten Domain
    /// würde sonst den letzten Abgleich dieses Resets zurückschreiben.
    /// **Gescopt seit B-743.** Der Aufräum-Lauf darf Downloads und allgemeine Einstellungen
    /// weder löschen noch zählen — sonst meldete er einen „Rest", den er gar nicht anfassen
    /// soll, und der Lauf scheiterte an einer Nachbedingung, die nie seine war.
    func sweepUntilEmpty(scope: AppResetScope? = nil) throws {
        let cleanup = Self.isCleanup(scope)
        try sweepPersistedStores(cleanup: cleanup)
        try afterSweepDeletes()
        if try remainingResetResidue(cleanup: cleanup) == 0 { return }
        try sweepPersistedStores(cleanup: cleanup)
        let remaining = try remainingResetResidue(cleanup: cleanup)
        if remaining > 0 {
            throw AppResetError.keinFortschritt(verbleibend: remaining)
        }
    }

    private func sweepPersistedStores(cleanup: Bool) throws {
        try deleteSynced()
        if cleanup {
            try deleteCatalogCaches()
            try files.removeCatalogFiles()
            try keychain.deleteOrphanedCredentials()
            userDefaults.removeSourceScopedKeys()
        } else {
            try deleteLocal()
            try files.removeResetFiles()
            try keychain.deleteAllCredentials()
            userDefaults.removePersistentDomain()
        }
    }

    private func remainingResetResidue(cleanup: Bool) throws -> Int {
        let context = ModelContext(container)
        // Die Signal-Tabelle zählt in KEINEM Lauf mit: Sie ist der einzige synchronisierte Typ,
        // den der Reset stehen lässt (siehe `ResetSignal`), und `AppResetSyncedCoverage` kennt
        // sie deshalb gar nicht.
        let synced = try AppResetSyncedCoverage.remainingCount(in: context)
        guard cleanup else {
            return try synced
                + AppResetLocalCoverage.remainingCount(in: context)
                + files.remainingCount()
                + keychain.remainingCount()
                + userDefaults.remainingCount()
        }
        return try synced
            + AppResetLocalCoverage.remainingCatalogCount(in: context)
            + files.remainingCatalogCount()
            + keychain.remainingOrphanedCount()
            + userDefaults.remainingSourceScopedCount()
    }

    private func deleteCatalogCaches() throws {
        let context = ModelContext(container)
        try AppResetLocalCoverage.deleteCatalog(in: context)
        try context.save()
        // B-904 Nachtrag A1: Der Programmführer (und mit ihm die Senderlogos) ist weg.
        ProgrammeGenerationEvents.post(sourceID: nil)
    }

    private func deleteSynced() throws {
        let context = ModelContext(container)
        let save = {
            do {
                try context.save()
            } catch {
                context.rollback()
                throw error
            }
        }
        try AppResetSyncedCoverage.deleteAll(
            in: context, pageSize: pageSize, maxPages: maxPages, save: save
        )
    }

    private func deleteLocal() throws {
        let context = ModelContext(container)
        try AppResetLocalCoverage.deleteAll(in: context)
        try context.save()
        // B-904 Nachtrag A1: siehe `deleteCatalogCaches`.
        ProgrammeGenerationEvents.post(sourceID: nil)
    }
}
