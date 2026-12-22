import Foundation
import Synchronization
import SwiftData
import Testing
import IPTVModels
import IPTVProviders
@testable import IPTVSync

@Suite struct AppResetEngineTests {
    /// B-743: bewusst über `legacySteps` statt `allCases`. Diese Suite stellt den **eigenen
    /// Voll-Lauf** nach; die Schritte des Aufräum-Wegs und der Broadcast gehören anderen Läufen
    /// und haben eigene Suiten. Über `allCases` zu laufen prüfte sie in einem Ablauf, der sie
    /// gar nicht ausführt.
    @Test(arguments: AppResetPlan.legacySteps)
    func resumeAfterInterruptionAtEachStep(_ step: AppResetStep) async throws {
        let env = try ResetTestEnvironment()
        try env.seed()

        do {
            try await env.runReset(interruptAfter: step)
            Issue.record("Der Lauf hätte nach \(step) abbrechen müssen")
        } catch {
            // erwartet — der simulierte Absturz wird zum Schrittfehler
        }

        try env.expectState(afterCompleting: step)

        try await env.runReset()
        try env.expectEmptyStores()
        #expect(env.fileExists == false)
        #expect(env.defaults.object(forKey: "appearanceMode") == nil)
        #expect(env.keychain.count >= 2)
        #expect(env.quiesce.mayStart())
        #expect(env.stateStore.load() == .idle)
    }

    @Test func resumeAfterCrashReengagesAFreshGate() async throws {
        let env = try ResetTestEnvironment()
        try env.seed()
        do {
            try await env.runReset(interruptAfter: .deleteSynced)
            Issue.record("Der Lauf hätte nach deleteSynced abbrechen müssen")
        } catch {
            // erwartet — der Test-Abbruch wird zum Schrittfehler
        }

        let freshGate = ActivityQuiesce()
        #expect(freshGate.mayStart())
        try await env.runReset(quiesce: freshGate)

        #expect(env.stateStore.load() == .idle)
        #expect(freshGate.mayStart())
        try env.expectEmptyStores()
    }

    @Test func resumeKeepsAFreshGateClosedUntilTheLastStep() async throws {
        let env = try ResetTestEnvironment()
        try env.seed()
        do {
            try await env.runReset(interruptAfter: .deleteSynced)
        } catch {}

        let freshGate = ActivityQuiesce()
        let seenOpenDuringRemaining = Mutex(false)
        try await env.runReset(
            quiesce: freshGate,
            afterStep: { _ in
                if freshGate.mayStart() { seenOpenDuringRemaining.withLock { $0 = true } }
            }
        )

        #expect(!seenOpenDuringRemaining.withLock { $0 })
        #expect(freshGate.mayStart())
    }

