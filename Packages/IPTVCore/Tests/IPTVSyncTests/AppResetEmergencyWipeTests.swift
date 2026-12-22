import Foundation
import Testing
import IPTVModels
@testable import IPTVSync

/// B-886: Das Notlöschen ohne Container — Reihenfolge, Policy, Fehlerpfade, Fortsetzung.
struct AppResetEmergencyWipeTests {

    private let keepsWithPIN = EmergencyHarness.keepsWithPIN
    private let keepsWithoutPIN = EmergencyHarness.keepsWithoutPIN

    private func runningMarker(
        scope: AppResetScope? = .ownLocal, completed: AppResetStep? = .deleteFiles
    ) -> AppResetPersistedState {
        EmergencyHarness.runningMarker(scope: scope, completed: completed)
    }

    // MARK: Reihenfolge

    @Test func stepOrderMatchesThePlan() async throws {
        let env = try EmergencyHarness(marker: runningMarker())
        try await env.run(keepsWithPIN)
        #expect(env.journal.entries == [
            "marker", "cancel", "disableCloudSync", "files", "keychain", "defaultsKeeping",
            "storeFiles", "pin", "markerClear"
        ])
        #expect(env.quiesce.mayStart())
        #expect(env.stateStore.current == .idle)
    }

    @Test func markerKeepsScopeAndLastCompletedStepAndCarriesThePolicy() async throws {
        let marker = runningMarker(scope: .own(broadcastWipesDeviceState: true), completed: .sweep)
        let env = try EmergencyHarness(marker: marker)
        try await env.run(keepsWithPIN)
        let first = try #require(env.stateStore.savedStates.first)
        #expect(first.isRunning)
        #expect(first.scope == marker.scope)
        #expect(first.lastCompletedStep == .sweep)
        #expect(first.emergencyWipe == keepsWithPIN)
    }

    @Test func factoryPolicyEmptiesTheWholeDomainAndSkipsTheSyncSwitch() async throws {
        let env = try EmergencyHarness(marker: runningMarker())
        try await env.run(.unreadableMarker)
        #expect(!env.journal.entries.contains("disableCloudSync"))
        #expect(env.journal.entries.contains("defaultsFull"))
        #expect(env.domain.remainingCount() == 0)
        #expect(env.userDefaults.object(forKey: CloudKitSyncPreference.syncDisabledKey) == nil)
        #expect(env.journal.count("pin") == 1)
    }

    @Test func keptSwitchSurvivesTheDomainWipe() async throws {
        let env = try EmergencyHarness(marker: runningMarker())
        try await env.run(keepsWithoutPIN)
        #expect(env.userDefaults.object(forKey: "appearanceMode") == nil)
        #expect(env.userDefaults.bool(forKey: CloudKitSyncPreference.syncDisabledKey))
    }

    @Test func pinFallsOnlyByPolicyAndLast() async throws {
        let without = try EmergencyHarness(marker: runningMarker())
        try await without.run(keepsWithoutPIN)
        #expect(without.journal.count("pin") == 0)

        let with = try EmergencyHarness(marker: runningMarker())
        try await with.run(keepsWithPIN)
        let entries = with.journal.entries
        #expect(entries.firstIndex(of: "pin") == entries.firstIndex(of: "markerClear").map { $0 - 1 })
        #expect(try #require(entries.firstIndex(of: "pin")) > #require(entries.firstIndex(of: "storeFiles")))
    }

    // MARK: Komposition

    @Test func policyWithPINButNoPortThrowsBeforeAnyDeletionAndLeavesTheMarker() async throws {
        let marker = runningMarker()
        let env = try EmergencyHarness(marker: marker)
        let wipe = env.makeWipe(withParental: false)
        await #expect(throws: AppResetError.stepFailed(step: .deleteParentalControl)) {
            try await env.run(keepsWithPIN, wipe: wipe)
        }
        #expect(env.journal.entries.isEmpty)
        #expect(env.stateStore.current == marker)
        // Zettel läuft: Die Sperre bleibt zu.
        #expect(env.quiesce.blockReason == .resetIncomplete)
    }

    @Test func missingPortWithoutAnyMarkerDoesNotLockTheApp() async throws {
        let env = try EmergencyHarness()
        let wipe = env.makeWipe(withParental: false)
        await #expect(throws: AppResetError.stepFailed(step: .deleteParentalControl)) {
            try await env.run(.unreadableMarker, wipe: wipe)
        }
        #expect(env.journal.entries.isEmpty)
        #expect(env.quiesce.mayStart())
    }

    @Test func storedPolicyWinsOverTheArgument() async throws {
        var marker = runningMarker()
        marker.emergencyWipe = keepsWithoutPIN
        let env = try EmergencyHarness(marker: marker)
        // Ein Aufrufer mit anderer Policy darf den Auftrag nicht umschreiben.
        try await env.run(.unreadableMarker)
        #expect(env.journal.entries.contains("disableCloudSync"))
        #expect(env.journal.count("pin") == 0)
        #expect(env.userDefaults.bool(forKey: CloudKitSyncPreference.syncDisabledKey))
    }

    // MARK: Datei-Wurzeln

    @Test func aFailingFirstRootDoesNotSkipTheOthers() throws {
        let root = FileManager.default.temporaryDirectory
            .appending(path: "b886-roots-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: root.path)
            try? FileManager.default.removeItem(at: root)
        }
        let first = root.appending(path: "a/stuck", directoryHint: .isDirectory)
        let second = root.appending(path: "b", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: first, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: second, withIntermediateDirectories: true)
        try Data("x".utf8).write(to: second.appending(path: "datei"))
        let cleaner = DirectoryTreeReset.withoutProtectedFileMarker(roots: [first, second])
        // Der Elternordner von `first` ist nicht beschreibbar: `first` lässt sich nicht entfernen.
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o500], ofItemAtPath: root.appending(path: "a").path
        )
        defer {
            try? FileManager.default.setAttributes(
                [.posixPermissions: 0o755], ofItemAtPath: root.appending(path: "a").path
            )
        }

        #expect(cleaner.removeResetFilesBestEffort() == 1)
        #expect(!FileManager.default.fileExists(atPath: second.path))
        #expect(FileManager.default.fileExists(atPath: first.path))
        // Die strikte Variante bleibt beim Abbruch am ersten Fehler.
        #expect(throws: (any Error).self) { try cleaner.removeResetFiles() }
    }

    @Test func leftoverRootsAreNotFatal() async throws {
        var env = try EmergencyHarness(marker: runningMarker())
        env.filesLeftover = 2
        try await env.run(keepsWithPIN)
        #expect(env.journal.entries.last == "markerClear")
        #expect(env.journal.count("pin") == 1)
    }
}
