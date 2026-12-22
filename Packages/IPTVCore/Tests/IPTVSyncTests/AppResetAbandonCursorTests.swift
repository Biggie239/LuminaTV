import Foundation
import Synchronization
import SwiftData
import Testing
import IPTVModels
@testable import IPTVSync

/// Aufgeben und fehlender Cursor (B-743).
///
/// Ausgelagert aus `AppResetBroadcastTests`: Dort geht es um das Senden, hier um die beiden
/// Abschlusswege, an denen die Nummer sonst nicht bestätigt worden wäre. Zwei Geschichten, zwei
/// Dateien — und beide Typen bleiben unter der Größengrenze des Projekts.
///
/// `.serialized` aus demselben Grund wie die Nachbarsuite: Jede Prüfung baut einen eigenen
/// In-Memory-Container samt vollem Schema.
@Suite(.serialized) struct AppResetAbandonCursorTests {
    private final class ScopedKeychainSpy: AppResetKeychainCleaning, Sendable {
        func deleteAllCredentials() {}
        func remainingCount() -> Int { 0 }
        func deleteOrphanedCredentials() {}
        func remainingOrphanedCount() -> Int { 0 }
        func deleteLocalCredentials() {}
        func remainingLocalCount() -> Int { 0 }
    }

    private final class ScopedFileSpy: AppResetFileCleaning, Sendable {
        func removeResetFiles() {}
        func remainingCount() -> Int { 0 }
        func removeCatalogFiles() {}
        func remainingCatalogCount() -> Int { 0 }
    }

    private final class ScopedDefaultsSpy: AppResetUserDefaultsCleaning, Sendable {
        func removePersistentDomain() {}
        func remainingCount() -> Int { 0 }
        func removeSourceScopedKeys() {}
        func remainingSourceScopedCount() -> Int { 0 }
    }

    // --- Aufgeben eines Fernlaufs ---

    /// **Ein aufgegebener Fernreset kommt nicht wieder** (Entscheid 12 des Plans).
    ///
    /// Vorher schrieb nur der Erfolgsweg den Cursor. Wer einen ferngesteuerten Lauf aufgab, sah
    /// beim nächsten Start dieselbe Signalzeile erneut als neu — die App bot einen Reset an, den
    /// der Nutzer ausdrücklich abgelehnt hatte.
    @Test func abandoningARemoteRunMarksItsNumberAsDone() async throws {
        for scope in [
            AppResetScope.remoteCleanup(number: 21), .remoteFull(number: 21)
        ] {
            let container = try ModelContainerFactory.makeInMemoryContainer()
            let marker = MemoryAppResetStateStore()
            let cursor = MemoryResetSignalCursorStore()
            let quiesce = ActivityQuiesce()
            let engine = AppResetEngine(
                stateStore: marker,
                container: container,
                files: ScopedFileSpy(),
                keychain: ScopedKeychainSpy(),
                userDefaults: ScopedDefaultsSpy(),
                runLock: AppResetRunLock(),
                cursorStore: cursor,
                afterStep: { step in
                    if step == .deleteSynced { throw TestInterrupt.after(.deleteSynced) }
                }
            )

            try await ActivityQuiesce.$current.withValue(quiesce) {
                _ = try? await engine.run(scope: scope)
                try await engine.abandon()
            }

            #expect(cursor.load()?.executedNumber == 21, "Scope \(scope): Nummer nicht bestätigt.")

            // Die eigentliche Zusage: Dasselbe Signal löst danach nichts mehr aus.
            let signal = ResetSignalSighting(
                number: 21, wipesDeviceState: true, createdAt: Date(timeIntervalSince1970: 0)
            )
            #expect(
                ResetSignalDecider.decide(
                    cursor: cursor.load(), signals: [signal], ownMarkerIsBusy: false
                ) == .nichts,
                "Scope \(scope): Der aufgegebene Vorgang käme wieder."
            )
        }
    }

    /// Ein Lauf **ohne** Scope darf beim Aufgeben nichts schreiben — es gibt keine Nummer.
    @Test func abandoningALegacyRunWritesNoCursor() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let marker = MemoryAppResetStateStore()
        let cursor = MemoryResetSignalCursorStore()
        let engine = AppResetEngine(
            stateStore: marker,
            container: container,
            files: ScopedFileSpy(),
            keychain: ScopedKeychainSpy(),
            userDefaults: ScopedDefaultsSpy(),
            runLock: AppResetRunLock(),
            cursorStore: cursor,
            afterStep: { step in
                if step == .deleteSynced { throw TestInterrupt.after(.deleteSynced) }
            }
        )

        try await ActivityQuiesce.$current.withValue(ActivityQuiesce()) {
            _ = try? await engine.run()
            try await engine.abandon()
        }

        #expect(cursor.load() == nil)
    }

    /// **Ein Fernlauf ohne Cursor-Speicher darf nicht erfolgreich enden.**
    ///
    /// Vorher schwieg `commitCursor` bei fehlendem Speicher; der Lauf schloss ab, der Marker
    /// fiel, und beim nächsten Signal-Check wäre dieselbe Zeile wieder neu gewesen. Jetzt wirft
    /// er, und der Marker bleibt stehen — fail-closed.
    @Test func aRemoteRunWithoutACursorStoreFailsAndKeepsItsMarker() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let marker = MemoryAppResetStateStore()
        let engine = AppResetEngine(
            stateStore: marker,
            container: container,
            files: ScopedFileSpy(),
            keychain: ScopedKeychainSpy(),
            userDefaults: ScopedDefaultsSpy(),
            runLock: AppResetRunLock(),
            cursorStore: nil
        )

        await #expect(throws: (any Error).self) {
            try await ActivityQuiesce.$current.withValue(ActivityQuiesce()) {
                try await engine.run(scope: .remoteFull(number: 4))
            }
        }

        let stand = marker.load()
        #expect(stand.isRunning, "Der Marker muss stehen bleiben, sonst gilt der Lauf als erledigt.")
        #expect(stand.scope == .remoteFull(number: 4))
    }
}
