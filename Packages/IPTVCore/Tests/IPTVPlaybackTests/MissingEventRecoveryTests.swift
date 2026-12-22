import Foundation
import Testing
@testable import IPTVPlayback

/// B-930 D2-1 (V3.4, M5b): Verlorene Anfangsereignisse (~1 % der Medienwechsel).
@Suite("Verlorene Ereignisse – Wiederherstellung")
struct MissingEventRecoveryTests {
    private typealias Recovery = MissingEventRecovery

    private func decide(
        scheduled: Int = 5, current: Int = 5, since: TimeInterval = 2, saw: Bool = false,
        state: Recovery.ObservedState = .playing, bound: Bool = true, bytes: Int = 100, pictures: Int = 3
    ) -> Recovery.Decision {
        Recovery.decide(
            scheduledEpoch: scheduled, currentEpoch: current, sinceOwnStart: since, sawOpeningOrPlaying: saw,
            evidence: .init(playerState: state, mediaIsBound: bound, readBytesGain: bytes, displayedPicturesGain: pictures)
        )
    }

    @Test("Nach 2 s ohne opening/playing und nachweislich spielend: .playing synthetisieren")
    func synthesizes() {
        #expect(Recovery.deadline == 2)
        #expect(decide() == .synthesizePlaying)
        #expect(decide(bytes: 0, pictures: 4) == .synthesizePlaying)
        #expect(decide(bytes: 900, pictures: 0) == .synthesizePlaying)
    }

    @Test("Vor Ablauf der Frist oder mit bereits eingetroffenen Ereignissen: nichts tun")
    func nothingToDo() {
        #expect(decide(since: 1.99) == .noActionNeeded)
        #expect(decide(saw: true) == .noActionNeeded)
        #expect(decide(since: .nan) == .noActionNeeded)
    }

    @Test("Ohne Beleg greift die Startfrist der Sitzung: falscher Zustand, fremdes Medium, kein Zuwachs")
    func noEvidence() {
        for state in [Recovery.ObservedState.nothingSpecial, .opening, .paused, .stopping, .stopped, .error] {
            #expect(decide(state: state) == .leaveToStartDeadline, "\(state)")
        }
        #expect(decide(bound: false) == .leaveToStartDeadline)
        #expect(decide(bytes: 0, pictures: 0) == .leaveToStartDeadline)
        #expect(decide(bytes: -4, pictures: 0) == .leaveToStartDeadline)
    }

    @Test("Ersetzter Lauf: eine Antwort mit alter oder künftiger Epoche wird verworfen, auch mit vollem Beleg")
    func staleEpochDiscarded() {
        #expect(decide(scheduled: 4, current: 5) == .discard)
        #expect(decide(scheduled: 6, current: 5) == .discard)
        #expect(decide(scheduled: 4, current: 5, since: 0, saw: true) == .discard)
    }
}
