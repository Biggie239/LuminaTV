import Foundation
import IPTVModels

/// Notlöschen (B-886): löscht die gerätelokalen Daten, **ohne einen Container zu öffnen**.
///
/// Der Ausweg für den Fall „Zettel läuft, die Datenbank startet nicht". Bewusst ein eigener Typ
/// und keine Engine-Variante: `AppResetEngine` verlangt einen `ModelContainer` und bliebe sonst
/// mit einem optionalen Container im ganzen Kernpfad belastet. Dieser Typ hat keinen — er kann
/// strukturell nichts in iCloud löschen und nichts an andere Geräte senden. Die Ports sind
/// schmal gehalten (`AppResetLocalKeychainCleaning`, `AppResetStoreFilesErasing`,
/// `AppResetBestEffortFileCleaning`).
///
/// **Schrittfolge** (jeder Schritt idempotent, jeder Lauf beginnt vorn):
/// 0 Sperre; 1 Marker mit Policy; 2 Teilnehmer; 3 Sync-Sperre (nur Policy); 4 Dateien (je Wurzel,
/// nicht fatal); 5 lokaler Schlüsselbund; 6 Einstellungen; 7 Store-Dateien; 8 Nachbedingung;
/// 9 PIN (nur Policy, letzter Löschschritt); 10 Cursor (nur Fern-Scope, vor dem Marker);
/// 11 Marker löschen.
///
/// Die PIN ist nur bei Fehlern **vor** Schritt 9 sicher unberührt. Scheitert Schritt 9 oder
/// scheitern 10/11, ist sie womöglich schon weg — das ist ein wiederaufnehmbarer Abschlussfehler,
/// der nächste Lauf wiederholt alles idempotent.
public actor AppResetEmergencyWipe {
    let stateStore: any AppResetStateStoring
    let files: any AppResetBestEffortFileCleaning
    let keychain: any AppResetLocalKeychainCleaning
    let userDefaults: any AppResetUserDefaultsCleaning
    let storeFiles: any AppResetStoreFilesErasing
    let parentalControl: (any AppResetParentalControlCleaning)?
    let cursorStore: (any ResetSignalCursorStoring)?
    let participants: [any AppResetQuiesceParticipating]
    let runLock: AppResetRunLock
    let afterStep: @Sendable (AppResetStep) async throws -> Void

    public init(
        stateStore: any AppResetStateStoring,
        files: any AppResetBestEffortFileCleaning,
        keychain: any AppResetLocalKeychainCleaning,
        userDefaults: any AppResetUserDefaultsCleaning,
        storeFiles: any AppResetStoreFilesErasing,
        parentalControl: (any AppResetParentalControlCleaning)? = nil,
        cursorStore: (any ResetSignalCursorStoring)? = nil,
        participants: [any AppResetQuiesceParticipating] = [],
        runLock: AppResetRunLock = .shared
    ) {
        self.init(
            stateStore: stateStore, files: files, keychain: keychain, userDefaults: userDefaults,
            storeFiles: storeFiles, parentalControl: parentalControl, cursorStore: cursorStore,
            participants: participants, runLock: runLock, afterStep: { _ in }
        )
    }

    /// Test-Haken `afterStep`: wie in der Engine nach jedem Schritt, mit dem Schritt, der
    /// gerade fertig wurde. Wirft er, zählt das als Fehler dieses Schritts.
    init(
        stateStore: any AppResetStateStoring,
        files: any AppResetBestEffortFileCleaning,
        keychain: any AppResetLocalKeychainCleaning,
        userDefaults: any AppResetUserDefaultsCleaning,
        storeFiles: any AppResetStoreFilesErasing,
        parentalControl: (any AppResetParentalControlCleaning)? = nil,
        cursorStore: (any ResetSignalCursorStoring)? = nil,
        participants: [any AppResetQuiesceParticipating] = [],
        runLock: AppResetRunLock = .shared,
        afterStep: @escaping @Sendable (AppResetStep) async throws -> Void
    ) {
        self.stateStore = stateStore
        self.files = files
        self.keychain = keychain
        self.userDefaults = userDefaults
        self.storeFiles = storeFiles
        self.parentalControl = parentalControl
        self.cursorStore = cursorStore
        self.participants = participants
        self.runLock = runLock
        self.afterStep = afterStep
    }

    /// Führt das Notlöschen aus. **Bei bereits markiertem Zettel gewinnt die gespeicherte
    /// Policy**, nicht `policy` — ein fortgesetzter Lauf behält seinen Auftrag. Ein unlesbarer
    /// Zettel wird überschrieben. Ein wartendes Notlöschen erbt nie das Ergebnis eines anderen.
    public func run(policy: AppResetEmergencyPolicy) async throws {
        while true {
            switch await runLock.acquire(as: .emergencyWipe) {
            case .join:
                continue
            case .run:
                do {
                    try await runLocked(policy: policy)
                } catch {
                    let mapped = AppResetError.wrap(error, during: .sweep)
                    runLock.release(result: .failure(mapped), as: .emergencyWipe)
                    throw mapped
                }
                runLock.release(result: .success(()), as: .emergencyWipe)
                return
            }
        }
    }
}
