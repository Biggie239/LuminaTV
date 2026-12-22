import Testing
@testable import IPTVDesignSystem

/// B-898 R2 (Plan 8): Eine Karte ist ein Element — Titel, Meta und Restzeit im
/// Label, der Fortschritt als Wert.
@Suite("Leinwand — Karten-VoiceOver (CardAccessibility)")
struct CardAccessibilityTests {
    @Test("Label mit Restzeit: Titel, Meta und Restzeit, durch Komma getrennt")
    func labelWithCaption() {
        #expect(CardAccessibility.label(parts: ["Glass Tide", "Drama · 2026", "Noch 31 Min"])
            == "Glass Tide, Drama · 2026, Noch 31 Min")
    }

    @Test("Label ohne Restzeit: nichts bleibt hängen")
    func labelWithoutCaption() {
        #expect(CardAccessibility.label(parts: ["Glass Tide", "Drama · 2026", nil]) == "Glass Tide, Drama · 2026")
        #expect(CardAccessibility.label(parts: ["Glass Tide", "  ", ""]) == "Glass Tide")
        #expect(CardAccessibility.label(parts: []) == "")
    }

    @Test("Fortschritt in ganzen Prozent, begrenzt auf 0 bis 100")
    func progressPercent() {
        #expect(CardAccessibility.progressPercent(0.374) == 37)
        #expect(CardAccessibility.progressPercent(0.375) == 38)
        #expect(CardAccessibility.progressPercent(0) == 0)
        #expect(CardAccessibility.progressPercent(1.4) == 100)
        #expect(CardAccessibility.progressPercent(-0.2) == 0)
        #expect(CardAccessibility.progressPercent(nil) == nil)
        #expect(CardAccessibility.progressPercent(.nan) == nil)
    }

    @Test("Wert nennt die Prozentzahl; ohne Fortschritt gibt es keinen Wert")
    func progressValue() {
        // Im Paket-Testbündel fehlt der App-Katalog: Dort steht der Schlüssel mit eingesetzter Zahl.
        #expect(CardAccessibility.progressValue(0.37)?.contains("37") == true)
        #expect(CardAccessibility.progressValue(nil) == nil)
    }
}
