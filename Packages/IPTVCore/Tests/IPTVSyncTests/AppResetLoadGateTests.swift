import Foundation
import Synchronization
import Testing
@testable import IPTVSync

/// B-897: Das ganze Eingabe-Alphabet der Tor-Entscheidung.
@Suite struct AppResetLoadGateTests {
    private final class Calls: Sendable {
        private let box = Mutex(0)
        func increment() { box.withLock { $0 += 1 } }
        var count: Int { box.withLock { $0 } }
    }

    private static let peeksWithFile: [FileAppResetStateStore.MarkerFilePeek] = [
        .running, .notRunning, .unreadable
    ]

    @Test func missingFileOpensWithoutReadingTheIdentity() async {
        let calls = Calls()
        let decision = await AppResetLoadGate.decision(peek: .missing) {
            calls.increment()
            return .identityUnavailable
        }
        #expect(decision == .open)
        #expect(calls.count == 0)
    }

    @Test(arguments: peeksWithFile)
    func existingFileIsAlwaysReadInFull(peek: FileAppResetStateStore.MarkerFilePeek) async {
        let calls = Calls()
        _ = await AppResetLoadGate.decision(peek: peek) {
            calls.increment()
            return .state(.idle)
        }
        #expect(calls.count == 1)
    }

    @Test(arguments: peeksWithFile)
    func ownedMarkerDecides(peek: FileAppResetStateStore.MarkerFilePeek) async {
        let cases: [(AppResetLoadGate.OwnedMarker, AppResetLoadGate.Decision)] = [
            (.state(.idle), .open),
            (.state(AppResetPersistedState(isRunning: false, lastCompletedStep: .disableCloudSync,
                                           abandoned: true)), .open),
            (.state(AppResetPersistedState(isRunning: true, lastCompletedStep: nil, scope: .ownLocal)),
             .closed(.running)),
            (.state(AppResetPersistedState(
                isRunning: true, lastCompletedStep: nil, scope: .ownLocal,
                emergencyWipe: .forInterruptedRun(scope: .ownLocal)
            )), .closed(.emergencyWipe)),
            // Auch ohne `isRunning`: ein Notlösch-Feld allein sperrt.
            (.state(AppResetPersistedState(
                isRunning: false, lastCompletedStep: nil, emergencyWipe: .unreadableMarker
            )), .closed(.emergencyWipe)),
            (.unreadable, .closed(.unreadable)),
            (.identityUnavailable, .closed(.identityUnavailable)),
            (.locationUnavailable, .closed(.locationUnavailable))
        ]
        for (owned, expected) in cases {
            let decision = await AppResetLoadGate.decision(peek: peek) { owned }
            #expect(decision == expected, "\(owned) bei \(peek)")
        }
    }
}
