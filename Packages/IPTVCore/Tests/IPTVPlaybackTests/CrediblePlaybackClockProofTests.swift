import Foundation
import Testing
@testable import IPTVPlayback

/// B-930 D2-3b (G4/G5): Zwei-Proben-Regel, Umsetzen ohne Erwartungsstelle, Sprung verwirft die Folge.
@Suite("Glaubwürdige Uhr: Zwei-Proben-Beleg und Umsetzen ohne Erwartung")
struct CrediblePlaybackClockProofTests {
    private func sample(_ clock: inout CrediblePlaybackClock, ms: Int, at uptime: TimeInterval, seekPending: Bool = false) {
        _ = clock.observe(timeMs: ms, lengthMs: 0, seekPending: seekPending, uptime: uptime)
    }

    @Test("Eine einzige Probe belegt nichts, auch nicht über 0,25 s (Startversatz-Fall)")
    func singleSampleProvesNothing() {
        var clock = CrediblePlaybackClock()
        sample(&clock, ms: 5_000, at: 1)
        #expect(clock.lastCredibleTime == 5)
        #expect(clock.provenTime == nil)
    }

    @Test("Zwei Proben im Tempo, ≥ 0,25 s weiter: belegt; danach folgt die belegte Zeit der Uhr")
    func twoSamplesProve() {
        var clock = CrediblePlaybackClock()
        sample(&clock, ms: 1_000, at: 10)
        sample(&clock, ms: 1_100, at: 10.1)
        #expect(clock.provenTime == nil)
        sample(&clock, ms: 1_300, at: 10.3)
        #expect(clock.provenTime == 1.3)
        sample(&clock, ms: 2_300, at: 11.3)
        #expect(clock.provenTime == 2.3)
    }

    @Test("Grenze: genau 0,25 s zählt, 0,249 s nicht")
    func advanceEdge() {
        var accepted = CrediblePlaybackClock()
        sample(&accepted, ms: 0, at: 1)
        sample(&accepted, ms: 250, at: 1.3)
        #expect(accepted.provenTime == 0.25)
        var rejected = CrediblePlaybackClock()
        sample(&rejected, ms: 0, at: 1)
        sample(&rejected, ms: 249, at: 1.3)
        #expect(rejected.provenTime == nil)
    }

    @Test("Stehende Uhr belegt nicht: 0,3 s Fortschritt in 10 s Wanduhr liegen unter dem halben Tempo")
    func nearlyStandingClockProvesNothing() {
        var clock = CrediblePlaybackClock()
        sample(&clock, ms: 1_000, at: 0)
        sample(&clock, ms: 1_300, at: 10)
        #expect(clock.provenTime == nil)
        // Bezugsprobe rückt nach; danach genügt ein Schritt im Tempo.
        sample(&clock, ms: 2_300, at: 11)
        #expect(clock.provenTime == 2.3)
    }

    @Test("Ein Sprung (anhängig gemeldet) verwirft die Probenfolge")
    func pendingSeekDiscardsSequence() {
        var clock = CrediblePlaybackClock()
        sample(&clock, ms: 1_000, at: 0)
        sample(&clock, ms: 2_000, at: 1)
        #expect(clock.provenTime == 2)
        sample(&clock, ms: 3_000, at: 2, seekPending: true)
        #expect(clock.provenTime == nil)
        sample(&clock, ms: 3_500, at: 3)
        #expect(clock.provenTime == nil)
        sample(&clock, ms: 4_500, at: 4)
        #expect(clock.provenTime == 4.5)
    }

    @Test("rebase verwirft die Folge; eine Probe vor dem Sprung zählt nicht mit der danach zusammen")
    func rebaseDiscardsSequence() {
        var clock = CrediblePlaybackClock()
        sample(&clock, ms: 1_000, at: 0)
        clock.rebase(expectedStart: 100)
        sample(&clock, ms: 100_000, at: 1)
        #expect(clock.provenTime == nil)
        sample(&clock, ms: 101_000, at: 2)
        #expect(clock.provenTime == 101)
    }

    @Test("Ohne Erwartungsstelle: weit entfernte erste Probe ist plausibel, der Altstand zählt nicht als Ort")
    func rebaseWithoutExpectation() {
        var clock = CrediblePlaybackClock()
        sample(&clock, ms: 1_000, at: 0)
        sample(&clock, ms: 2_000, at: 1)
        clock.rebaseWithoutExpectation()
        #expect(clock.lastCredibleTime == nil)
        #expect(clock.provenTime == nil)
        #expect(clock.everUsable)
        // 3 000 s liegt weit außerhalb des 30-s-Fensters, wäre mit Erwartung 0 verworfen worden.
        sample(&clock, ms: 3_000_000, at: 10)
        #expect(clock.lastCredibleTime == 3_000)
        #expect(clock.provenTime == nil)
        sample(&clock, ms: 3_001_000, at: 11)
        #expect(clock.provenTime == 3_001)
    }

    @Test("Ohne Erwartungsstelle: ein Ausreißer im Lauf wird weiter verworfen")
    func outlierStillRejectedAfterFirstSample() {
        var clock = CrediblePlaybackClock()
        clock.rebaseWithoutExpectation()
        sample(&clock, ms: 500_000, at: 0)
        sample(&clock, ms: 9_000_000, at: 1)
        #expect(clock.lastCredibleTime == 500)
    }

    @Test("Ein erneutes rebase mit Erwartung stellt das Fenster wieder her")
    func rebaseWithExpectationRestoresWindow() {
        var clock = CrediblePlaybackClock()
        clock.rebaseWithoutExpectation()
        clock.rebase(expectedStart: 0)
        sample(&clock, ms: 3_000_000, at: 0)
        #expect(clock.lastCredibleTime == nil)
    }
}
