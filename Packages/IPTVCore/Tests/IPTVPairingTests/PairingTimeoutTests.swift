import Testing
import Foundation
@testable import IPTVPairing

@Test func pairingTimeoutReturnsFastOperationResult() async throws {
    let result = try await PairingTimeout.run(seconds: 5) { "ok" }
    #expect(result == "ok")
}

@Test func pairingTimeoutPropagatesOperationErrorWhenFasterThanDeadline() async throws {
    struct DummyError: Error, Equatable {}
    await #expect(throws: DummyError()) {
        try await PairingTimeout.run(seconds: 5) {
            throw DummyError()
        }
    }
}

@Test func pairingTimeoutThrowsTimedOutWhenOperationNeverFinishesInTime() async throws {
    // Eine langsame, aber kooperativ Cancellation-fähige Operation (`Task.sleep` reagiert selbst
    // auf Abbruch) — genau das Verhalten von `NetworkPairingTransport.connect(to:)` seit dem
    // W3-Fix, wenn der Bonjour-Dienst nie gefunden wird. `run` muss trotzdem zeitnah zurückkehren,
    // OHNE auf das natürliche Ende der Operation zu warten.
    let clock = ContinuousClock()
    let start = clock.now
    await #expect(throws: PairingTransportError.timedOut) {
        try await PairingTimeout.run(seconds: 0.1) {
            // B-690: bewusst SEHR viel länger als das Zeitlimit. Diese Dauer ist die Regression —
            // sie tritt genau dann ein, wenn `run` doch auf das natürliche Ende wartet. Je weiter
            // sie vom Normalfall (0,1 s) entfernt liegt, desto mehr Luft hat die Grenze unten.
            try await Task.sleep(nanoseconds: 30_000_000_000)
            return "zu spät"
        }
    }
    let elapsed = start.duration(to: clock.now)
    // Die Schranke trennt zwei Verhalten (B-690): 0,1 s bei greifendem Zeitlimit gegen 30 s beim
    // Abwarten. Sie liegt weit von beidem entfernt und misst damit den Code, nicht die Auslastung
    // der Maschine — die vorherigen 3 Sekunden lagen nah genug am Normalfall, um unter Last eines
    // sequenziellen Simulatorlaufs zuzuschlagen.
    #expect(elapsed < .seconds(10))
}
