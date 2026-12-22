import Foundation
import SwiftData
import Synchronization
import Testing
import IPTVModels
@testable import IPTVSync

/// Der Ausstieg aus einem steckengebliebenen Reset (B-728).
///
/// Ohne ihn ist ein dauerhaft scheiternder Schritt eine Sackgasse: Der Marker bleibt laufend,
/// jeder App-Start nimmt ihn wieder auf, scheitert wieder und sperrt wieder — kein Import,
/// kein Download, kein Quellenwechsel, bei jedem Start aufs Neue.
@Suite struct AppResetAbandonTests {
    private func failedRun() async throws -> ResetTestEnvironment {
        let env = try ResetTestEnvironment()
        try env.seed()
        do {
            try await env.runReset(files: FailingFileCleaner())
            Issue.record("Die Dateilöschung hätte scheitern müssen")
        } catch is AppResetError {
            // erwartet
        }
        return env
    }

    @Test func abandonReleasesTheGateAndKeepsTheTruthReadable() async throws {
        let env = try await failedRun()
        #expect(!env.quiesce.mayStart())

        try await ActivityQuiesce.$current.withValue(env.quiesce) {
            try await env.makeEngine().abandon()
        }

        let state = env.stateStore.load()
        #expect(!state.isRunning)
        #expect(state.abandoned)
        #expect(state.lastCompletedStep == .deleteLocal)
        #expect(state.lastFailure != nil)
        #expect(env.quiesce.mayStart())
    }

    @Test func anAbandonedResetIsNotResumedOnTheNextStart() async throws {
        let env = try await failedRun()
        try await ActivityQuiesce.$current.withValue(env.quiesce) {
            try await env.makeEngine().abandon()
        }
        let participantsBefore = env.participant.count

        let didRun = try await env.makeEngine().resumeIfNeeded()

        #expect(!didRun)
        #expect(env.participant.count == participantsBefore)
        #expect(env.stateStore.load().abandoned)
    }

    /// Aufgeben ist kein Endlager: Ein späterer Reset beginnt wieder bei Schritt 1 und räumt
    /// damit auch das weg, was der aufgegebene Lauf liegen ließ.
    @Test func aFreshResetAfterAbandoningStartsOverAndCompletes() async throws {
        let env = try await failedRun()
        try await ActivityQuiesce.$current.withValue(env.quiesce) {
            try await env.makeEngine().abandon()
        }

        try await env.runReset()

        try env.expectEmptyStores()
        #expect(env.fileExists == false)
        #expect(env.stateStore.load() == .idle)
        #expect(env.quiesce.mayStart())
    }

    @Test func repeatedFailuresAtTheSameStepCountUpAndAnotherStepStartsOver() async throws {
        let env = try ResetTestEnvironment()
        try env.seed()
        for erwartet in 1...3 {
            do { try await env.runReset(files: FailingFileCleaner()) } catch {}
            let state = env.stateStore.load()
            #expect(state.failedStep == .deleteFiles)
            #expect(state.failureCount == erwartet)
        }

        // Ein anderer Schritt scheitert: Der Zähler beginnt von vorn, statt den Verdacht
        // eines fremden Schrittes zu erben.
        do {
            try await env.runReset(afterStep: { step in
                if step == .deleteFiles { throw TestInterrupt.after(step) }
            })
        } catch {}
        let state = env.stateStore.load()
        #expect(state.failedStep == .deleteKeychain)
        #expect(state.failureCount == 1)
    }

    /// Ein Absturz mitten im Schritt schreibt keinen Fehler — er darf den Zähler deshalb auch
    /// nicht bewegen. Nachgestellt über einen von Hand gesetzten Marker ohne Fehlschlag.
    @Test func aCrashWithoutARecordedFailureLeavesTheCounterAlone() async throws {
        let env = try ResetTestEnvironment()
        try env.seed()
        env.stateStore.save(AppResetPersistedState(isRunning: true, lastCompletedStep: .deleteSynced))

        let didRun = try await ActivityQuiesce.$current.withValue(env.quiesce) {
            try await env.makeEngine().resumeIfNeeded()
        }

        #expect(didRun)
        #expect(env.stateStore.load().failureCount == 0)
    }

