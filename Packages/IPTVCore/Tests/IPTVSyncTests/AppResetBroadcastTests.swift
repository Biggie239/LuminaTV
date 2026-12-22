import Foundation
import Synchronization
import SwiftData
import Testing
import IPTVModels
@testable import IPTVSync

/// Broadcast und ferngesteuerte Läufe (B-743).
///
/// Diese Suite prüft die **Reihenfolgen, die Verträge sind** (Fallstrick 3 des Plans): Cursor vor
/// Signal beim Auslöser, Cursor vor Marker-`clear()` beim Ausführer. Jede Abweichung erzeugt
/// entweder einen Selbst-Trigger oder einen Vorgang, der immer wiederkommt.
/// **`.serialized`:** Jede Prüfung baut einen eigenen In-Memory-Container samt vollem Schema.
/// Nebenläufig gestartet stehen davon ein Dutzend gleichzeitig im Simulator, und der Testprozess
/// wurde dabei reproduzierbar abgeschossen („signal kill", wechselnde Opfer in fremden Suiten).
/// Serialisiert laufen sie in derselben Zeit und ohne den Speicherberg.
@Suite(.serialized) struct AppResetBroadcastTests {
    /// Zählt Aufrufe getrennt nach voll und aufräumend — der Beleg, dass die Aufräum-Variante
    /// die breiten Wege gar nicht erst betritt.
    private final class ScopedKeychainSpy: AppResetKeychainCleaning, Sendable {
        private let voll = Mutex(0)
        private let verwaist = Mutex(0)
        var vollCount: Int { voll.withLock { $0 } }
        var verwaistCount: Int { verwaist.withLock { $0 } }

        func deleteAllCredentials() { voll.withLock { $0 += 1 } }
        func remainingCount() -> Int { 0 }
        func deleteOrphanedCredentials() { verwaist.withLock { $0 += 1 } }
        func remainingOrphanedCount() -> Int { 0 }
        func deleteLocalCredentials() {}
        func remainingLocalCount() -> Int { 0 }
    }

    private final class ScopedFileSpy: AppResetFileCleaning, Sendable {
        private let voll = Mutex(0)
        private let katalog = Mutex(0)
        var vollCount: Int { voll.withLock { $0 } }
        var katalogCount: Int { katalog.withLock { $0 } }

        func removeResetFiles() { voll.withLock { $0 += 1 } }
        func remainingCount() -> Int { 0 }
        func removeCatalogFiles() { katalog.withLock { $0 += 1 } }
        func remainingCatalogCount() -> Int { 0 }
    }

    private final class ScopedDefaultsSpy: AppResetUserDefaultsCleaning, Sendable {
        private let domain = Mutex(0)
        private let quellenbezogen = Mutex(0)
        var domainCount: Int { domain.withLock { $0 } }
        var quellenbezogenCount: Int { quellenbezogen.withLock { $0 } }

        func removePersistentDomain() { domain.withLock { $0 += 1 } }
        func remainingCount() -> Int { 0 }
        func removeSourceScopedKeys() { quellenbezogen.withLock { $0 += 1 } }
        func remainingSourceScopedCount() -> Int { 0 }
    }

    private struct Umgebung {
        let container: ModelContainer
        let marker: MemoryAppResetStateStore
        let cursor: MemoryResetSignalCursorStore
        let keychain: ScopedKeychainSpy
        let dateien: ScopedFileSpy
        let defaults: ScopedDefaultsSpy
        let engine: AppResetEngine
        /// **Eigene Sperr-Instanz je Umgebung.** `ActivityQuiesce.current` ist eine
        /// Task-lokale mit geteilter Vorgabe; ein Lauf, der die geteilte Sperre engagiert und
        /// scheitert, ließe sie zu — und Swift Testing führt die Tests eines Ziels nebenläufig
        /// im selben Prozess aus. Der erste absichtlich scheiternde Reset brächte damit jeden
        /// anderen Test zum Fallen. Bindung wie im Bestand (`ResetTestEnvironment.runReset`).
        let quiesce: ActivityQuiesce

        func run(_ scope: AppResetScope?) async throws {
            try await ActivityQuiesce.$current.withValue(quiesce) {
                if let scope {
                    try await engine.run(scope: scope)
                } else {
                    try await engine.run()
                }
            }
        }
    }

    private func umgebung(cursorStand: ResetSignalCursor? = nil) throws -> Umgebung {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let marker = MemoryAppResetStateStore()
        let cursor = MemoryResetSignalCursorStore(initial: cursorStand)
        let keychain = ScopedKeychainSpy()
        let dateien = ScopedFileSpy()
        let defaults = ScopedDefaultsSpy()
        return Umgebung(
            container: container,
            marker: marker,
            cursor: cursor,
            keychain: keychain,
            dateien: dateien,
            defaults: defaults,
            engine: AppResetEngine(
                stateStore: marker,
                container: container,
                files: dateien,
                keychain: keychain,
                userDefaults: defaults,
                runLock: AppResetRunLock(),
                cursorStore: cursor
            ),
            quiesce: ActivityQuiesce()
        )
    }

