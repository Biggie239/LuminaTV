import Foundation
import Testing
@testable import IPTVPlayback

/// B-669: Die Ersatzuhr aus B-509 zählt Echtzeit — das Video läuft aber mit dem
/// eingestellten Tempo. Ohne den Faktor wäre nicht nur die Anzeige falsch, sondern der gespeicherte
/// Weiterschauen-Punkt.
@Suite struct WallClockPositionTests {
    @Test func normalRateAdvancesOneSecondPerSecond() {
        #expect(PlaybackTime.wallClockPosition(base: 10, elapsedRealTime: 5, rateFactor: 1) == 15)
    }

    /// **Der Fehlerfall:** Bei doppeltem Tempo sind nach fünf echten Sekunden zehn
    /// Sekunden Film vergangen. Ohne den Faktor stünde hier 15 statt 20 — der Film liefe der
    /// Anzeige um die Hälfte davon.
    @Test func doubleRateAdvancesTwiceAsFast() {
        #expect(PlaybackTime.wallClockPosition(base: 10, elapsedRealTime: 5, rateFactor: 2) == 20)
    }

    /// Und umgekehrt: Bei halbem Tempo liefe die Anzeige voraus und der gespeicherte Punkt läge
    /// hinter Ungesehenem.
    @Test func halfRateAdvancesHalfAsFast() {
        #expect(PlaybackTime.wallClockPosition(base: 10, elapsedRealTime: 5, rateFactor: 0.5) == 12.5)
    }

    /// Ohne verstrichene Zeit bleibt die Position, wo sie war — unabhängig vom Tempo.
    @Test func withoutElapsedTimeThePositionHolds() {
        #expect(PlaybackTime.wallClockPosition(base: 42, elapsedRealTime: 0, rateFactor: 2) == 42)
    }

    /// Unsinnige Eingaben dürfen die Position nicht vergiften — sie landet sonst so im
    /// Weiterschauen-Speicher.
    @Test func nonsenseInputsFallBackToTheBase() {
        #expect(PlaybackTime.wallClockPosition(base: 30, elapsedRealTime: .nan, rateFactor: 1) == 30)
        #expect(PlaybackTime.wallClockPosition(base: 30, elapsedRealTime: .infinity, rateFactor: 1) == 30)
        #expect(PlaybackTime.wallClockPosition(base: 30, elapsedRealTime: 5, rateFactor: 0) == 30)
        #expect(PlaybackTime.wallClockPosition(base: 30, elapsedRealTime: -5, rateFactor: 1) == 30)
    }

    /// Eine negative Ausgangsposition kann es nicht geben.
    @Test func theResultIsNeverNegative() {
        #expect(PlaybackTime.wallClockPosition(base: -10, elapsedRealTime: 1, rateFactor: 1) >= 0)
    }
}
