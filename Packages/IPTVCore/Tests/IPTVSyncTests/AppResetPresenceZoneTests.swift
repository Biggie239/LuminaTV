import Foundation
import Synchronization
import SwiftData
import Testing
import IPTVModels
@testable import IPTVSync

/// B-860: Der Reset-Schritt `.deletePresenceZone` im eigenen Cloud-Lauf.
///
/// Geprüft wird die Engine-Seite des Vertrags: Reihenfolge vor dem Broadcast, fehlender Port als
/// No-op, Fehler als gewöhnlicher Schrittfehler mit Wiederholen. Dass `zoneNotFound` im Port als
/// Erfolg gilt, prüft `PresenceZoneCleanerTests` im Modul `IPTVPresenceCloud` — die Engine kennt
/// CloudKit nicht.
@Suite(.serialized) struct AppResetPresenceZoneTests {
    private final class ZoneSpy: AppResetPresenceZoneCleaning, Sendable {
        private let box = Mutex((calls: 0, failuresLeft: 0, signalsAtCall: [Int]()))
        private let signalCount: @Sendable () -> Int

        init(failures: Int = 0, signalCount: @escaping @Sendable () -> Int = { 0 }) {
            box.withLock { $0.failuresLeft = failures }
            self.signalCount = signalCount
        }

        var calls: Int { box.withLock { $0.calls } }
        /// Wie viele Reset-Signale beim Aufruf schon standen — 0 heißt „vor dem Broadcast".
        var signalsAtCall: [Int] { box.withLock { $0.signalsAtCall } }

        func deletePresenceZone() async throws {
            let signals = signalCount()
            let fail = box.withLock { state -> Bool in
                state.calls += 1
                state.signalsAtCall.append(signals)
                if state.failuresLeft > 0 {
                    state.failuresLeft -= 1
                    return true
                }
                return false
            }
            if fail { throw ZoneFailure.offline }
        }
    }

    private enum ZoneFailure: Error { case offline }

    private func signalCount(in environment: ResetTestEnvironment) -> Int {
        let container = environment.container
        return (try? ModelContext(container).fetchCount(FetchDescriptor<ResetSignal>())) ?? -1
    }

    private func run(
        _ environment: ResetTestEnvironment, zone: (any AppResetPresenceZoneCleaning)?, scope: AppResetScope
    ) async throws {
        let engine = environment.makeEngine(
            cursorStore: MemoryResetSignalCursorStore(initial: nil), presenceZone: zone
        )
        try await ActivityQuiesce.$current.withValue(environment.quiesce) {
            try await engine.run(scope: scope)
        }
    }

    @Test func theOwnCloudRunDeletesThePresenceZoneBeforeTheBroadcast() async throws {
        let environment = try ResetTestEnvironment()
        let container = environment.container
        let spy = ZoneSpy(signalCount: {
            (try? ModelContext(container).fetchCount(FetchDescriptor<ResetSignal>())) ?? -1
        })

        try await run(environment, zone: spy, scope: .own(broadcastWipesDeviceState: false))

        #expect(spy.calls == 1)
        // Beim Aufruf der Zone stand noch kein Signal; danach genau eines.
        #expect(spy.signalsAtCall == [0])
        #expect(signalCount(in: environment) == 1)
    }

    @Test func aMissingPortMakesTheStepANoOp() async throws {
        let environment = try ResetTestEnvironment()

        try await run(environment, zone: nil, scope: .own(broadcastWipesDeviceState: false))

        // Der Lauf endet sauber, der Broadcast ist trotzdem passiert.
        #expect(signalCount(in: environment) == 1)
        #expect(environment.stateStore.load().isRunning == false)
    }

    @Test func aFailingZoneDeletionFailsTheStepAndRetryContinuesWithoutRepeatingEarlierSteps() async throws {
        let environment = try ResetTestEnvironment()
        let spy = ZoneSpy(failures: 1)
        let engine = environment.makeEngine(
            cursorStore: MemoryResetSignalCursorStore(initial: nil), presenceZone: spy
        )

        await #expect(throws: AppResetError.self) {
            try await ActivityQuiesce.$current.withValue(environment.quiesce) {
                try await engine.run(scope: .own(broadcastWipesDeviceState: false))
            }
        }
        let afterFailure = environment.stateStore.load()
        #expect(afterFailure.isRunning)
        #expect(afterFailure.failedStep == .deletePresenceZone)
        #expect(afterFailure.lastCompletedStep == .sweep)
        // Kein Broadcast, solange die Zone steht: „Aufgeben" heißt, dass anderswo nichts passiert ist.
        #expect(signalCount(in: environment) == 0)

        try await ActivityQuiesce.$current.withValue(environment.quiesce) {
            try await engine.run()
        }
        #expect(spy.calls == 2)
        #expect(signalCount(in: environment) == 1)
        #expect(environment.stateStore.load().isRunning == false)
    }

    @Test func otherScopesNeverTouchThePresenceZone() async throws {
        for scope in [AppResetScope.ownLocal, .remoteFull(number: 1), .remoteCleanup(number: 1)] {
            let environment = try ResetTestEnvironment()
            let spy = ZoneSpy()
            try await run(environment, zone: spy, scope: scope)
            #expect(spy.calls == 0)
        }
    }
}
