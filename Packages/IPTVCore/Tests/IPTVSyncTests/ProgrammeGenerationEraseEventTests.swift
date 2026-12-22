import Testing
import Foundation
import Synchronization
import SwiftData
import IPTVModels
@testable import IPTVSync

/// **Alle dateibasierten Löschwege senden das Ereignis — nach Erfolg und nie bei Fehler**
/// (B-904; Fehlerklasse „Bestand verschwindet, Abnehmer erfährt es nicht").
///
/// Die Wege: `.eraseLocalStores` im lokalen Reset, die Wiederholung `reassertLocalReset()` nach
/// fehlgeschlagenem Marker-Abschluss, Schritt 7 des Notlöschens und der Neuaufbau des lokalen
/// Stores beim Start (`rebuildLocalStoreAndLoad`). Jeder läuft durch
/// `ProgrammeGenerationEvents.postAfterSuccessfulErase`.
///
/// Der Strom ist prozessweit; jeder Test bindet deshalb einen eigenen `currentScope` und zählt nur
/// Ereignisse aus ihm. Das Ende der Sammlung markiert ein selbst gesendetes Ende-Zeichen.
@Suite struct ProgrammeGenerationEraseEventTests {
    private struct Probe {
        let scope = UUID()
        let stream = ProgrammeGenerationEvents.events()

        func bound<T>(_ body: () async throws -> T) async rethrows -> T {
            try await ProgrammeGenerationEvents.$currentScope.withValue(scope) { try await body() }
        }

        /// Alle Ereignisse „jede Quelle“ aus diesem Scope bis zum Ende-Zeichen.
        func allSourceEvents() async -> Int {
            let ende = UUID()
            ProgrammeGenerationEvents.$currentScope.withValue(scope) {
                ProgrammeGenerationEvents.post(sourceID: ende)
            }
            var count = 0
            for await event in stream {
                guard event.scope == scope else { continue }
                if event.sourceID == ende { break }
                if event.sourceID == nil { count += 1 }
            }
            return count
        }
    }

    /// Löscht nichts; wirft bei den benannten Aufrufnummern (1-basiert).
    private final class ScriptedEraser: AppResetStoreErasing, Sendable {
        private let calls = Mutex(0)
        private let failingCalls: Set<Int>
        init(failingCalls: Set<Int> = []) { self.failingCalls = failingCalls }
        var count: Int { calls.withLock { $0 } }
        func erase() throws {
            let number = calls.withLock { value -> Int in value += 1; return value }
            if failingCalls.contains(number) { throw LocalStoreEraserError.residualFiles(count: 1) }
        }
    }

    private struct ScriptedLocalEraser: LocalStoreErasing {
        let fails: Bool
        func erase() throws { if fails { throw LocalStoreEraserError.residualFiles(count: 1) } }
        func remainingCount() -> Int { fails ? 1 : 0 }
    }

    private func runOwnLocal(_ env: ResetTestEnvironment, eraser: ScriptedEraser) async throws {
        try await ActivityQuiesce.$current.withValue(env.quiesce) {
            try await env.makeEngine(storeEraser: eraser).run(scope: .ownLocal)
        }
    }

    // MARK: Weg 1: Schritt `.eraseLocalStores` des lokalen Resets

    @Test func theLocalEraseStepSendsOneEventOnSuccess() async throws {
        let env = try ResetTestEnvironment()
        try env.seed()
        let probe = Probe()
        try await probe.bound { try await runOwnLocal(env, eraser: ScriptedEraser()) }
        #expect(await probe.allSourceEvents() == 1)
    }

