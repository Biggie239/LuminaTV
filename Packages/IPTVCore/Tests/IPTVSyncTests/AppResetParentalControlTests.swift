import Foundation
import Synchronization
import SwiftData
import Testing
import IPTVModels
@testable import IPTVSync

/// Was der Port-Spy beim Aufruf von den übrigen Löschschritten schon sieht.
private struct PortSnapshot: Equatable, Sendable {
    var localKeychain = 0
    var storeErasures = 0
    var signals = 0
}

/// B-876 PR 2: Der Reset-Schritt `.deleteParentalControl`.
///
/// Geprüft wird die Engine-Seite: Platz in jedem Plan, Reihenfolge gegen die übrigen
/// Löschschritte, No-op ohne Port, Fehlschlag mit Wiederholen. Gegen den echten Schlüsselbund
/// läuft derselbe Vertrag in `ParentalControlKeychainHostedTests`.
@Suite(.serialized) struct AppResetParentalControlTests {
    private final class PortSpy: AppResetParentalControlCleaning, Sendable {
        private let box = Mutex((calls: 0, failuresLeft: 0, snapshots: [PortSnapshot]()))
        private let snapshot: @Sendable () -> PortSnapshot

        init(failures: Int = 0, snapshot: @escaping @Sendable () -> PortSnapshot = { PortSnapshot() }) {
            self.snapshot = snapshot
            box.withLock { $0.failuresLeft = failures }
        }

        var calls: Int { box.withLock { $0.calls } }
        var snapshots: [PortSnapshot] { box.withLock { $0.snapshots } }

        func deleteParentalControl() throws {
            let taken = snapshot()
            let fail = box.withLock { state -> Bool in
                state.calls += 1
                state.snapshots.append(taken)
                if state.failuresLeft > 0 {
                    state.failuresLeft -= 1
                    return true
                }
                return false
            }
            if fail { throw PortFailure.keychainBusy }
        }
    }

    private enum PortFailure: Error { case keychainBusy }

    // MARK: - Plan

    @Test func theStepIsTheLastOfTheOwnLocalPlan() {
        let folge = AppResetPlan.steps(for: .ownLocal)
        #expect(folge.last == .deleteParentalControl)
        #expect(folge.filter { $0 == .deleteParentalControl }.count == 1)
    }

    @Test func theStepFollowsEveryDeletionStepOfTheOwnCloudRunAndPrecedesTheBroadcast() throws {
        let folge = AppResetPlan.steps(for: .own(broadcastWipesDeviceState: false))
        let pin = try #require(folge.firstIndex(of: .deleteParentalControl))
        for step in AppResetPlan.legacySteps + [.deletePresenceZone] {
            #expect(try #require(folge.firstIndex(of: step)) < pin)
        }
        #expect(folge.last == .broadcast)
        #expect(folge.index(after: pin) == folge.firstIndex(of: .broadcast))
    }

    @Test func remoteAndLegacyPlansNeverContainTheStep() {
        #expect(!AppResetPlan.steps(for: .remoteFull(number: 1)).contains(.deleteParentalControl))
        #expect(!AppResetPlan.steps(for: .remoteCleanup(number: 1)).contains(.deleteParentalControl))
        #expect(!AppResetPlan.steps(for: nil).contains(.deleteParentalControl))
    }

    // MARK: - Engine

    private func run(
        _ environment: ResetTestEnvironment, port: (any AppResetParentalControlCleaning)?, scope: AppResetScope
    ) async throws {
        let engine = environment.makeEngine(
            cursorStore: MemoryResetSignalCursorStore(initial: nil), parentalControl: port
        )
        try await ActivityQuiesce.$current.withValue(environment.quiesce) {
            try await engine.run(scope: scope)
        }
    }

    @Test func theOwnLocalRunDeletesLastAfterCredentialsAndStores() async throws {
        let environment = try ResetTestEnvironment()
        let keychain = environment.keychain
        let eraser = RecordingStoreEraser()
        let spy = PortSpy(snapshot: {
            PortSnapshot(localKeychain: keychain.localCount, storeErasures: eraser.count)
        })
        let engine = environment.makeEngine(storeEraser: eraser, parentalControl: spy)

        try await ActivityQuiesce.$current.withValue(environment.quiesce) {
            try await engine.run(scope: .ownLocal)
        }

        #expect(spy.calls == 1)
        #expect(spy.snapshots == [PortSnapshot(localKeychain: 1, storeErasures: 1)])
        #expect(environment.stateStore.load().isRunning == false)
    }

    @Test func theOwnCloudRunDeletesBeforeTheBroadcast() async throws {
        let environment = try ResetTestEnvironment()
        let container = environment.container
        let keychain = environment.keychain
        let spy = PortSpy(snapshot: {
            PortSnapshot(
                // Die Vollwischung läuft zweimal (Schritt und Nachfegen); es zählt „schon gelöscht“.
                localKeychain: min(keychain.count, 1),
                signals: (try? ModelContext(container).fetchCount(FetchDescriptor<ResetSignal>())) ?? -1
            )
        })

        try await run(environment, port: spy, scope: .own(broadcastWipesDeviceState: false))

        #expect(spy.calls == 1)
        // Beim Aufruf: Zugänge schon gelöscht (voller Lauf), noch kein Signal.
        #expect(spy.snapshots == [PortSnapshot(localKeychain: 1, storeErasures: 0, signals: 0)])
    }

    @Test func remoteRunsLeavePINAndListAlone() async throws {
        for scope in [AppResetScope.remoteFull(number: 1), .remoteCleanup(number: 1)] {
            let environment = try ResetTestEnvironment()
            let spy = PortSpy()
            try await run(environment, port: spy, scope: scope)
            #expect(spy.calls == 0)
        }
    }

    @Test func aMissingPortMakesTheStepANoOp() async throws {
        let environment = try ResetTestEnvironment()
        try await run(environment, port: nil, scope: .ownLocal)
        #expect(environment.stateStore.load().isRunning == false)
    }

    @Test func aFailingDeletionFailsTheStepAndRetryRepeatsOnlyThatStep() async throws {
        let environment = try ResetTestEnvironment()
        let eraser = RecordingStoreEraser()
        let spy = PortSpy(failures: 1)
        let engine = environment.makeEngine(storeEraser: eraser, parentalControl: spy)

        await #expect(throws: AppResetError.self) {
            try await ActivityQuiesce.$current.withValue(environment.quiesce) {
                try await engine.run(scope: .ownLocal)
            }
        }
        let afterFailure = environment.stateStore.load()
        #expect(afterFailure.isRunning)
        #expect(afterFailure.failedStep == .deleteParentalControl)
        #expect(afterFailure.lastCompletedStep == .eraseLocalStores)

        try await ActivityQuiesce.$current.withValue(environment.quiesce) {
            try await engine.run()
        }
        #expect(spy.calls == 2)
        #expect(eraser.count >= 1)
        #expect(environment.stateStore.load().isRunning == false)
    }
}
