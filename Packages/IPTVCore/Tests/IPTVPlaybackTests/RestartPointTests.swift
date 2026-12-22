import Foundation
import Testing
@testable import IPTVPlayback

/// B-930 D2-3b (Abschnitt 6, G8, U4): die Ansatzstelle als reine Funktion über ein unveränderliches Abbild.
@Suite("Ansatzstelle des Neuansatzes")
struct RestartPointTests {
    private func plan(_ snapshot: RestartPoint.Snapshot) -> RestartPoint.Plan { RestartPoint.plan(from: snapshot) }

    @Test("MP4/MKV mit eigener Länge: Sekunden, bestätigter Stand; Anzeige darf sie zeigen")
    func ownLengthUsesSeconds() {
        let result = plan(.init(confirmedSeconds: 1_200, confirmedFraction: 0.2, ownLength: 6_000, expectedDuration: 6_000))
        #expect(result == .init(jump: .seconds(1_200), displaySeconds: 1_200))
    }

    @Test("Ein offener Sprung (pending) hat Vorrang vor dem bestätigten Stand — in der Art des Ziels")
    func openSeekBeatsConfirmedState() {
        let withLength = plan(.init(confirmedSeconds: 100, openSeek: .init(location: .seconds(4_000)), ownLength: 6_000))
        #expect(withLength.jump == .seconds(4_000))
        let ts = plan(.init(confirmedFraction: 0.1, openSeek: .init(location: .fraction(0.8))))
        #expect(ts == .init(jump: .fraction(0.8), displaySeconds: nil))
    }

    @Test("TS ohne eigene Länge: Anteil — und nie Anbieter-Sekunden in Anzeige oder Sprungziel (U4)")
    func tsNeverProducesSeconds() {
        let fromFraction = plan(.init(confirmedFraction: 0.5, expectedDuration: 6_000))
        #expect(fromFraction == .init(jump: .fraction(0.5), displaySeconds: nil))
        // Zeit und Soll-Laufzeit gehen der rohen Position vor (V1.4, wie das Ende-Urteil).
        let timeBeforePosition = plan(.init(confirmedSeconds: 300, confirmedFraction: 0.2, expectedDuration: 600))
        #expect(timeBeforePosition == .init(jump: .fraction(0.5), displaySeconds: nil))
        let fromSeconds = plan(.init(confirmedSeconds: 1_500, expectedDuration: 6_000))
        #expect(fromSeconds == .init(jump: .fraction(0.25), displaySeconds: nil))
        let fromOpenSeconds = plan(.init(openSeek: .init(location: .seconds(3_000)), expectedDuration: 6_000))
        #expect(fromOpenSeconds == .init(jump: .fraction(0.5), displaySeconds: nil))
        // Keine Soll-Laufzeit, keine Position: Sekunden lassen sich nicht in einen Anteil verwandeln.
        #expect(plan(.init(confirmedSeconds: 1_500)).jump == .none)
    }

    @Test("Ohne Ansatzdaten: Start ohne Sprung; unbrauchbare Werte zählen als fehlend")
    func startWithoutSeek() {
        #expect(plan(.init()) == .init(jump: .none, displaySeconds: nil))
        #expect(plan(.init(confirmedSeconds: .nan, confirmedFraction: -1, ownLength: .infinity, expectedDuration: -5)).jump == .none)
        // Eigene Länge, aber keine Zeit: nicht `.seconds`.
        #expect(plan(.init(confirmedFraction: 0.3, ownLength: 6_000)).jump == .fraction(0.3))
        #expect(plan(.init(ownLength: 6_000)).jump == .none)
    }

    @Test("Anteile werden auf 0…1 begrenzt; Anteil 0 ist ein gültiger Wert")
    func fractionClamped() {
        #expect(plan(.init(confirmedFraction: 1.7)).jump == .fraction(1))
        #expect(plan(.init(confirmedFraction: 0)).jump == .fraction(0))
    }

    @Test("Das Abbild ist ein Wert: Eine spätere Änderung am Lauf ändert die berechnete Stelle nicht")
    func snapshotIsImmutable() {
        var live = RestartPoint.Snapshot(confirmedSeconds: 900, ownLength: 6_000)
        let frozen = live
        live.confirmedSeconds = nil
        live.openSeek = .init(location: .seconds(10))
        #expect(plan(frozen).jump == .seconds(900))
    }
}