    @Test func theLocalEraseStepSendsNoEventOnFailure() async throws {
        let env = try ResetTestEnvironment()
        try env.seed()
        let probe = Probe()
        await #expect(throws: (any Error).self) {
            try await probe.bound { try await runOwnLocal(env, eraser: ScriptedEraser(failingCalls: [1])) }
        }
        #expect(await probe.allSourceEvents() == 0)
    }

    // MARK: Weg 2: Wiederholung `reassertLocalReset()` nach fehlgeschlagenem Marker-Abschluss

    private func runWithFailingMarkerClear(
        env: ResetTestEnvironment, eraser: ScriptedEraser
    ) -> AppResetEngine {
        AppResetEngine(
            stateStore: OnceFailingClearStore(),
            container: env.container,
            files: env.fileCleaner,
            keychain: env.keychain,
            userDefaults: PersistentDomainReset(defaults: env.defaults, domainName: env.domainName),
            participants: [env.participant],
            runLock: env.runLock,
            storeEraser: eraser,
            afterStep: { _ in }
        )
    }

    @Test func theReassertionAfterAFailedMarkerClearSendsItsOwnEvent() async throws {
        let env = try ResetTestEnvironment()
        try env.seed()
        let eraser = ScriptedEraser()
        let engine = runWithFailingMarkerClear(env: env, eraser: eraser)
        let probe = Probe()
        await #expect(throws: AppResetError.markerClearFailed) {
            try await probe.bound {
                try await ActivityQuiesce.$current.withValue(env.quiesce) { try await engine.run(scope: .ownLocal) }
            }
        }
        // Der erste Lauf hat gelöscht (ein Ereignis); die Wiederholung löscht erneut (zweites).
        try await probe.bound {
            try await ActivityQuiesce.$current.withValue(env.quiesce) { try await engine.run() }
        }
        #expect(eraser.count == 2)
        #expect(await probe.allSourceEvents() == 2)
    }

    @Test func aFailingReassertionSendsNoEvent() async throws {
        let env = try ResetTestEnvironment()
        try env.seed()
        let eraser = ScriptedEraser(failingCalls: [2])
        let engine = runWithFailingMarkerClear(env: env, eraser: eraser)
        let probe = Probe()
        await #expect(throws: AppResetError.markerClearFailed) {
            try await probe.bound {
                try await ActivityQuiesce.$current.withValue(env.quiesce) { try await engine.run(scope: .ownLocal) }
            }
        }
        await #expect(throws: (any Error).self) {
            try await probe.bound {
                try await ActivityQuiesce.$current.withValue(env.quiesce) { try await engine.run() }
            }
        }
        #expect(eraser.count == 2)
        // Nur das Ereignis des erfolgreichen ersten Löschens; die gescheiterte Wiederholung sendet nichts.
        #expect(await probe.allSourceEvents() == 1)
    }

    // MARK: Weg 3: Notlöschen, Schritt 7

    @Test func theEmergencyWipeSendsOneEventOnSuccess() async throws {
        let env = try EmergencyHarness(marker: EmergencyHarness.runningMarker())
        let probe = Probe()
        try await probe.bound { try await env.run(EmergencyHarness.keepsWithPIN) }
        #expect(await probe.allSourceEvents() == 1)
    }

    @Test func theEmergencyWipeSendsNoEventWhenTheStoreFilesStay() async throws {
        let env = try EmergencyHarness(marker: EmergencyHarness.runningMarker())
        env.storeFiles.failNext(1)
        let probe = Probe()
        await #expect(throws: AppResetError.self) {
            try await probe.bound { try await env.run(EmergencyHarness.keepsWithPIN) }
        }
        #expect(await probe.allSourceEvents() == 0)
    }

    // MARK: Weg 4: Neuaufbau des lokalen Stores beim Start

    @Test func theStartupRebuildSendsOneEventOnSuccess() async throws {
        let bootstrap = ModelContainerBootstrap()
        let probe = Probe()
        let container = try await probe.bound {
            try await bootstrap.rebuildLocalStoreAndLoad(
                eraser: ScriptedLocalEraser(fails: false), removeDownloadFiles: {},
                using: { try ModelContainerFactory.makeInMemoryContainer() }
            )
        }
        withExtendedLifetime(container) {}
        #expect(await probe.allSourceEvents() == 1)
    }

    @Test func theStartupRebuildSendsNoEventWhenErasingFails() async throws {
        let bootstrap = ModelContainerBootstrap()
        let probe = Probe()
        await #expect(throws: LocalStoreEraserError.residualFiles(count: 1)) {
            try await probe.bound {
                try await bootstrap.rebuildLocalStoreAndLoad(
                    eraser: ScriptedLocalEraser(fails: true), removeDownloadFiles: {},
                    using: { try ModelContainerFactory.makeInMemoryContainer() }
                )
            }
        }
        #expect(await probe.allSourceEvents() == 0)
    }

    // MARK: Die gemeinsame Stelle selbst

    @Test func theSharedHelperPostsOnlyAfterTheErasureReturned() async throws {
        let probe = Probe()
        struct Boom: Error {}
        await #expect(throws: Boom.self) {
            try await probe.bound { try ProgrammeGenerationEvents.postAfterSuccessfulErase { throw Boom() } }
        }
        #expect(await probe.allSourceEvents() == 0)
        await probe.bound { ProgrammeGenerationEvents.postAfterSuccessfulErase {} }
        #expect(await probe.allSourceEvents() == 1)
    }

    // MARK: Tabellenwege des Resets (Erfolg; das Speichern ist nicht von außen zum Scheitern zu bringen)

    @Test func theCatalogCleanupSendsAnEventForAllSources() async throws {
        let env = try ResetTestEnvironment()
        try env.seed()
        let probe = Probe()
        try await probe.bound {
            try await ActivityQuiesce.$current.withValue(env.quiesce) {
                try await env.makeEngine(cursorStore: MemoryResetSignalCursorStore(initial: nil))
                    .run(scope: .remoteCleanup(number: 1))
            }
        }
        #expect(await probe.allSourceEvents() >= 1)
    }

    @Test func theFullLocalTableDeletionSendsAnEventForAllSources() async throws {
        let env = try ResetTestEnvironment()
        try env.seed()
        let probe = Probe()
        try await probe.bound { try await env.runReset() }
        #expect(await probe.allSourceEvents() >= 1)
    }
}
