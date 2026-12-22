import CoreData
import Foundation

/// Gemeinsame Dateifamilien-Logik der Store-Löscher (B-871, B-886): `LocalStoreEraser` (nur
/// `local`) und `AllStoresEraser` (beide Stores, nur im Notlöschpfad) rechnen mit denselben
/// Namen, derselben Abwesenheitsprüfung und derselben Überschneidungsprüfung. Eine Stelle,
/// damit die beiden nie auseinanderlaufen.
enum StoreFileFamily {
    enum Presence {
        case present, absent
        case unknown(any Error)
    }

    /// Hauptdatei, `-wal`, `-shm`, `.<name>_SUPPORT` — in dieser Reihenfolge.
    static func family(of storeURL: URL) -> [URL] {
        let directory = storeURL.deletingLastPathComponent()
        let base = storeURL.deletingPathExtension().lastPathComponent
        return [
            storeURL,
            URL(filePath: storeURL.path(percentEncoded: false) + "-wal"),
            URL(filePath: storeURL.path(percentEncoded: false) + "-shm"),
            directory.appending(path: ".\(base)_SUPPORT", directoryHint: .isDirectory)
        ]
    }

    /// Ob ein Ziel eine **ganze** Dateifamilie einer geschützten URL berührt (gleicher Pfad oder
    /// Eltern-/Kind-Beziehung, Symlinks aufgelöst).
    static func overlapsProtected(targets: [URL], protectedURLs: [URL]) -> Bool {
        for protectedURL in protectedURLs.flatMap(family(of:)) {
            let protected = resolvedPath(protectedURL)
            for target in targets {
                let candidate = resolvedPath(target)
                if protected == candidate
                    || protected.hasPrefix(candidate + "/")
                    || candidate.hasPrefix(protected + "/") {
                    return true
                }
            }
        }
        return false
    }

    /// Zählt konservativ: Was sich nicht eindeutig als fehlend belegen lässt, gilt als übrig.
    static func remainingCount(of targets: [URL]) -> Int {
        targets.filter {
            if case .absent = presence(of: $0) { return false }
            return true
        }.count
    }

    static func removeIfPresent(_ url: URL) throws {
        switch presence(of: url) {
        case .absent: return
        case .present: try FileManager.default.removeItem(at: url)
        case let .unknown(error): throw error
        }
    }

    /// **Nur „gibt es nicht" zählt als Abwesenheit**. Ein Rechte- oder
    /// Lesefehler auf dem Weg dorthin sagt nichts darüber, ob die Datei noch da ist — als
    /// „weg" gewertet, meldete `erase()` Erfolg über einem Store, der noch existiert.
    /// `attributesOfItem` statt `fileExists`: Es folgt keinem Symlink, ein hängender Link gilt
    /// damit als vorhanden.
    static func presence(of url: URL) -> Presence {
        do {
            _ = try FileManager.default.attributesOfItem(atPath: url.path(percentEncoded: false))
            return .present
        } catch {
            return isNoSuchFile(error) ? .absent : .unknown(error)
        }
    }

    private static func isNoSuchFile(_ error: any Error) -> Bool {
        let nsError = error as NSError
        if nsError.domain == NSCocoaErrorDomain, nsError.code == NSFileReadNoSuchFileError {
            return true
        }
        return nsError.domain == NSPOSIXErrorDomain && nsError.code == Int(ENOENT)
    }

    static func resolvedPath(_ url: URL) -> String {
        let path = url.resolvingSymlinksInPath().standardizedFileURL.path(percentEncoded: false)
        guard path.count > 1, path.hasSuffix("/") else { return path }
        return String(path.dropLast())
    }

    /// Löscht **eine** Dateifamilie: erst Core Data (erkennt die Nebendateien selbst, kann auf
    /// einer Müll-Datei scheitern), dann der Rest in fester Reihenfolge wal, shm, Hauptdatei,
    /// Support-Ordner — ein Abbruch dazwischen hinterlässt nie eine Hauptdatei ohne ihr Journal.
    /// Wirft beim ersten nicht löschbaren Eintrag.
    static func eraseFamily(_ targets: [URL]) throws {
        let storeURL = targets[0]
        if FileManager.default.fileExists(atPath: storeURL.path(percentEncoded: false)) {
            destroyViaCoreData(storeURL)
        }
        for url in [targets[1], targets[2], targets[0], targets[3]] {
            try removeIfPresent(url)
        }
    }

    /// Bevorzugt Core Data: erkennt die Nebendateien selbst. Auf einer Müll-Datei kann es
    /// scheitern — dann räumt der Rest in `eraseFamily` auf.
    private static func destroyViaCoreData(_ storeURL: URL) {
        let coordinator = NSPersistentStoreCoordinator(managedObjectModel: NSManagedObjectModel())
        do {
            try coordinator.destroyPersistentStore(at: storeURL, type: .sqlite, options: nil)
        } catch {
            let nsError = error as NSError
            Log.storeBootstrap.info(
                "store-destroy-fallback code=\(nsError.code, privacy: .public)"
            )
        }
    }
}
