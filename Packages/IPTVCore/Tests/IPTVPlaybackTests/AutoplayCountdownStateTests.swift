import Testing
@testable import IPTVPlayback

/// B-604 — die Countdown-Politik ohne Uhr: Reihenfolge der Restwerte, genau EIN Feuern, Abbruch
/// ist endgültig. Die echte Sekunden-Uhr sitzt in der View; ein Test, der 10 Sekunden abwartete,
/// wäre die bekannte Flackerquelle (B-610).
@Suite struct AutoplayCountdownStateTests {
    @Test func aFullRunCountsDownAndFiresExactlyOnce() {
        var state = AutoplayCountdownState(duration: 3)
        #expect(state.tick() == .counting(remaining: 2))
        #expect(state.tick() == .counting(remaining: 1))
        #expect(state.tick() == .fire)
        // Ein nachlaufender Tick darf NIE ein zweites Mal feuern — sonst startete die nächste
        // Folge doppelt.
        #expect(state.tick() == .finished)
        #expect(state.tick() == .finished)
    }

    @Test func cancelBeforeTheEndPreventsFiringForever() {
        var state = AutoplayCountdownState(duration: 3)
        _ = state.tick()
        state.cancel()
        #expect(state.tick() == .finished)
        #expect(state.tick() == .finished)
        #expect(state.isCancelled)
    }

    /// Der Wettlauf „Abbruch trifft zeitgleich mit dem letzten Tick ein": Ist der Abbruch zuerst
    /// verarbeitet, feuert der Tick nicht mehr — egal wie knapp.
    @Test func cancelOnTheLastSecondStillWins() {
        var state = AutoplayCountdownState(duration: 1)
        state.cancel()
        #expect(state.tick() == .finished)
    }

    @Test func cancelIsIdempotent() {
        var state = AutoplayCountdownState(duration: 2)
        state.cancel()
        state.cancel()
        #expect(state.tick() == .finished)
    }

    /// Ein Unsinns-Wert (0 oder negativ) wird auf mindestens eine Sekunde angehoben — ein
    /// Countdown, der sofort feuert, wäre ein Wechsel ohne Abbruchchance.
    @Test func nonPositiveDurationsClampToOneSecond() {
        var state = AutoplayCountdownState(duration: 0)
        #expect(state.remaining == 1)
        #expect(state.tick() == .fire)
    }

    @Test func theDefaultDurationIsTenSeconds() {
        #expect(AutoplayCountdownState.defaultDuration == 10)
        #expect(AutoplayCountdownState().remaining == 10)
    }
}
