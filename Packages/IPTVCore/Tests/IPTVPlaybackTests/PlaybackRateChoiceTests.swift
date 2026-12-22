import Testing
@testable import IPTVPlayback

/// B-669: Die Stufen des Wiedergabetempos. Getestet werden die Eigenschaften, an denen die
/// Bedienung hängt — nicht die einzelnen Zahlen, die der Typ ohnehin selbst nennt.
@Suite struct PlaybackRateChoiceTests {
    /// Die Reihenfolge der Aufzählung IST die Reihenfolge im Blatt und im Panel. Liefe sie
    /// durcheinander, stünde „2×" zwischen „0,5×" und „1×".
    @Test func stepsAreOrderedAndDistinct() {
        let factors = PlaybackRateChoice.allCases.map(\.factor)
        #expect(factors == factors.sorted())
        #expect(Set(factors).count == factors.count)
    }

    /// Normal ist die Vorgabe nach jedem Start und muss exakt 1 sein — ein Wert wie 0,999 ließe die
    /// Wiedergabe langsam driften.
    @Test func normalIsExactlyOne() {
        #expect(PlaybackRateChoice.normal.factor == 1)
    }

    /// Jede Stufe braucht eine Beschriftung, und keine zwei dürfen gleich aussehen — sonst zeigt das
    /// Blatt zwei ununterscheidbare Knöpfe.
    @Test func everyStepIsLabelledDistinctly() {
        let labels = PlaybackRateChoice.allCases.map(\.label)
        #expect(labels.allSatisfy { !$0.isEmpty })
        #expect(Set(labels).count == labels.count)
        #expect(labels.allSatisfy { $0.hasSuffix("×") })
    }

    /// Der Vorlesetext trägt das Mal-Zeichen nicht weiter — es wird nicht sinnvoll vorgelesen.
    @Test func theSpokenLabelAvoidsTheMultiplicationSign() {
        #expect(PlaybackRateChoice.allCases.allSatisfy { !$0.accessibilityLabel.contains("×") })
    }
}
