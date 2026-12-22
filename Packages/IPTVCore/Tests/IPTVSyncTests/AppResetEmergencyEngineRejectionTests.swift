import Foundation
import Testing
import IPTVModels
@testable import IPTVSync

/// B-886: Die Engine weist einen markierten Zettel ab, bevor ein Schritt läuft.
struct AppResetEmergencyEngineRejectionTests {

    private func markedEnvironment(
        scope: AppResetScope? = .own(broadcastWipesDeviceState: false)
    ) throws -> ResetTestEnvironment {
        let env = try ResetTestEnvironment()
        try env.seed()
        env.stateStore.save(AppResetPersistedState(
            isRunning: true, lastCompletedStep: nil, scope: scope,
            emergencyWipe: .forInterruptedRun(scope: scope)
        ))
        return env
    }

    private func expectUntouched(_ env: ResetTestEnvironment, marker: AppResetPersistedState) throws {
        #expect(env.stateStore.load() == marker)
        #expect(env.keychain.count == 0)
        #expect(env.keychain.localCount == 0)
        #expect(env.participant.count == 0)
        #expect(env.fileExists)
        #expect(try env.syncedCount() > 0)
        #expect(try env.resetSignalCount() == 0)
        #expect(env.quiesce.blockReason == .resetIncomplete)
    }

    @Test(arguments: [
        AppResetScope?.some(.own(broadcastWipesDeviceState: true)), .some(.ownLocal),
        .some(.remoteFull(number: 5)), .none
    ])
    func runRefusesAMarkedMarker(scope: AppResetScope?) async throws {
        let env = try markedEnvironment(scope: scope)
        let marker = env.stateStore.load()
        let cursor = JournalCursorStore(journal: EmergencyJournal())
        await ActivityQuiesce.$current.withValue(env.quiesce) {
            let engine = env.makeEngine(cursorStore: cursor)
            await #expect(throws: AppResetError.unreadableMarker) { try await engine.run() }
        }
        try expectUntouched(env, marker: marker)
        #expect(cursor.saveCount == 0)
        #expect(!env.runLock.testOccupied)
    }

    @Test func resumeIfNeededRefusesAMarkedMarker() async throws {
        let env = try markedEnvironment()
        let marker = env.stateStore.load()
        await ActivityQuiesce.$current.withValue(env.quiesce) {
            let engine = env.makeEngine()
            await #expect(throws: AppResetError.unreadableMarker) { try await engine.resumeIfNeeded() }
        }
        try expectUntouched(env, marker: marker)
    }

    @Test func abandonRefusesAMarkedMarkerAndKeepsTheExit() async throws {
        let env = try markedEnvironment()
        let marker = env.stateStore.load()
        await ActivityQuiesce.$current.withValue(env.quiesce) {
            let engine = env.makeEngine()
            await #expect(throws: AppResetError.unreadableMarker) { try await engine.abandon() }
        }
        try expectUntouched(env, marker: marker)
        #expect(env.stateStore.load().isRunning)
        #expect(!env.stateStore.load().abandoned)
    }

    @Test func unmarkedMarkerStillRunsNormally() async throws {
        let env = try ResetTestEnvironment()
        try env.seed()
        env.stateStore.save(AppResetPersistedState(isRunning: true, lastCompletedStep: nil))
        try await env.runReset()
        #expect(!env.stateStore.load().isRunning)
        try env.expectEmptyStores()
    }
}
