import Testing
@testable import IPTVDesignSystem

/// Regressionstest (B-745): Zwei getrennte Berührungen desselben
/// Buchstabens müssen zwei Sprünge auslösen. Die erste Fassung verwarf die zweite — und der
/// Kommentar daneben behauptete, sie funktioniere.
@Suite("JumpRailSelectionRule")
struct JumpRailSelectionTests {
    private func neu(
        after current: JumpRailSelection?, _ symbol: String, startsNewGesture: Bool
    ) -> JumpRailSelection? {
        JumpRailSelectionRule.next(after: current, symbol: symbol, startsNewGesture: startsNewGesture)
    }

    /// DER Fall: springen, weiterscrollen, denselben Buchstaben erneut antippen.
    @Test("Zweimal derselbe Buchstabe in zwei Gesten ergibt zwei Auswahlen")
    func repeatedTapOnSameLetterSelectsAgain() {
        let ersteBeruehrung = neu(after: nil, "M", startsNewGesture: true)
        #expect(ersteBeruehrung?.symbol == "M")

        let zweiteBeruehrung = neu(after: ersteBeruehrung, "M", startsNewGesture: true)
        #expect(zweiteBeruehrung?.symbol == "M")
        // Der Buchstabe ist derselbe — die Auswahl darf trotzdem nicht gleich sein, sonst merkt
        // die Ansicht den zweiten Tipp nicht.
        #expect(zweiteBeruehrung != ersteBeruehrung)
        #expect(zweiteBeruehrung?.generation == (ersteBeruehrung?.generation ?? 0) + 1)
    }

    /// Innerhalb EINER Ziehbewegung bleibt derselbe Buchstabe still — sonst löste jedes
    /// Fingerzucken einen weiteren Sprung aus.
    @Test("Innerhalb einer Geste zählt nur ein Buchstabenwechsel")
    func sameLetterWithinOneGestureStaysQuiet() {
        let start = neu(after: nil, "M", startsNewGesture: true)
        #expect(neu(after: start, "M", startsNewGesture: false) == nil)
    }

    @Test("Ein Wechsel während der Ziehbewegung wird angenommen")
    func changingLetterWithinGestureSelects() {
        let start = neu(after: nil, "M", startsNewGesture: true)
        let weiter = neu(after: start, "N", startsNewGesture: false)
        #expect(weiter?.symbol == "N")
        #expect(weiter?.generation == (start?.generation ?? 0) + 1)
    }

    @Test("Die allererste Berührung wird immer angenommen")
    func firstTouchAlwaysSelects() {
        #expect(neu(after: nil, "A", startsNewGesture: true)?.symbol == "A")
        #expect(neu(after: nil, "A", startsNewGesture: false)?.symbol == "A")
    }

    /// Eine lange Ziehbewegung über viele Buchstaben und zurück — die Nummer wächst monoton,
    /// damit die Ansicht jeden Schritt als neu erkennt.
    @Test("Über eine Ziehbewegung hinweg wächst die Nummer bei jedem Wechsel")
    func generationGrowsAcrossDrag() {
        var aktuell = neu(after: nil, "A", startsNewGesture: true)
        for symbol in ["B", "C", "B", "A"] {
            let naechste = neu(after: aktuell, symbol, startsNewGesture: false)
            #expect(naechste?.symbol == symbol)
            #expect(naechste?.generation == (aktuell?.generation ?? 0) + 1)
            aktuell = naechste
        }
    }
}
