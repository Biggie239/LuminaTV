import Testing
@testable import IPTVDesignSystem

/// Kanten des Sprung-Fensters (B-724). Der Kern der Reparatur — dass die Ansicht nach einem Sprung
/// stehen bleibt — ist Oberflächenverhalten und im Simulator belegt, nicht hier. Diese Suite pinnt
/// die Rechnung darunter: wo das Fenster beginnt und welche Zeile den Anker trägt.
@Suite("JumpWindowPlan")
struct JumpWindowPlanTests {
    @Test("Das Fenster beginnt eine Seite vor dem Ziel")
    func windowStartsOnePageBeforeTarget() {
        #expect(JumpWindowPlan.windowStart(target: 5_000, pageSize: 150) == 4_850)
    }

    @Test("Am Listenanfang wird geklemmt statt negativ zu werden")
    func windowStartClampsAtListStart() {
        #expect(JumpWindowPlan.windowStart(target: 0, pageSize: 150) == 0)
        #expect(JumpWindowPlan.windowStart(target: 40, pageSize: 150) == 0)
        #expect(JumpWindowPlan.windowStart(target: 150, pageSize: 150) == 0)
    }

    @Test("Der Anker ist die erste geladene Zeile, die das Ziel erreicht")
    func anchorIsFirstRowAtOrAfterTarget() {
        #expect(JumpWindowPlan.anchorIndex(absoluteOffsets: [100, 101, 102, 103], target: 102) == 2)
        #expect(JumpWindowPlan.anchorIndex(absoluteOffsets: [100, 101, 102], target: 100) == 0)
    }

    /// Der Fall, für den es die Offset-Liste überhaupt gibt: Zwischen Fensterstart und Ziel sind
    /// Zeilen weggefiltert. Eine Differenz `Ziel − Fensterstart` zeigte hier auf die falsche Karte.
    @Test("Weggefilterte Zeilen zwischen Fensterstart und Ziel verschieben den Anker nicht")
    func anchorSurvivesFilteredRows() {
        // Geladen wurden die Offsets 100, 103, 104, 107 — 101, 102, 105, 106 sind Promo-Zeilen.
        let offsets = [100, 103, 104, 107]
        // Ziel 105 existiert als sichtbare Zeile nicht; der Anker rückt auf die nächste dahinter.
        #expect(JumpWindowPlan.anchorIndex(absoluteOffsets: offsets, target: 105) == 3)
        // Und die reine Differenz hätte danebengelegen: 105 − 100 = 5 ist gar kein gültiger Index.
        #expect(offsets.indices.contains(105 - 100) == false)
    }

    @Test("Ohne erreichbare Zielzeile gibt es keinen Anker")
    func noAnchorWhenTargetIsBeyondLoadedRows() {
        #expect(JumpWindowPlan.anchorIndex(absoluteOffsets: [10, 11, 12], target: 99) == nil)
        #expect(JumpWindowPlan.anchorIndex(absoluteOffsets: [], target: 0) == nil)
    }
}
