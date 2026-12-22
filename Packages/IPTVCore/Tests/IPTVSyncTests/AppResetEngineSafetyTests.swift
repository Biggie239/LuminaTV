import Foundation
import SwiftData
import Testing
import IPTVModels
@testable import IPTVSync

@Suite struct AppResetEngineSafetyTests {
    @Test func markerSurvivesTheUserDefaultsDomainWipe() throws {
        let directory = FileManager.default.temporaryDirectory
            .appending(path: "reset-marker-\(UUID().uuidString)", directoryHint: .isDirectory)
        let store = FileAppResetStateStore(
            fileURL: directory.appending(path: "state.json"),
            installID: "test-install"
        )
        try store.save(AppResetPersistedState(isRunning: true, lastCompletedStep: .deleteKeychain))

        let domain = "de.lokalwerk.iptv.reset-marker-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: domain))
        defaults.set(true, forKey: "hasCompletedOnboarding")
        PersistentDomainReset(defaults: defaults, domainName: domain).removePersistentDomain()

        let reloaded = try store.load()
        #expect(reloaded.isRunning)
        #expect(reloaded.lastCompletedStep == .deleteKeychain)
        #expect(reloaded.installID == "test-install")
        #expect(defaults.object(forKey: "hasCompletedOnboarding") == nil)
        let excluded = try directory.resourceValues(forKeys: [.isExcludedFromBackupKey])
        #expect(excluded.isExcludedFromBackup == true)

        try store.clear()
        try? FileManager.default.removeItem(at: directory)
    }

    @Test func aCorruptMarkerThrowsInsteadOfLookingIdle() throws {
        let directory = FileManager.default.temporaryDirectory
            .appending(path: "reset-corrupt-\(UUID().uuidString)", directoryHint: .isDirectory)
        let fileURL = directory.appending(path: "state.json")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data("{".utf8).write(to: fileURL)
        let store = FileAppResetStateStore(fileURL: fileURL, installID: "test-install")
        #expect(throws: (any Error).self) { try store.load() }
        try? FileManager.default.removeItem(at: directory)
    }

