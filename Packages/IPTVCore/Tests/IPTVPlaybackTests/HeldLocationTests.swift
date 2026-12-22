import Foundation
import Testing
@testable import IPTVPlayback

/// B-930 D2-4b (Plan 4.3, K2, K6, B7): `HeldLocation.resolve` als Tabelle. Die Stelle kommt nie aus VLC nach dem Anhalten — die
/// Funktion bekommt nur, was **vor** dem Anhalten eingefroren wurde, plus das Ziel eines Sprungs dieses Halts.
@Suite("Haltestelle – reine Funktion")
struct HeldLocationTests {
    private func frozen(
        seconds: TimeInterval? = nil, fraction: Double? = nil, ownLength: TimeInterval? = nil, expected: TimeInterval? = nil
    ) -> RestartPoint.Snapshot {
        RestartPoint.Snapshot(
            confirmedSeconds: seconds, confirmedFraction: fraction, ownLength: ownLength, expectedDuration: expected
        )
    }

    @Test("Rang 1: Das Ziel eines Sprungs dieses Halts schlägt die eingefrorene Stelle (F6, D11)")
    func seekTargetOfThisHaltWins() {
        let input = HeldLocation.Input(seekTarget: .seconds(300), frozen: frozen(seconds: 40, ownLength: 600))
        #expect(HeldLocation.resolve(input) == .seconds(300))
        let fractional = HeldLocation.Input(seekTarget: .fraction(0.4), frozen: frozen(fraction: 0.1))
        #expect(HeldLocation.resolve(fractional) == .fraction(0.4))
    }

    @Test("Rang 1: Sekunden ohne eigene Länge werden über die Soll-Laufzeit zum Anteil (K6c); ohne beides gibt es keine Stelle")
    func secondsTargetWithoutOwnLength() {
        let converted = HeldLocation.Input(seekTarget: .seconds(300), frozen: frozen(seconds: 40, expected: 1_200))
        #expect(HeldLocation.resolve(converted) == .fraction(0.25))
        // Nie die veraltete eingefrorene Stelle statt des Sprungs des Nutzers.
        let unresolvable = HeldLocation.Input(seekTarget: .seconds(300), frozen: frozen(seconds: 40), nothingPlayed: true)
        #expect(HeldLocation.resolve(unresolvable) == .none)
        let invalid = HeldLocation.Input(seekTarget: .seconds(.nan), frozen: frozen(seconds: 40, ownLength: 600))
        #expect(HeldLocation.resolve(invalid) == .none)
    }

    @Test("Rang 2: die eingefrorene Stelle über RestartPoint — Sekunden bei eigener Länge, sonst Anteil")
    func frozenSnapshot() {
        #expect(HeldLocation.resolve(.init(frozen: frozen(seconds: 40, fraction: 0.1, ownLength: 600))) == .seconds(40))
        #expect(HeldLocation.resolve(.init(frozen: frozen(seconds: 120, fraction: 0.1, expected: 1_200))) == .fraction(0.1))
        #expect(HeldLocation.resolve(.init(frozen: frozen(fraction: 0.37))) == .fraction(0.37))
        // Eine Stelle vor dem Laufanfang-Fall: Sie gewinnt auch, wenn „nichts gespielt“ gesetzt ist.
        #expect(HeldLocation.resolve(.init(frozen: frozen(seconds: 5, ownLength: 600), nothingPlayed: true)) == .seconds(5))
    }

    @Test("Rang 3: Laufanfang nur im ersten Lauf, wenn nichts gespielt wurde oder der Lauf erst kurz lief (K2)")
    func runStart() {
        #expect(HeldLocation.resolve(.init(nothingPlayed: true)) == .runStart)
        #expect(HeldLocation.resolve(.init(nothingPlayed: false, runAge: 2.9)) == .runStart)
        #expect(HeldLocation.resolve(.init(nothingPlayed: false, runAge: 3.0)) == HeldLocation.Result.none)
        #expect(HeldLocation.resolve(.init(nothingPlayed: false, runAge: nil)) == HeldLocation.Result.none)
        #expect(HeldLocation.resolve(.init(nothingPlayed: false, runAge: .nan)) == HeldLocation.Result.none)
        // Ein Neuansatz an einer Stelle ≠ 0 springt nie an den Titelanfang (F5).
        #expect(HeldLocation.resolve(.init(nothingPlayed: true, isFirstRun: false)) == HeldLocation.Result.none)
        #expect(HeldLocation.resolve(.init(nothingPlayed: false, isFirstRun: false, runAge: 1)) == HeldLocation.Result.none)
    }

    @Test("Rang 4: Restklasse — gespielt, keine Stelle, kein kurzer Lauf: kein Sprung")
    func remainder() {
        #expect(HeldLocation.resolve(.init(frozen: frozen(), nothingPlayed: false, runAge: 60)) == HeldLocation.Result.none)
    }

    @Test("B7: Die Funktion kennt keine VLC-Zeit — dieselbe Eingabe, dasselbe Ergebnis, egal wie lange der Halt dauerte")
    func independentOfHaltDuration() {
        let input = HeldLocation.Input(frozen: frozen(seconds: 40, ownLength: 600))
        let results = (0..<5).map { _ in HeldLocation.resolve(input) }
        #expect(Set(results.map(String.init(describing:))).count == 1)
        #expect(results.first == .seconds(40))
    }
}