    @Test func aJoinerInheritsTheFailureOfTheRunningReset() async throws {
        let env = try ResetTestEnvironment()
        try env.seed()
        let started = Mutex(false)
        let first = env.makeEngine(
            files: FailingFileCleaner(),
            afterStep: { step in
                if step == .deleteLocal {
                    started.withLock { $0 = true }
                    try await Task.sleep(for: .milliseconds(40))
                }
            }
        )
        await ActivityQuiesce.$current.withValue(env.quiesce) {
            let firstTask = Task { try await first.run() }
            await waitUntil("erster Lauf steht vor dem Dateischritt") {
                started.withLock { $0 }
            }
            await #expect(throws: AppResetError.self) {
                try await env.makeEngine(files: FailingFileCleaner()).run()
            }
            await #expect(throws: AppResetError.self) {
                try await firstTask.value
            }
        }
        let status = try await env.makeEngine().status()
        #expect(status.isRunning)
        #expect(status.lastFailure != nil)
        #expect(env.quiesce.blockReason == .resetIncomplete)
    }

    @Test func aFailedStepIsQueryableAndImportDoesNotDisappearSilently() async throws {
        let env = try ResetTestEnvironment()
        try env.seed()
        do {
            try await env.runReset(files: FailingFileCleaner())
            Issue.record("Dateilöschung hätte scheitern müssen")
        } catch is AppResetError {
            // erwartet
        }

        let status = try await env.makeEngine().status()
        #expect(status.isRunning)
        #expect(status.lastFailure != nil)
        #expect(env.quiesce.blockReason == .resetIncomplete)

        let importer = SourceImporter(
            transport: HTTPTransport { _ in
                Issue.record("Import darf nach einem unvollständigen Reset nicht starten")
                throw URLError(.notConnectedToInternet)
            },
            store: InMemoryCredentialStore(),
            cache: ChannelCacheRepository.make(modelContainer: env.container)
        )
        let source = SourceSnapshot(
            id: env.sourceID, kind: .xtream, displayName: "Testanbieter B",
            credentialRef: UUID(), createdAt: Date()
        )
        await ActivityQuiesce.$current.withValue(env.quiesce) {
            await #expect(throws: ActivityQuiesced.self) {
                _ = try await importer.import(source)
            }
            #expect(ResetGate.refuse()?.reason == .resetIncomplete)
        }
    }

    /// **Die Nachbedingung, nicht der Merker.** Zwischen der Sperrprüfung eines Trichters und
    /// seinem Speichern kann die Sperre zufallen — ein Schreibvorgang, der die Prüfung gerade
    /// passiert hatte, landet dann trotzdem. Dieser Test schmuggelt genau so einen Nachzügler
    /// ein, nachdem die Tabellen schon geräumt waren, und verlangt, dass der Reset trotzdem
    /// leer endet. Ohne den Nachfege-Schritt bliebe die Zeile liegen.
    @Test func aRowWrittenAfterTheDeletionStepsIsSweptBeforeTheMarkerFalls() async throws {
        let env = try ResetTestEnvironment()
        try env.seed()

        try await env.runReset(afterStep: { [container = env.container, sourceID = env.sourceID] step in
            guard step == .deleteUserDefaults else { return }
            let straggler = ModelContext(container)
            straggler.insert(WatchProgress(streamID: "nachzuegler", sourceID: sourceID))
            straggler.insert(CachedChannel(name: "Nachzuegler", sourceID: sourceID))
            try straggler.save()
        })

        try env.expectEmptyStores()
        #expect(env.stateStore.load() == .idle)
        #expect(env.quiesce.mayStart())
    }

    /// Ein Nachzügler *nach* dem ersten Nachfege-Löschen muss den zweiten Durchgang auslösen.
    /// Ohne die Zählung bliebe die Zeile, und der Marker fiele trotzdem.
    @Test func aRowWrittenAfterTheSweepDeletesIsRemovedBeforeTheMarkerFalls() async throws {
        let env = try ResetTestEnvironment()
        try env.seed()

        try await env.runReset(afterSweepDeletes: { [container = env.container, sourceID = env.sourceID] in
            let straggler = ModelContext(container)
            straggler.insert(WatchProgress(streamID: "nach-dem-fegen", sourceID: sourceID))
            straggler.insert(CachedChannel(name: "Nach dem Fegen", sourceID: sourceID))
            try straggler.save()
        })

        try env.expectEmptyStores()
        #expect(env.stateStore.load() == .idle)
        #expect(env.quiesce.mayStart())
    }

    /// Gegenprobe zum vorigen Test: Ohne den Nachfege-Schritt wäre die Zeile noch da. Das
    /// belegt, dass der Test oben wirklich am Nachfegen hängt und nicht zufällig grün ist.
    @Test func withoutTheSweepTheStragglerWouldSurvive() async throws {
        let env = try ResetTestEnvironment()
        try env.seed()

        do {
            try await env.runReset(afterStep: { [container = env.container, sourceID = env.sourceID] step in
                guard step == .deleteUserDefaults else { return }
                let straggler = ModelContext(container)
                straggler.insert(WatchProgress(streamID: "nachzuegler", sourceID: sourceID))
                try straggler.save()
                throw TestInterrupt.after(step)
            })
        } catch {}

        let context = ModelContext(env.container)
        #expect(try context.fetchCount(FetchDescriptor<WatchProgress>()) == 1)

        try await env.runReset()
        #expect(try ModelContext(env.container).fetchCount(FetchDescriptor<WatchProgress>()) == 0)
    }

    @Test func resumeIfNeededIsANoOpWithoutAMarker() async throws {
        let env = try ResetTestEnvironment()
        try env.seed()
        let didRun = try await env.makeEngine().resumeIfNeeded()
        #expect(!didRun)
        #expect(try env.syncedCount() > 0)
    }

    /// Scheitert schon das allererste Anlegen des laufenden Markers, ist noch KEIN Löschschritt
    /// gelaufen — der Fehler darf nicht als „deleteSynced fehlgeschlagen" erscheinen (B-738).
    @Test func theFirstMarkerWriteFailingThrowsMarkerWriteFailedNotAStepFailure() async throws {
        let env = try ResetTestEnvironment()
        try env.seed()
        let underlying = NSError(domain: NSCocoaErrorDomain, code: 4, userInfo: nil)
        let store = MarkerWriteFailingStore(error: underlying)
        let engine = AppResetEngine(
            stateStore: store,
            container: env.container,
            files: env.fileCleaner,
            keychain: env.keychain,
            userDefaults: PersistentDomainReset(defaults: env.defaults, domainName: env.domainName),
            runLock: env.runLock
        )

        await ActivityQuiesce.$current.withValue(env.quiesce) {
            await #expect(throws: AppResetError.markerWriteFailed(domain: NSCocoaErrorDomain, code: 4)) {
                try await engine.run()
            }
        }
        #expect(!env.quiesce.mayStart())
        #expect(env.quiesce.blockReason == .resetIncomplete)
    }

    /// **Der Nutzerweg am Stück**: Wurf und Aufgeben sind einzeln
    /// belegt, aber genau ihre Reihenfolge ist der Fall, in dem das Gerät festsaß — ein Lauf,
    /// der beim ersten Marker-Schreiben scheitert, lässt die Sperre zu, und erst das Aufgeben
    /// muss sie öffnen. Getrennte Tests hätten das Zusammenspiel nicht bewiesen.
    @Test func abandonFreesTheGateAfterAFailedFirstMarkerWrite() async throws {
        let env = try ResetTestEnvironment()
        try env.seed()
        let store = MarkerWriteFailingStore(error: NSError(domain: NSCocoaErrorDomain, code: 4, userInfo: nil))
        let engine = AppResetEngine(
            stateStore: store,
            container: env.container,
            files: env.fileCleaner,
            keychain: env.keychain,
            userDefaults: PersistentDomainReset(defaults: env.defaults, domainName: env.domainName),
            runLock: env.runLock
        )

        try await ActivityQuiesce.$current.withValue(env.quiesce) {
            await #expect(throws: AppResetError.self) { try await engine.run() }
            #expect(!env.quiesce.mayStart(), "Nach dem Fehlschlag muss die Sperre zu sein.")

            _ = try await engine.abandon()
            #expect(env.quiesce.mayStart(), "Aufgeben hat die Sperre nicht geöffnet — das Gerät bliebe gesperrt.")
        }
    }

    /// Eine nicht gelistete Domain darf nicht in den persistierten Marker durchsickern (ADR 0002)
    /// — sie kann eine Adresse tragen. Nur der Code bleibt.
    @Test func theFirstMarkerWriteFailingSanitizesAnUnlistedDomainAway() async throws {
        let env = try ResetTestEnvironment()
        try env.seed()
        let underlying = NSError(domain: "irgendein.fremdes.Backend", code: 99, userInfo: nil)
        let store = MarkerWriteFailingStore(error: underlying)
        let engine = AppResetEngine(
            stateStore: store,
            container: env.container,
            files: env.fileCleaner,
            keychain: env.keychain,
            userDefaults: PersistentDomainReset(defaults: env.defaults, domainName: env.domainName),
            runLock: env.runLock
        )

        await ActivityQuiesce.$current.withValue(env.quiesce) {
            await #expect(throws: AppResetError.markerWriteFailed(domain: nil, code: 99)) {
                try await engine.run()
            }
        }
    }
}
