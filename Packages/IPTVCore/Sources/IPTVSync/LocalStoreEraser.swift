import Foundation

/// Löscht den lokalen Store (B-871) — und nur ihn.
public protocol LocalStoreErasing: Sendable {
    /// Idempotent. Wirft, wenn danach noch Dateien übrig sind.
    func erase() throws
    /// Vorhandene Dateien der festen Namensliste — 0 heißt die Nachbedingung hält.
    func remainingCount() -> Int
}

public enum LocalStoreEraserError: Error, Equatable {
    /// Ein Ziel liegt in einem geschützten Pfad (oder umgekehrt).
    case targetOverlapsProtected
    /// Nach dem Löschen sind noch `count` Dateien übrig.
    case residualFiles(count: Int)
}

/// Feste Namensliste aus der Store-URL: Hauptdatei, `-wal`, `-shm` und der Ordner
/// `.<name>_SUPPORT`. Das Init lehnt jede Überschneidung mit `protectedURLs` ab (Symlinks
/// aufgelöst) — der synchronisierte Store darf nie getroffen werden. **Geschützt ist jeweils die
/// ganze Dateifamilie** einer geschützten URL, nicht nur die Hauptdatei: `synced.store-wal` als
/// Löschziel wäre sonst ein Geschwister, das am Vergleich vorbeikommt.
///
/// `ModelContainer.erase()` (B-803) ist hier nicht verwendbar: Er löscht den ganzen Container
/// samt `synced`.
public struct LocalStoreEraser: LocalStoreErasing {
    public let storeURL: URL
    private let targets: [URL]

    public init(storeURL: URL, protectedURLs: [URL]) throws {
        let targets = StoreFileFamily.family(of: storeURL)
        guard !StoreFileFamily.overlapsProtected(targets: targets, protectedURLs: protectedURLs) else {
            throw LocalStoreEraserError.targetOverlapsProtected
        }
        self.storeURL = storeURL
        self.targets = targets
    }

    /// Produktiv: Ziel aus der lokalen Configuration, geschützt ist der `synced`-Store.
    public static func forProductionStore() throws -> LocalStoreEraser {
        try LocalStoreEraser(
            storeURL: ModelContainerFactory.makeLocalConfiguration().url,
            protectedURLs: [ModelContainerFactory.makeSyncedConfiguration(syncEnabled: false).url]
        )
    }

    public func erase() throws {
        try StoreFileFamily.eraseFamily(targets)
        let remaining = remainingCount()
        guard remaining == 0 else {
            throw LocalStoreEraserError.residualFiles(count: remaining)
        }
    }

    /// Zählt konservativ: Was sich nicht eindeutig als fehlend belegen lässt, gilt als übrig.
    public func remainingCount() -> Int {
        StoreFileFamily.remainingCount(of: targets)
    }
}
