import Foundation
import SwiftData
import os

public enum StoreRebuildError: Error, Equatable {
    /// Im Prozess entstand bereits ein Container — Löschen wäre unter ihm weg.
    case containerAlreadyLive
    /// Ein normales `load()` läuft gerade.
    case loadInFlight
    /// Das Notlöschen (B-886) hält die Stores gerade belegt: Weder Laden noch Neuaufbau dürfen
    /// währenddessen eine Datei öffnen.
    case storesClaimedForErase
}

/// Koalesziert den einmaligen Produktions-Container-Aufbau und hält ihn vom MainActor fern.
///
/// Mehrere gleichzeitige Aufrufer teilen sich dieselbe Hintergrund-Arbeit. Bricht ein wartender
/// Aufrufer ab (z. B. abgebrochenes SwiftUI-`.task`), läuft der Aufbau weiter — `inFlight` wird
/// erst freigegeben, wenn die Arbeit selbst fertig ist. So startet kein paralleler zweiter
/// Migrations-/Store-Open-Lauf.
///
/// Bewusst kein Actor: ein abgebrochener Aufrufer, der mitten in `await` in einem Actor hängt,
/// kann den Slot und Folgeläufe verklemmen. Zustand sitzt hinter einem Lock; die Arbeit selbst
/// läuft in `Task.detached`.
public final class ModelContainerBootstrap: Sendable {
    public static let shared = ModelContainerBootstrap()

    /// Produktiv gibt es nur `shared`. Eigene Instanzen nur in Tests, damit Suites, die den
    /// Slot-Zustand prüfen, sich nicht über den gemeinsamen Singleton beeinflussen (B-871).
    init() {}

    private struct State: Sendable {
        var inFlight: Task<ModelContainer, Error>?
        /// `true`, solange der Slot einen Neuaufbau (B-871) statt eines normalen Ladens hält.
        var inFlightIsRebuild = false
        var generation = 0
        /// Sobald im Prozess je ein Container erfolgreich entstand, darf der lokale Store nicht
        /// mehr gelöscht werden: Der lebende Container hielte die Dateien noch offen.
        var containerEverCreated = false
        /// `true`, solange das Notlöschen (B-886) die Stores belegt.
        var claimedForErase = false
    }

    private let state = OSAllocatedUnfairLock(initialState: State())

    /// Lädt den Produktions-Container. Vorgabe ist
    /// `makeContainer(syncEnabled: CloudKitSyncPreference.shared.activeSyncEnabled())` —
    /// die Fabrik hat seit B-729 bewusst keine eigene Vorgabe mehr.
    ///
    /// **Die einzige Stelle, an der der iCloud-Schalter den Container erreicht** (B-729).
    /// Sie liegt bewusst hier und nicht an den Aufrufstellen: Es gibt fünf davon
    /// (`AppBootstrapView`, `DownloadService` zweimal, `AppResetController` zweimal), und
    /// dieser Bootstrap koalesziert nur gleichzeitige Läufe — ein späterer `load()` baut
    /// wirklich neu. Fünf Leser wären fünf Gelegenheiten auseinanderzulaufen; der
    /// eingefrorene Modus aus `CloudKitSyncPreference` ist einer.
    public func load(
        using factory: @escaping @Sendable () async throws -> ModelContainer = {
            try ModelContainerFactory.makeContainer(
                syncEnabled: CloudKitSyncPreference.shared.activeSyncEnabled()
            )
        }
    ) async throws -> ModelContainer {
        let task = try state.withLock { state -> Task<ModelContainer, Error> in
            // Vor allem anderen: Unter einer Belegung öffnet nichts eine Store-Datei.
            guard !state.claimedForErase else { throw StoreRebuildError.storesClaimedForErase }
            if let existing = state.inFlight {
                return existing
            }
            state.generation += 1
            let generation = state.generation
            let task = Task.detached(priority: .userInitiated) {
                defer {
                    self.clearInFlight(ifGeneration: generation)
                }
                let container = try await factory()
                self.markContainerCreated()
                return container
            }
            state.inFlight = task
            state.inFlightIsRebuild = false
            return task
        }
        return try await task.value
    }

