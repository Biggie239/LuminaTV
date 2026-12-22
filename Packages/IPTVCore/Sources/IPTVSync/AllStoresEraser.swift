import Foundation

/// Löscht die Store-Dateien **beider** Stores (B-886, Notlöschen) — ohne einen Container zu öffnen.
///
/// Bewusst **nicht** `LocalStoreErasing`: `ModelContainerBootstrap.rebuildLocalStoreAndLoad`
/// (B-871) darf diesen Alles-Löscher nie annehmen können. Der Compiler hält die beiden Wege
/// damit getrennt.
public protocol AppResetStoreFilesErasing: Sendable {
    /// Idempotent. Wirft, wenn danach noch Dateien übrig sind.
    func erase() throws
    /// Vorhandene Dateien der festen Namensliste — 0 heißt die Nachbedingung hält.
    func remainingCount() -> Int
}

/// Dateifamilien aller übergebenen Stores. Das Init lehnt jede Überschneidung mit
/// `protectedURLs` ab (deren **ganze** Dateifamilie, Symlinks aufgelöst) — Marker und Cursor
/// müssen das Notlöschen überleben.
public struct AllStoresEraser: AppResetStoreFilesErasing {
    private let families: [[URL]]

    public init(storeURLs: [URL], protectedURLs: [URL]) throws {
        let families = storeURLs.map(StoreFileFamily.family(of:))
        guard !StoreFileFamily.overlapsProtected(
            targets: families.flatMap { $0 }, protectedURLs: protectedURLs
        ) else {
            throw LocalStoreEraserError.targetOverlapsProtected
        }
        self.families = families
    }

    /// Produktiv: `local` und `synced` (ohne Spiegel — der Pfad hängt nicht am CloudKit-Modus).
    /// Die Pfade kommen aus denselben Configurations wie der Container-Aufbau (tvOS-Gruppen-
    /// container inklusive, B-761).
    public static func forProductionStores(protecting protectedURLs: [URL]) throws -> AllStoresEraser {
        try AllStoresEraser(
            storeURLs: [
                ModelContainerFactory.makeLocalConfiguration().url,
                ModelContainerFactory.makeSyncedConfiguration(syncEnabled: false).url
            ],
            protectedURLs: protectedURLs
        )
    }

    public func erase() throws {
        // Jede Familie wird versucht: Ein klemmender Store darf den anderen nicht stehen lassen.
        var firstError: (any Error)?
        for family in families {
            do {
                try StoreFileFamily.eraseFamily(family)
            } catch {
                firstError = firstError ?? error
            }
        }
        if let firstError { throw firstError }
        let remaining = remainingCount()
        guard remaining == 0 else {
            throw LocalStoreEraserError.residualFiles(count: remaining)
        }
    }

    /// Zählt konservativ: Was sich nicht eindeutig als fehlend belegen lässt, gilt als übrig.
    public func remainingCount() -> Int {
        families.reduce(0) { $0 + StoreFileFamily.remainingCount(of: $1) }
    }
}