    @Test func abandoningWithoutARunningMarkerDoesNothing() async throws {
        let env = try ResetTestEnvironment()
        try env.seed()
        try await env.makeEngine().abandon()
        #expect(env.stateStore.load() == .idle)

        try await env.runReset()
        try await env.makeEngine().abandon()
        #expect(env.stateStore.load() == .idle)
    }

    /// Aufgeben auf einem NICHT laufenden Marker gibt trotzdem die Sperre frei (B-738). Das
    /// trägt den Fall, in dem schon das allererste Marker-Speichern scheiterte: Die Sperre ist
    /// dann engagiert, obwohl auf der Platte gar kein Marker liegt — ohne diese Freigabe bliebe
    /// die App danach dauerhaft gesperrt, ohne dass Aufgeben etwas dagegen tun könnte.
    @Test func abandonOnAnIdleMarkerReleasesAStrandedGate() async throws {
        let env = try ResetTestEnvironment()
        try env.seed()
        env.quiesce.engage(.resetIncomplete)

        try await ActivityQuiesce.$current.withValue(env.quiesce) {
            try await env.makeEngine().abandon()
        }

        #expect(env.stateStore.load() == .idle)
        #expect(env.quiesce.mayStart())
    }

    /// Ein Absturz schreibt keinen Fehler. Aufgeben muss trotzdem greifen — sonst bleibt
    /// der Marker laufend und jeder Start nimmt denselben Schritt wieder auf.
    @Test func abandonWorksOnARunningMarkerWithoutARecordedFailure() async throws {
        let env = try ResetTestEnvironment()
        try env.seed()
        env.stateStore.save(AppResetPersistedState(isRunning: true, lastCompletedStep: .deleteSynced))
        env.quiesce.engage(.resetInProgress)

        try await ActivityQuiesce.$current.withValue(env.quiesce) {
            try await env.makeEngine().abandon()
        }

        let state = env.stateStore.load()
        #expect(!state.isRunning)
        #expect(state.abandoned)
        #expect(state.lastCompletedStep == .deleteSynced)
        #expect(state.lastFailure == nil)
        #expect(env.quiesce.mayStart())

        let didRun = try await env.makeEngine().resumeIfNeeded()
        #expect(!didRun)
        #expect(try env.syncedCount() > 0)
    }

    /// `run()` darf den Erfolg von `abandon()` nicht erben. Sonst zeigt die Oberfläche
    /// „fertig", obwohl nur aufgegeben wurde und der Bestand noch da ist.
    @Test func aWaitingRunDoesNotInheritAnAbandonSuccess() async throws {
        let env = try await failedRun()
        let hold = Mutex<CheckedContinuation<Void, Never>?>(nil)
        let abandonHolds = Mutex(false)

        let abandonEngine = env.makeEngine(afterAbandonAcquire: {
            await withCheckedContinuation { continuation in
                hold.withLock { $0 = continuation }
                abandonHolds.withLock { $0 = true }
            }
        })
        let runEngine = env.makeEngine()
        let runLock = env.runLock

        try await ActivityQuiesce.$current.withValue(env.quiesce) {
            let abandonTask = Task { try await abandonEngine.abandon() }
            await waitUntil("Aufgeben besitzt den Riegel") {
                abandonHolds.withLock { $0 }
            }
            await waitUntil("Aufgeben hält den Riegel") {
                runLock.testOccupied
            }

            let runTask = Task { try await runEngine.run() }
            await waitUntil("Wiederholen wartet hinter dem Aufgeben") {
                runLock.testWaiterCount == 1
            }

            hold.withLock { waiter in
                waiter?.resume()
                waiter = nil
            }
            try await abandonTask.value
            try await runTask.value
        }

        try env.expectEmptyStores()
        #expect(env.fileExists == false)
        #expect(env.keychain.count >= 2)
        #expect(env.defaults.object(forKey: "appearanceMode") == nil)
        #expect(env.stateStore.load() == .idle)
        #expect(env.quiesce.mayStart())
    }

