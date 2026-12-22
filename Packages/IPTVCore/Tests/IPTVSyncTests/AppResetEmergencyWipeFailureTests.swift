import Foundation
import Testing
import IPTVModels
@testable import IPTVSync

/// B-886: Fehlerpfade, Fortsetzung, Cursor und Sperre des Notlöschens.
struct AppResetEmergencyWipeFailureTests {

    private let keepsWithPIN = EmergencyHarness.keepsWithPIN

    private func runningMarker(
        scope: AppResetScope? = .ownLocal, completed: AppResetStep? = .deleteFiles
    ) -> AppResetPersistedState {
        EmergencyHarness.runningMarker(scope: scope, completed: completed)
    }

    private static let allSteps: [AppResetStep] = [
        .disableCloudSync, .deleteFiles, .deleteLocalKeychain,
        .deleteUserDefaultsKeepingSyncDisabled, .eraseLocalStores, .sweep, .deleteParentalControl
    ]

    // MARK: Fehler

    @Test func fatalStoreFailureLeavesThePINAndTheMarkerAndCountsRepeats() async throws {
        let env = try EmergencyHarness(marker: runningMarker())
        env.storeFiles.failNext(2)
        for expectedCount in 1...2 {
            await #expect(throws: AppResetError.self) { try await env.run(keepsWithPIN) }
            let marker = env.stateStore.current
            #expect(marker.isRunning)
            #expect(marker.emergencyWipe == keepsWithPIN)
            #expect(marker.failedStep == .eraseLocalStores)
            #expect(marker.failureCount == expectedCount)
            #expect(env.journal.count("pin") == 0)
            #expect(env.quiesce.blockReason == .resetIncomplete)
        }
        // Dritter Lauf: Der Fehler ist weg, alles läuft idempotent von vorn durch.
        try await env.run(keepsWithPIN)
        #expect(env.journal.count("pin") == 1)
        #expect(env.stateStore.current == .idle)
        #expect(env.quiesce.mayStart())
    }

    @Test func aDifferentFailingStepRestartsTheCounter() async throws {
        let env = try EmergencyHarness(marker: runningMarker())
        env.storeFiles.failNext(1)
        await #expect(throws: AppResetError.self) { try await env.run(keepsWithPIN) }
        #expect(env.stateStore.current.failureCount == 1)
        env.keychain.failNext(1)
        await #expect(throws: AppResetError.keychainFailed(-1)) { try await env.run(keepsWithPIN) }
        let marker = env.stateStore.current
        #expect(marker.failedStep == .deleteLocalKeychain)
        #expect(marker.failureCount == 1)
        #expect(env.journal.count("pin") == 0)
    }

