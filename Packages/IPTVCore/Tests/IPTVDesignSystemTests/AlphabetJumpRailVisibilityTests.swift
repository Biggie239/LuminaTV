import Testing
@testable import IPTVDesignSystem

/// Der Produktentscheid zur Sichtbarkeit der A–Z-Leiste (B-745), festgehalten als Test — damit ein
/// späteres Ändern eine bewusste Entscheidung ist und kein Nebeneffekt.
@Suite("AlphabetJumpRailVisibility")
struct AlphabetJumpRailVisibilityTests {
    private func sichtbar(
        totalCount: Int?, letterCount: Int = 8, accessibility: Bool = false
    ) -> Bool {
        AlphabetJumpRailVisibility.isVisible(
            totalCount: totalCount, letterCount: letterCount, usesAccessibilityTextSize: accessibility
        )
    }

    @Test("Ab der Mindestgröße sichtbar, darunter nicht")
    func visibleFromMinimumEntries() {
        let grenze = AlphabetJumpRailVisibility.minimumEntries
        #expect(sichtbar(totalCount: grenze))
        #expect(sichtbar(totalCount: grenze + 1))
        #expect(sichtbar(totalCount: grenze - 1) == false)
        #expect(sichtbar(totalCount: 0) == false)
    }

    /// Der Home-Entdecken-Weg reicht keinen Gesamtzähler durch. Ohne ihn ist die Schwelle nicht
    /// entscheidbar — dann bleibt die Leiste konsequent aus, statt zu raten.
    @Test("Ohne bekannten Gesamtzähler bleibt die Leiste aus")
    func hiddenWithoutKnownTotal() {
        #expect(sichtbar(totalCount: nil) == false)
    }

    @Test("Mit nur einem Sprungpunkt springt die Leiste nirgendwohin")
    func hiddenWithSingleLetter() {
        #expect(sichtbar(totalCount: 10_000, letterCount: 1) == false)
        #expect(sichtbar(totalCount: 10_000, letterCount: 0) == false)
        #expect(sichtbar(totalCount: 10_000, letterCount: 2))
    }

    /// Nutzerentscheid „wie das System es macht": Bei den Barrierefreiheits-Schriftgrößen weicht
    /// die Leiste einem einzelnen Bedienelement für VoiceOver.
    @Test("Bei Barrierefreiheits-Schriftgrößen weicht die Leiste")
    func hiddenAtAccessibilityTextSizes() {
        #expect(sichtbar(totalCount: 10_000, accessibility: true) == false)
    }
}
