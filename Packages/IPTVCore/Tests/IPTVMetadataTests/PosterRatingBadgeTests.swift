import Testing
import Foundation
import IPTVModels
@testable import IPTVMetadata

/// B-783 — was auf einer Kachel als Wertung gelten darf.
///
/// **Der Punkt, um den es geht, ist die Null.** Anbieter senden `0` für jeden Titel, den noch
/// niemand bewertet hat, und eine Formatierung macht daraus ein sauber aussehendes „0.0". Im Konkurrenz-Screenshot, der diesen Punkt ausgelöst hat, trugen neun von
/// neun Kacheln so einen Wert. Ein Rückfallwert, der als Urteil auftritt, kostet mehr Vertrauen,
/// als das Abzeichen einbringt — deshalb ist diese Regel geprüft und steht nicht als `if` in einer
/// Ansicht.
@Suite struct PosterRatingBadgeTests {
    @Test func aRealRatingIsShownWithOneDecimal() {
        #expect(PosterRatingBadge.text(for: "7.8") == "7.8")
        #expect(PosterRatingBadge.text(for: "10.0") == "10.0")
        #expect(PosterRatingBadge.text(for: "0.1") == "0.1")
    }

    /// Null ist keine Wertung, sondern ihr Fehlen. Auf der Skala von 0 bis 10 gibt es sie nicht.
    @Test(arguments: ["0", "0.0", "0.00", "-0.0", "-1.5"])
    func nothingAtOrBelowZeroCountsAsARating(_ value: String) {
        #expect(PosterRatingBadge.text(for: value) == nil)
    }

    /// Fehlend, leer und nur Leerraum sind derselbe Fall: kein Abzeichen.
    @Test(arguments: [nil, "", "   ", "\n"])
    func absentValuesShowNothing(_ value: String?) {
        #expect(PosterRatingBadge.text(for: value) == nil)
    }

    /// Was keine Zahl ist, wird nicht gedeutet — lieber kein Abzeichen als eines, das etwas
    /// anderes behauptet, als der Anbieter meinte. Dazu gehören Werte über 10, Exponent- und
    /// Sonderschreibweisen (E10).
    @Test(arguments: [
        "gut", "8/10", "★ 7.8", "10.1", "11", "1e1", "nan", "inf", "7.", ".5", "1.2.3"
    ])
    func valuesThatAreNotANumberShowNothing(_ value: String) {
        #expect(PosterRatingBadge.text(for: value) == nil)
    }

    /// Gerätetest 2026-10-15: Anbieter liefern Wertungen wie „7.335“. Angezeigt wird eine
    /// Nachkommastelle, kaufmännisch gerundet.
    @Test func moreDecimalsAreRoundedToOne() {
        #expect(PosterRatingBadge.text(for: "7.335") == "7.3")
        #expect(PosterRatingBadge.text(for: "7.25") == "7.3")
        #expect(PosterRatingBadge.text(for: "7,35") == "7.4")
    }

    /// Umgebender Leerraum ist ein Formatierungsunfall, kein Inhalt — er darf eine echte Wertung
    /// nicht verhindern.
    @Test func surroundingWhitespaceDoesNotHideARating() {
        #expect(PosterRatingBadge.text(for: "  6.4 ") == "6.4")
    }

    /// E10: Das Komma zählt als Punkt, und angezeigt wird immer mit genau einer Nachkommastelle.
    @Test func commaCountsAsPointAndOneDecimalIsAlwaysShown() {
        #expect(PosterRatingBadge.text(for: "7,5") == "7.5")
        #expect(PosterRatingBadge.text(for: "8") == "8.0")
        #expect(PosterRatingBadge.text(for: "10") == "10.0")
    }

    /// Ein bereits kanonisch gespeicherter Wert bleibt beim Anzeigen unverändert (idempotent) —
    /// Import und Anzeige wenden dieselbe Regel an.
    @Test(arguments: ["0.1", "5.0", "7.5", "10.0"])
    func aCanonicalValueSurvivesASecondPass(_ value: String) {
        #expect(PosterRatingBadge.text(for: value) == value)
        #expect(ProviderRating.normalized(PosterRatingBadge.text(for: value)) == value)
    }
}