    @Test func staleResidueFailsThePostconditionBeforeThePIN() async throws {
        let env = try EmergencyHarness(marker: runningMarker(), stickyDefaults: true)
        await #expect(throws: AppResetError.keinFortschritt(verbleibend: 1)) {
            try await env.run(keepsWithPIN)
        }
        #expect(env.stateStore.current.failedStep == .sweep)
        #expect(env.journal.count("pin") == 0)
        #expect(env.stateStore.current.isRunning)
    }

    @Test func failureAfterThePINStepIsResumable() async throws {
        let env = try EmergencyHarness(marker: runningMarker())
        let wipe = env.makeWipe(afterStep: { step in
            if step == .deleteParentalControl { throw TestInterrupt.after(step) }
        })
        await #expect(throws: AppResetError.self) { try await env.run(keepsWithPIN, wipe: wipe) }
        #expect(env.journal.count("pin") == 1)
        let marker = env.stateStore.current
        #expect(marker.isRunning)
        #expect(marker.failedStep == .deleteParentalControl)
        #expect(env.quiesce.blockReason == .resetIncomplete)

        try await env.run(keepsWithPIN)
        #expect(env.journal.count("pin") == 2)
        #expect(env.stateStore.current == .idle)
        #expect(env.quiesce.mayStart())
    }

    @Test(arguments: allSteps)
    func interruptAfterEachStepThenRepeat(step: AppResetStep) async throws {
        let env = try EmergencyHarness(marker: runningMarker())
        let wipe = env.makeWipe(afterStep: { reached in
            if reached == step { throw TestInterrupt.after(step) }
        })
        await #expect(throws: AppResetError.self) { try await env.run(keepsWithPIN, wipe: wipe) }
        #expect(env.stateStore.current.isRunning)
        #expect(env.stateStore.current.emergencyWipe == keepsWithPIN)
        #expect(!env.quiesce.mayStart())

        let before = env.journal.entries.count
        try await env.run(keepsWithPIN)
        let repeated = Array(env.journal.entries.dropFirst(before))
        // Jeder Lauf beginnt vorn: die ganze Folge, wieder bis zum Zettel-Löschen.
        #expect(repeated == [
            "marker", "cancel", "disableCloudSync", "files", "keychain", "defaultsKeeping",
            "storeFiles", "pin", "markerClear"
        ])
        #expect(env.stateStore.current == .idle)
        #expect(env.quiesce.mayStart())
    }

    @Test func markerWriteFailureDeletesNothing() async throws {
        let env = try EmergencyHarness()
        let wipe = AppResetEmergencyWipe(
            stateStore: MarkerWriteFailingStore(error: CocoaError(.fileWriteNoPermission)),
            files: JournalFiles(journal: env.journal), keychain: env.keychain,
            userDefaults: env.defaults, storeFiles: env.storeFiles, parentalControl: env.parental,
            participants: [env.participant], runLock: env.runLock
        )
        await #expect(throws: AppResetError.self) {
            try await env.run(keepsWithPIN, wipe: wipe)
        }
        #expect(env.journal.entries.isEmpty)
        #expect(env.quiesce.blockReason == .resetIncomplete)
    }

    @Test func markerClearFailureKeepsTheLockClosed() async throws {
        let env = try EmergencyHarness(marker: runningMarker(), clearFails: true)
        await #expect(throws: AppResetError.markerClearFailed) { try await env.run(keepsWithPIN) }
        #expect(env.journal.count("pin") == 1)
        let marker = env.stateStore.current
        #expect(marker.lastFailure == .markerClearFailed)
        #expect(marker.failedStep == nil)
        #expect(marker.emergencyWipe == keepsWithPIN)
        #expect(env.quiesce.blockReason == .resetIncomplete)
    }

    @Test func unreadableMarkerIsOverwritten() async throws {
        let env = try EmergencyHarness(unreadableMarker: true)
        try await env.run(.unreadableMarker)
        let written = try #require(env.stateStore.savedStates.first)
        #expect(written.isRunning)
        #expect(written.scope == nil)
        #expect(written.emergencyWipe == .unreadableMarker)
        #expect(env.journal.entries.first == "marker")
        #expect(env.journal.entries.last == "markerClear")
        #expect(env.journal.count("pin") == 1)
        #expect(env.quiesce.mayStart())
    }

    // MARK: Cursor

    @Test(arguments: [(7, 9, 9), (12, 9, 12)])
    func remoteScopeCommitsTheCursorBeforeTheMarkerFalls(number: Int, existing: Int, expected: Int) async throws {
        let baseline = Date(timeIntervalSince1970: 1_000)
        let env = try EmergencyHarness(
            marker: runningMarker(scope: .remoteFull(number: number)),
            cursorInitial: ResetSignalCursor(executedNumber: existing, baselineDate: baseline)
        )
        try await env.run(.forInterruptedRun(scope: .remoteFull(number: number)))
        let cursor = try #require(try env.cursor.load())
        #expect(cursor.executedNumber == expected)
        #expect(cursor.baselineDate == baseline)
        let entries = env.journal.entries
        #expect(entries.firstIndex(of: "cursor") == entries.firstIndex(of: "markerClear").map { $0 - 1 })
        #expect(env.journal.count("pin") == 0)
    }

    @Test func remoteScopeWithoutCursorStoreFailsClosed() async throws {
        let env = try EmergencyHarness(marker: runningMarker(scope: .remoteCleanup(number: 3)))
        let wipe = env.makeWipe(withCursor: false)
        await #expect(throws: AppResetError.self) {
            try await env.run(.forInterruptedRun(scope: .remoteCleanup(number: 3)), wipe: wipe)
        }
        let marker = env.stateStore.current
        #expect(marker.isRunning)
        #expect(marker.failedStep == .sweep)
        #expect(env.quiesce.blockReason == .resetIncomplete)
    }

    @Test func ownAndLocalScopesNeverTouchTheCursor() async throws {
        for scope in [AppResetScope?.some(.ownLocal), .some(.own(broadcastWipesDeviceState: true)), nil] {
            let env = try EmergencyHarness(marker: runningMarker(scope: scope))
            try await env.run(.forInterruptedRun(scope: scope))
            #expect(env.cursor.saveCount == 0)
        }
    }

    // MARK: Sperre und Riegel

    @Test func lockIsExclusiveAndAWaitingWipeNeverJoins() async throws {
        let gate = EmergencyGate()
        let started = EmergencyGate()
        let env = try EmergencyHarness(marker: runningMarker(), gate: gate, started: started)
        let first = Task { try await env.run(keepsWithPIN) }
        await started.wait()
        #expect(env.runLock.testOccupied)
        #expect(!env.quiesce.mayStart())

        let second = Task { try await env.run(keepsWithPIN) }
        for _ in 0..<500 where env.runLock.testWaiterCount == 0 {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(env.runLock.testWaiterCount == 1)
        #expect(env.journal.count("storeFiles") == 0)

        await gate.open()
        try await first.value
        try await second.value
        // Das zweite Notlöschen lief wirklich: keine geerbte Antwort.
        #expect(env.journal.count("cancel") == 2)
        #expect(env.journal.count("markerClear") == 2)
        #expect(!env.runLock.testOccupied)
        #expect(env.quiesce.mayStart())
    }

    @Test func lockIsReleasedAfterAFailure() async throws {
        let env = try EmergencyHarness(marker: runningMarker())
        env.storeFiles.failNext(1)
        await #expect(throws: AppResetError.self) { try await env.run(keepsWithPIN) }
        #expect(!env.runLock.testOccupied)
    }
}
