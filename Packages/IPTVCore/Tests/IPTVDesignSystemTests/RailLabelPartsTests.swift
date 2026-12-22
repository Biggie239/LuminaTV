import Testing
@testable import IPTVDesignSystem

/// B-965: Überschrift und „Alle anzeigen“-Kachel einer Startseiten-Reihe lesen dieselbe Aufteilung.
@Suite("Startseite — Reihentitel und Untertitel (RailLabelParts)")
struct RailLabelPartsTests {
    @Test("Entdecken-Reihe: Kategorie steht im Untertitel")
    func discoverLabelSplits() {
        let parts = RailLabelParts(label: "Filme entdecken · Action")
        #expect(parts.title == "Filme entdecken")
        #expect(parts.subtitle == "Action")
    }

    @Test("Ohne Trenner bleibt es ein reiner Titel", arguments: ["Weiterschauen", "Diese Woche im Trend: Filme", "A·B"])
    func plainLabelHasNoSubtitle(label: String) {
        let parts = RailLabelParts(label: label)
        #expect(parts.title == label)
        #expect(parts.subtitle == nil)
    }

    @Test("Ein Trenner im Kategorienamen bleibt im Untertitel")
    func onlyTheFirstSeparatorCounts() {
        let parts = RailLabelParts(label: "Serien entdecken · Krimi · Thriller")
        #expect(parts.title == "Serien entdecken")
        #expect(parts.subtitle == "Krimi · Thriller")
    }
}