    @Test func clearFailureKeepsTheGateClosed() async throws {
        let env = try ResetTestEnvironment()
        try env.seed()
        let store = FailingClearStore()
        let engine = AppResetEngine(
            stateStore: store,
            container: env.container,
            files: env.fileCleaner,
            keychain: env.keychain,
            userDefaults: PersistentDomainReset(defaults: env.defaults, domainName: env.domainName),
            participants: [env.participant],
            pageSize: 2,
            runLock: env.runLock
        )
        await ActivityQuiesce.$current.withValue(env.quiesce) {
            await #expect(throws: AppResetError.self) {
                try await engine.run()
            }
        }
        #expect(!env.quiesce.mayStart())
        #expect(store.load().isRunning)
        #expect(store.load().lastCompletedStep == .sweep)
        #expect(store.load().lastFailure == .markerClearFailed)
        #expect(store.load().failedStep == nil)
    }

    /// Ein zweites `run()` darf über den hängengebliebenen Marker nicht als leerer Erfolg
    /// gehen. Solange `clear()` scheitert, bleibt der Aufruf ein Fehler. Die Nachzügler-Zeile
    /// räumt das erneute Nachfegen trotzdem — Erfolg sagt erst der Anlauf, dessen `clear()` hält.
    @Test func aSecondRunDoesNotSucceedWhileTheMarkerCannotBeCleared() async throws {
        let env = try ResetTestEnvironment()
        try env.seed()
        let store = FailingClearStore()
        let engine = AppResetEngine(
            stateStore: store,
            container: env.container,
            files: env.fileCleaner,
            keychain: env.keychain,
            userDefaults: PersistentDomainReset(defaults: env.defaults, domainName: env.domainName),
            runLock: env.runLock
        )
        try await ActivityQuiesce.$current.withValue(env.quiesce) {
            await #expect(throws: AppResetError.self) {
                try await engine.run()
            }
            let straggler = ModelContext(env.container)
            straggler.insert(WatchProgress(streamID: "nach-dem-reset", sourceID: env.sourceID))
            try straggler.save()
            await #expect(throws: AppResetError.self) {
                try await engine.run()
            }
        }
        #expect(try ModelContext(env.container).fetchCount(FetchDescriptor<WatchProgress>()) == 0)
        #expect(store.load().isRunning)
        #expect(store.load().lastFailure == .markerClearFailed)
        #expect(store.load().failedStep == nil)
        #expect(store.load().failureCount == 2)
        #expect(!env.quiesce.mayStart())
    }

    @Test func resumeAfterDeleteSyncedCancelsParticipantsAgain() async throws {
        let env = try ResetTestEnvironment()
        try env.seed()
        do {
            try await env.runReset(interruptAfter: .deleteSynced)
        } catch {}
        #expect(env.participant.count == 1)
        try await env.runReset()
        #expect(env.participant.count == 2)
    }

    @Test func foreignInstallIdentityDoesNotResume() async throws {
        let env = try ResetTestEnvironment()
        try env.seed()
        let directory = FileManager.default.temporaryDirectory
            .appending(path: "reset-foreign-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let fileURL = directory.appending(path: "state.json")
        var foreign = AppResetPersistedState(isRunning: true, lastCompletedStep: nil)
        foreign.installID = "other-device"
        try JSONEncoder().encode(foreign).write(to: fileURL)

        let store = FileAppResetStateStore(fileURL: fileURL, installID: "this-device")
        let engine = AppResetEngine(
            stateStore: store,
            container: env.container,
            files: env.fileCleaner,
            keychain: env.keychain,
            userDefaults: PersistentDomainReset(defaults: env.defaults, domainName: env.domainName),
            runLock: env.runLock
        )
        let didRun = try await engine.resumeIfNeeded()
        #expect(!didRun)
        #expect(try env.syncedCount() > 0)
        try? FileManager.default.removeItem(at: directory)
    }

    /// Ein Marker aus der Zeit **vor** den Aufgeben-Feldern muss weiter lesbar sein. Ohne das
    /// läse `load()` einen laufenden Reset als beschädigt und damit als `.idle` — der Fortschritt
    /// eines Nutzers, der genau während des Updates mittendrin steckt, wäre still verloren.
    @Test func aMarkerWrittenBeforeTheAbandonFieldsStillDecodes() throws {
        let directory = FileManager.default.temporaryDirectory
            .appending(path: "reset-alt-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let fileURL = directory.appending(path: "state.json")
        let alt = """
        {"isRunning":true,"lastCompletedStep":"deleteLocal","installID":"this-device"}
        """
        try Data(alt.utf8).write(to: fileURL)

        let loaded = try FileAppResetStateStore(fileURL: fileURL, installID: "this-device").load()

        #expect(loaded.isRunning)
        #expect(loaded.lastCompletedStep == .deleteLocal)
        #expect(!loaded.abandoned)
        #expect(loaded.failureCount == 0)
        #expect(loaded.failedStep == nil)
        try? FileManager.default.removeItem(at: directory)
    }

    /// **Ein Lesefehler ist keine Antwort.** Früher wurde er zu `.idle` — die App liefe dann
    /// normal weiter auf einem halb gelöschten Bestand, während der Marker unangetastet
    /// daliegt. Nachgestellt über ein Verzeichnis an der Stelle der Datei.
    @Test func anUnreadableMarkerThrowsInsteadOfLookingIdle() throws {
        let directory = FileManager.default.temporaryDirectory
            .appending(path: "reset-unlesbar-\(UUID().uuidString)", directoryHint: .isDirectory)
        let markerPath = directory.appending(path: "state.json", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: markerPath, withIntermediateDirectories: true)

        let store = FileAppResetStateStore(fileURL: markerPath, installID: "this-device")
        #expect(throws: (any Error).self) { try store.load() }
        try? FileManager.default.removeItem(at: directory)
    }

    /// Der Marker-Schutz muss auch greifen, wenn Wurzel und Marker über verschiedene
    /// Schreibweisen desselben Pfades hereinkommen — auf iOS zeigen `/tmp` und `/var` als
    /// Symlinks nach `/private/...`.
    @Test func directoryResetSeesThroughASymlinkedRoot() throws {
        let base = FileManager.default.temporaryDirectory
            .appending(path: "reset-symlink-\(UUID().uuidString)", directoryHint: .isDirectory)
        let real = base.appending(path: "echt", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: real, withIntermediateDirectories: true)
        let ueberSymlink = base.appending(path: "verweis", directoryHint: .isDirectory)
        try FileManager.default.createSymbolicLink(at: ueberSymlink, withDestinationURL: real)
        let marker = real.appending(path: "de.lokalwerk.iptv.reset").appending(path: "state.json")

        // Dieselbe Wurzel, andere Schreibweise: ohne Symlink-Auflösung sähe der Vergleich
        // zwei fremde Pfade und ließe den Reset seinen eigenen Fortschritt löschen.
        #expect(throws: DirectoryTreeResetError.rootContainsResetMarker) {
            try DirectoryTreeReset(roots: [ueberSymlink], protectedURL: marker)
        }
        try? FileManager.default.removeItem(at: base)
    }

    @Test func anUnreadableMarkerKeepsTheGateClosedOnResume() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appending(path: "reset-resume-unlesbar-\(UUID().uuidString)", directoryHint: .isDirectory)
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
        await ActivityQuiesce.$current.withValue(env.quiesce) {
            await #expect(throws: AppResetError.unreadableMarker) {
                try await engine.resumeIfNeeded()
            }
            await #expect(throws: AppResetError.unreadableMarker) {
                try await engine.run()
            }
            await #expect(throws: AppResetError.unreadableMarker) {
                _ = try await engine.status()
            }
        }
        #expect(!env.quiesce.mayStart())
        try? FileManager.default.removeItem(at: directory)
    }

    @Test func aRetryAfterFailedClearSweepsRowsBeforeSucceeding() async throws {
        let env = try ResetTestEnvironment()
        try env.seed()
        let store = OnceFailingClearStore()
        let engine = AppResetEngine(
            stateStore: store,
            container: env.container,
            files: env.fileCleaner,
            keychain: env.keychain,
            userDefaults: PersistentDomainReset(defaults: env.defaults, domainName: env.domainName),
            pageSize: 2,
            runLock: env.runLock
        )
        await ActivityQuiesce.$current.withValue(env.quiesce) {
            await #expect(throws: AppResetError.self) {
                try await engine.run()
            }
        }
        let straggler = ModelContext(env.container)
        straggler.insert(WatchProgress(streamID: "nach-dem-clear", sourceID: env.sourceID))
        try straggler.save()
        #expect(try ModelContext(env.container).fetchCount(FetchDescriptor<WatchProgress>()) == 1)

        try await ActivityQuiesce.$current.withValue(env.quiesce) {
            try await engine.run()
        }
        #expect(try ModelContext(env.container).fetchCount(FetchDescriptor<WatchProgress>()) == 0)
        #expect(store.load() == .idle)
        #expect(env.quiesce.mayStart())
    }

    @Test func productionMarkerURLLivesInApplicationSupportNotTemporary() throws {
        let url = try FileAppResetStateStore.productionFileURL()
        let path = url.path(percentEncoded: false)
        #expect(!path.contains("/tmp/"))
        #expect(!path.contains("/var/folders/"))
        #expect(path.contains("Application Support"))
    }

    @Test func directoryResetRejectsARootThatContainsTheMarker() {
        let root = FileManager.default.temporaryDirectory
            .appending(path: "reset-protect-\(UUID().uuidString)", directoryHint: .isDirectory)
        let marker = root.appending(path: "de.lokalwerk.iptv.reset").appending(path: "state.json")
        #expect(throws: DirectoryTreeResetError.rootContainsResetMarker) {
            try DirectoryTreeReset(roots: [root], protectedURL: marker)
        }
    }

}

@Suite struct AppResetMarkerPeekTests {
    @Test func distinguishesMissingRunningAbandonedAndUnreadable() throws {
        let directory = FileManager.default.temporaryDirectory
            .appending(path: "reset-peek-\(UUID().uuidString)", directoryHint: .isDirectory)
        let fileURL = directory.appending(path: FileAppResetStateStore.fileName)
        defer { try? FileManager.default.removeItem(at: directory) }

        #expect(FileAppResetStateStore.peekFile(at: fileURL) == .missing)

        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data("kein-json".utf8).write(to: fileURL)
        #expect(FileAppResetStateStore.peekFile(at: fileURL) == .unreadable)

        let running = AppResetPersistedState(
            isRunning: true, lastCompletedStep: .deleteLocal, installID: "peek"
        )
        try JSONEncoder().encode(running).write(to: fileURL)
        #expect(FileAppResetStateStore.peekFile(at: fileURL) == .running)

        let abandoned = AppResetPersistedState(
            isRunning: false, lastCompletedStep: .deleteLocal, installID: "peek", abandoned: true
        )
        try JSONEncoder().encode(abandoned).write(to: fileURL)
        #expect(FileAppResetStateStore.peekFile(at: fileURL) == .notRunning)
    }
}