    private func signale(in container: ModelContainer) throws -> [ResetSignal] {
        try ModelContext(container).fetch(
            FetchDescriptor<ResetSignal>(sortBy: [SortDescriptor(\ResetSignal.number)])
        )
    }

    // --- Der eigene Lauf sendet ---

    @Test func ownRunWritesExactlyOneSignal() async throws {
        let u = try umgebung()
        try await u.run(.own(broadcastWipesDeviceState: true))

        let zeilen = try signale(in: u.container)
        #expect(zeilen.count == 1)
        #expect(zeilen.first?.number == 1)
        #expect(zeilen.first?.wipesDeviceState == true)
    }

    /// Die Schalterstellung reist mit — sie ist der ganze Unterschied zwischen den beiden
    /// Fernwirkungen.
    @Test func theSwitchTravelsWithTheSignal() async throws {
        let u = try umgebung()
        try await u.run(.own(broadcastWipesDeviceState: false))
        #expect(try signale(in: u.container).first?.wipesDeviceState == false)
    }

    /// **Cursor vor Signal.** Nach dem eigenen Lauf steht der Cursor auf der vergebenen Nummer —
    /// das eigene Gerät reagiert deshalb nie auf die eigene Nachricht.
    @Test func theTriggeringDeviceNeverReactsToItsOwnSignal() async throws {
        let u = try umgebung()
        try await u.run(.own(broadcastWipesDeviceState: true))

        let cursor = u.cursor.load()
        let gesichtet = try AppResetEngine.sightings(in: ModelContext(u.container))
        #expect(cursor?.executedNumber == 1)
        #expect(
            ResetSignalDecider.decide(cursor: cursor, signals: gesichtet, ownMarkerIsBusy: false)
                == .nichts
        )
    }

    /// Die Nummer baut auf dem auf, was das Gerät kennt.
    @Test func theNumberContinuesAboveAnExistingCursor() async throws {
        let u = try umgebung(
            cursorStand: ResetSignalCursor(executedNumber: 4, baselineDate: .distantPast)
        )
        try await u.run(.own(broadcastWipesDeviceState: true))
        #expect(try signale(in: u.container).first?.number == 5)
    }

    /// Ein **ferngesteuerter** Lauf sendet nie — sonst entstünde eine Kaskade über alle Geräte.
    @Test func remoteRunsNeverBroadcast() async throws {
        let voll = try umgebung()
        try await voll.run(.remoteFull(number: 3))
        #expect(try signale(in: voll.container).isEmpty)

        let auf = try umgebung()
        try await auf.run(.remoteCleanup(number: 3))
        #expect(try signale(in: auf.container).isEmpty)
    }

    /// Ein Altmarker ohne Scope sendet ebenfalls nicht — wer beim Update mitten im Reset steckte,
    /// hat den Schalter nie gesehen.
    @Test func aLegacyRunWithoutScopeDoesNotBroadcast() async throws {
        let u = try umgebung()
        try await u.run(nil)
        #expect(try signale(in: u.container).isEmpty)
    }

    // --- Ferngesteuerte Läufe schreiben den Cursor ---

    @Test func remoteRunsCommitTheCursor() async throws {
        let u = try umgebung()
        try await u.run(.remoteCleanup(number: 8))
        #expect(u.cursor.load()?.executedNumber == 8)
    }

    /// Der Cursor geht nie zurück. Ein spät nachgeholtes kleineres Signal darf einen weiter
    /// fortgeschrittenen Stand nicht zurückdrehen.
    @Test func theCursorNeverMovesBackwards() async throws {
        let u = try umgebung(
            cursorStand: ResetSignalCursor(executedNumber: 12, baselineDate: .distantPast)
        )
        try await u.run(.remoteFull(number: 5))
        #expect(u.cursor.load()?.executedNumber == 12)
    }

    /// Die Basislinie überlebt einen ausgeführten Lauf — sie sagt, ab wann dieses Gerät Signale
    /// für sich gelten lässt, und das ändert ein Reset nicht.
    @Test func theBaselineSurvivesARemoteRun() async throws {
        let basis = Date(timeIntervalSince1970: 777_000)
        let u = try umgebung(cursorStand: ResetSignalCursor(executedNumber: 1, baselineDate: basis))
        try await u.run(.remoteFull(number: 2))
        #expect(u.cursor.load()?.baselineDate == basis)
    }

    // --- Die Aufräum-Variante fasst weniger an ---

    /// **Der Kern von Entscheid 4:** Downloads und allgemeine Einstellungen bleiben. Belegt über
    /// die Zähler der breiten Wege — sie dürfen gar nicht erst gerufen werden.
    @Test func cleanupNeverTouchesTheBroadPaths() async throws {
        let u = try umgebung()
        try await u.run(.remoteCleanup(number: 2))

        #expect(u.keychain.vollCount == 0)
        #expect(u.dateien.vollCount == 0)
        #expect(u.defaults.domainCount == 0)
        #expect(u.keychain.verwaistCount > 0)
        #expect(u.dateien.katalogCount > 0)
        #expect(u.defaults.quellenbezogenCount > 0)
    }

    /// Der volle Fernlauf betritt umgekehrt genau die breiten Wege und keinen der schmalen.
    @Test func remoteFullTakesTheBroadPaths() async throws {
        let u = try umgebung()
        try await u.run(.remoteFull(number: 2))

        #expect(u.keychain.vollCount > 0)
        #expect(u.dateien.vollCount > 0)
        #expect(u.defaults.domainCount > 0)
        #expect(u.keychain.verwaistCount == 0)
        #expect(u.dateien.katalogCount == 0)
        #expect(u.defaults.quellenbezogenCount == 0)
    }

    /// Am echten Container: Katalog leer, Downloads unangetastet.
    @Test func cleanupClearsTheCatalogAndKeepsDownloads() async throws {
        let u = try umgebung()
        let context = ModelContext(u.container)
        context.insert(CachedSourceMeta(sourceID: UUID(), lastRefreshedAt: Date()))
        context.insert(
            OfflineDownload(streamID: "s1", sourceID: UUID(), kind: .vod, displayTitle: "Film")
        )
        try context.save()

        try await u.run(.remoteCleanup(number: 2))

        let danach = ModelContext(u.container)
        #expect(try danach.fetchCount(FetchDescriptor<CachedSourceMeta>()) == 0)
        #expect(try danach.fetchCount(FetchDescriptor<OfflineDownload>()) == 1)
    }

    /// Der volle Fernlauf räumt beide Partitionen.
    @Test func remoteFullClearsDownloadsToo() async throws {
        let u = try umgebung()
        let context = ModelContext(u.container)
        context.insert(CachedSourceMeta(sourceID: UUID(), lastRefreshedAt: Date()))
        context.insert(
            OfflineDownload(streamID: "s1", sourceID: UUID(), kind: .vod, displayTitle: "Film")
        )
        try context.save()

        try await u.run(.remoteFull(number: 2))

        let danach = ModelContext(u.container)
        #expect(try danach.fetchCount(FetchDescriptor<CachedSourceMeta>()) == 0)
        #expect(try danach.fetchCount(FetchDescriptor<OfflineDownload>()) == 0)
    }

    /// **Die Nachricht überlebt jeden Lauf.** Sie ist der einzige synchronisierte Typ, den der
    /// Reset stehen lässt — löschte er sie, erreichte sie kein anderes Gerät.
    @Test func noRunDeletesTheSignalTable() async throws {
        for scope in [
            AppResetScope.remoteFull(number: 2), .remoteCleanup(number: 2)
        ] {
            let u = try umgebung()
            let context = ModelContext(u.container)
            context.insert(ResetSignal(number: 2, wipesDeviceState: true, createdAt: Date()))
            try context.save()

            try await u.run(scope)

            #expect(try signale(in: u.container).count == 1, "Scope \(scope) hat die Nachricht gelöscht.")
        }
    }

    // --- Der Scope steht im Marker ---

    /// Ein Absturz mitten im Lauf muss mit dem **richtigen** Plan fortgesetzt werden. Der Scope
    /// steht deshalb im Marker, nicht nur im Arbeitsspeicher.
    @Test func theScopeIsPersistedInTheMarker() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let marker = MemoryAppResetStateStore()
        let engine = AppResetEngine(
            stateStore: marker,
            container: container,
            files: ScopedFileSpy(),
            keychain: ScopedKeychainSpy(),
            userDefaults: ScopedDefaultsSpy(),
            runLock: AppResetRunLock(),
            cursorStore: MemoryResetSignalCursorStore(),
            afterStep: { step in
                if step == .deleteSynced { throw TestInterrupt.after(.deleteSynced) }
            }
        )

        _ = try? await ActivityQuiesce.$current.withValue(ActivityQuiesce()) {
            try await engine.run(scope: .remoteCleanup(number: 42))
        }

        #expect(marker.load().scope == .remoteCleanup(number: 42))
    }

    /// Ohne Cursor-Speicher gibt es keinen Ort, an dem die vergebene Nummer den Reset überlebt.
    /// Dann muss der Broadcast **sichtbar scheitern**, statt eine Nachricht zu senden, die das
    /// eigene Gerät beim nächsten Start für fremd hält.
    @Test func broadcastWithoutACursorStoreFailsLoudly() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let engine = AppResetEngine(
            stateStore: MemoryAppResetStateStore(),
            container: container,
            files: ScopedFileSpy(),
            keychain: ScopedKeychainSpy(),
            userDefaults: ScopedDefaultsSpy(),
            runLock: AppResetRunLock(),
            cursorStore: nil
        )

        await #expect(throws: (any Error).self) {
            try await ActivityQuiesce.$current.withValue(ActivityQuiesce()) {
                try await engine.run(scope: .own(broadcastWipesDeviceState: true))
            }
        }
        #expect(try signale(in: container).isEmpty)
    }
}