    /// **Erst festschreiben, dann freigeben.** Eine Freigabe, die den Neustart nicht überlebt,
    /// wäre schlimmer als keine: Der Nutzer sähe die App arbeiten und beim nächsten Start
    /// wieder gesperrt, ohne zu wissen warum.
    @Test func aFailedSaveKeepsTheGateClosed() async throws {
        let store = FailingSaveStore()
        store.seed(AppResetPersistedState(
            isRunning: true,
            lastCompletedStep: .deleteLocal,
            lastFailure: .stepFailed(step: .deleteFiles)
        ))
        store.startFailing()

        let env = try ResetTestEnvironment()
        let engine = AppResetEngine(
            stateStore: store,
            container: env.container,
            files: env.fileCleaner,
            keychain: env.keychain,
            userDefaults: PersistentDomainReset(defaults: env.defaults, domainName: env.domainName),
            runLock: env.runLock
        )
        env.quiesce.engage(.resetIncomplete)

        await ActivityQuiesce.$current.withValue(env.quiesce) {
            await #expect(throws: AppResetError.self) {
                try await engine.abandon()
            }
        }

        #expect(!env.quiesce.mayStart())
        #expect(store.load().isRunning)
        #expect(!store.load().abandoned)
    }

    /// Fail-closed gilt für den Start. Aufgeben ist der Ausgang: der kaputte Zettel
    /// wird beseitigt, die Sperre geht auf, und der Aufrufer sieht, dass der Bestand unklar ist.
    @Test func abandonClearsAnUnreadableMarkerAndReleasesTheGate() async throws {
        let env = try ResetTestEnvironment()
        let store = UnreadableMarkerStore()
        let engine = AppResetEngine(
            stateStore: store,
            container: env.container,
            files: env.fileCleaner,
            keychain: env.keychain,
            userDefaults: PersistentDomainReset(defaults: env.defaults, domainName: env.domainName),
            runLock: env.runLock
        )
        env.quiesce.engage(.resetIncomplete)

        await ActivityQuiesce.$current.withValue(env.quiesce) {
            await #expect(throws: AppResetError.unreadableMarkerAbandoned) {
                try await engine.abandon()
            }
        }

        #expect(store.didClear)
        #expect(env.quiesce.mayStart())
        let didRun = try await engine.resumeIfNeeded()
        #expect(!didRun)
    }

    @Test func abandonOnARealUnreadableFileReleasesTheGate() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appending(path: "reset-abandon-unlesbar-\(UUID().uuidString)", directoryHint: .isDirectory)
        let markerPath = directory.appending(path: "state.json", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: markerPath, withIntermediateDirectories: true)
        let env = try ResetTestEnvironment()
        let store = FileAppResetStateStore(fileURL: markerPath, installID: "this-device")
        let engine = AppResetEngine(
            stateStore: store,
            container: env.container,
            files: env.fileCleaner,
            keychain: env.keychain,
            userDefaults: PersistentDomainReset(defaults: env.defaults, domainName: env.domainName),
            runLock: env.runLock
        )
        env.quiesce.engage(.resetIncomplete)

        await ActivityQuiesce.$current.withValue(env.quiesce) {
            await #expect(throws: AppResetError.unreadableMarkerAbandoned) {
                try await engine.abandon()
            }
        }

        #expect(env.quiesce.mayStart())
        #expect(try store.load() == .idle)
        try? FileManager.default.removeItem(at: directory)
    }

    /// Scheitert selbst das Beseitigen, bleibt die Sperre zu — sonst wäre die Freigabe
    /// nach dem nächsten Start wieder weg.
    @Test func abandonKeepsTheGateClosedWhenTheUnreadableMarkerCannotBeCleared() async throws {
        let env = try ResetTestEnvironment()
        let engine = AppResetEngine(
            stateStore: UnreadableStuckMarkerStore(),
            container: env.container,
            files: env.fileCleaner,
            keychain: env.keychain,
            userDefaults: PersistentDomainReset(defaults: env.defaults, domainName: env.domainName),
            runLock: env.runLock
        )
        env.quiesce.engage(.resetIncomplete)

        await ActivityQuiesce.$current.withValue(env.quiesce) {
            await #expect(throws: AppResetError.markerClearFailed) {
                try await engine.abandon()
            }
        }
        #expect(!env.quiesce.mayStart())
    }
}
