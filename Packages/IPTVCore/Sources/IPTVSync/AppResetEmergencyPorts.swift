import Foundation

/// Schlüsselbund-Port des Notlöschens (B-886): **nur** gerätelokale Zugangsdaten.
///
/// Bewusst schmaler als `AppResetKeychainCleaning`: Die service-weite Löschung ist über diesen
/// Port baulich unerreichbar — auf iOS blieben synchronisierbare Zugänge in iCloud erhalten, auf
/// tvOS ist der ganze Dienst gerätelokal (B-517, B-803).
public protocol AppResetLocalKeychainCleaning: Sendable {
    func deleteLocalCredentials() throws
    func remainingLocalCount() throws -> Int
}

extension LiveKeychainReset: AppResetLocalKeychainCleaning {}

/// Dateilöschung des Notlöschens (B-886): **jede Wurzel unabhängig** versuchen.
///
/// `AppResetFileCleaning.removeResetFiles()` bricht beim ersten Fehler ab — für die Engine
/// richtig, für den Ausweg falsch: Er darf nicht an derselben klemmenden Datei hängen bleiben,
/// die den Lauf ursprünglich stoppte, und die übrigen Wurzeln nicht überspringen.
public protocol AppResetBestEffortFileCleaning: Sendable {
    /// Versucht jede Wurzel einzeln und gibt zurück, wie viele Wurzeln danach noch da sind
    /// (gescheitert oder nicht belegbar gelöscht). 0 heißt alles weg.
    func removeResetFilesBestEffort() -> Int
}

extension DirectoryTreeReset: AppResetBestEffortFileCleaning {
    public func removeResetFilesBestEffort() -> Int {
        let fileManager = FileManager.default
        var leftover = 0
        for root in roots {
            let path = root.path(percentEncoded: false)
            guard fileManager.fileExists(atPath: path) else { continue }
            do {
                try fileManager.removeItem(at: root)
            } catch {
                leftover += 1
            }
        }
        return leftover
    }
}