    /// B-871: Löscht den lokalen Store (und über `removeDownloadFiles` die Download-Videodateien)
    /// und lädt danach neu — im selben Slot wie `load()`, mit demselben eingefrorenen
    /// CloudKit-Modus.
    ///
    /// - Verweigert (`containerAlreadyLive`), sobald im Prozess je ein Container erfolgreich
    ///   entstand; verweigert (`loadInFlight`), solange ein normales Laden läuft. Ein laufender
    ///   Neuaufbau wird geteilt.
    /// - Scheitert das Löschen des Stores, wird **nicht** geladen; der Fehler geht an den Aufrufer
    ///   und der Vorgang bleibt wiederholbar.
    /// - Ein Fehler beim Löschen der Download-Dateien ist nicht fatal, nur protokolliert
    ///   (Migrator und Kehraus räumen nach).
    public func rebuildLocalStoreAndLoad(
        eraser: any LocalStoreErasing,
        removeDownloadFiles: @escaping @Sendable () throws -> Void,
        using factory: @escaping @Sendable () async throws -> ModelContainer = {
            try ModelContainerFactory.makeContainer(
                syncEnabled: CloudKitSyncPreference.shared.activeSyncEnabled()
            )
        }
    ) async throws -> ModelContainer {
        let task = try state.withLock { state -> Task<ModelContainer, Error> in
            guard !state.claimedForErase else { throw StoreRebuildError.storesClaimedForErase }
            if state.inFlight != nil {
                guard state.inFlightIsRebuild, let existing = state.inFlight else {
                    throw StoreRebuildError.loadInFlight
                }
                return existing
            }
            guard !state.containerEverCreated else {
                throw StoreRebuildError.containerAlreadyLive
            }
            state.generation += 1
            let generation = state.generation
            // Die Test-Bindung des Ereignisstroms überlebt `Task.detached` nicht von selbst.
            let eventScope = ProgrammeGenerationEvents.currentScope
            let task = Task.detached(priority: .userInitiated) {
                defer {
                    self.clearInFlight(ifGeneration: generation)
                }
                return try await ProgrammeGenerationEvents.$currentScope.withValue(eventScope) {
                    try await self.runRebuild(
                        eraser: eraser, removeDownloadFiles: removeDownloadFiles, factory: factory
                    )
                }
            }
            state.inFlight = task
            state.inFlightIsRebuild = true
            return task
        }
        return try await task.value
    }

    /// B-886: Belegt den Bootstrap für die Dauer von `body` (das Notlöschen), damit unter ihm kein
    /// Container entsteht und keiner lebt.
    ///
    /// - Verweigert mit `containerAlreadyLive`, sobald im Prozess je ein Container erfolgreich
    ///   entstand, und mit `loadInFlight`, solange ein Laden oder Neuaufbau läuft. Eine zweite
    ///   Belegung wird mit `storesClaimedForErase` verweigert.
    /// - Währenddessen werfen `load()` und `rebuildLocalStoreAndLoad` `storesClaimedForErase`.
    /// - Die Belegung fällt nach `body` immer, auch bei einem Fehler. Ob danach wieder geladen
    ///   werden darf, entscheidet allein der Aufrufer.
    /// - `nonisolated(nonsending)`: `body` läuft auf dem Actor des Aufrufers (in der App der
    ///   MainActor) und wird nicht über eine Isolationsgrenze geschickt.
    public nonisolated(nonsending) func withExclusiveStoreAccess<T>(
        _ body: () async throws -> T
    ) async throws -> T {
        try state.withLock { state in
            guard !state.claimedForErase else { throw StoreRebuildError.storesClaimedForErase }
            guard state.inFlight == nil else { throw StoreRebuildError.loadInFlight }
            guard !state.containerEverCreated else { throw StoreRebuildError.containerAlreadyLive }
            state.claimedForErase = true
        }
        defer { state.withLock { $0.claimedForErase = false } }
        return try await body()
    }

    /// Ob im Prozess je ein Container erfolgreich entstand. Nur für die Kartenableitung;
    /// maßgeblich bleibt die Prüfung in `withExclusiveStoreAccess`.
    public var hasEverCreatedContainer: Bool {
        state.withLock { $0.containerEverCreated }
    }

    /// Löschen → Download-Dateien → Fabrik-Ladung. Läuft im Slot von `rebuildLocalStoreAndLoad`.
    private func runRebuild(
        eraser: any LocalStoreErasing,
        removeDownloadFiles: @Sendable () throws -> Void,
        factory: @Sendable () async throws -> ModelContainer
    ) async throws -> ModelContainer {
        do {
            // B-904: Löschen und Signal an einer gemeinsamen Stelle.
            try ProgrammeGenerationEvents.postAfterSuccessfulErase { try eraser.erase() }
        } catch {
            Log.storeBootstrap.error(
                "store-rebuild outcome=erase-failed code=\((error as NSError).code, privacy: .public)"
            )
            throw error
        }
        var downloadsRemoved = true
        do {
            try removeDownloadFiles()
        } catch {
            downloadsRemoved = false
            Log.storeBootstrap.error(
                "store-rebuild downloads-failed code=\((error as NSError).code, privacy: .public)"
            )
        }
        do {
            let container = try await factory()
            markContainerCreated()
            Log.storeBootstrap.info(
                "store-rebuild outcome=loaded downloadsRemoved=\(downloadsRemoved, privacy: .public)"
            )
            return container
        } catch {
            Log.storeBootstrap.error(
                """
                store-rebuild outcome=load-failed \
                downloadsRemoved=\(downloadsRemoved, privacy: .public) \
                code=\((error as NSError).code, privacy: .public)
                """
            )
            throw error
        }
    }

    /// Test-Hilfe: leert den In-Flight-Slot zwischen Suites (ohne laufende Arbeit abzubrechen).
    public func resetForTesting() {
        state.withLock {
            $0.generation += 1
            $0.inFlight = nil
            $0.inFlightIsRebuild = false
            $0.containerEverCreated = false
            $0.claimedForErase = false
        }
    }

    private func markContainerCreated() {
        state.withLock { $0.containerEverCreated = true }
    }

    private func clearInFlight(ifGeneration generation: Int) {
        state.withLock {
            guard $0.generation == generation else { return }
            $0.inFlight = nil
            $0.inFlightIsRebuild = false
        }
    }
}
