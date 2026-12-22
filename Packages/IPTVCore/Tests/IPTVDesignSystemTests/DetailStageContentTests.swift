import Testing
@testable import IPTVDesignSystem

/// B-839 — die Entscheidungen, die Detailbühne, Pfeil und Fokusziele gemeinsam treffen. Reine
/// Logik: Zeigt der Pfeil „darunter geht es weiter", muss darunter auch etwas erreichbar sein.
@Suite struct DetailStageContentTests {
    // MARK: Crew

    @Test(arguments: [
        (String?.none, [String](), false),
        (String?.some(""), [""], false),
        (String?.some("Regie"), [String](), true),
        (String?.none, ["Autorin"], true),
        (String?.some(""), ["", "Autorin"], true)
    ])
    func crewNeedsANonEmptyName(director: String?, writers: [String], expected: Bool) {
        #expect(DetailStageContent.hasCrew(director: director, writers: writers) == expected)
    }

    // MARK: Info-Abschnitt (steuert Pfeil und Haarlinie der Filmbühne)

    /// B-902 PR 7: Ein Quellenhinweis reserviert keinen Platz mehr — ohne Besetzung und Regie gibt es keinen
    /// Abschnitt (die Funktion kennt keinen Hinweis-Eingang mehr).
    @Test func emptyInfoSectionHasNoContent() {
        #expect(!DetailStageContent.hasInfoSection(castCount: 0, director: nil, writers: []))
    }

    @Test func eachBlockAloneMakesTheInfoSection() {
        #expect(DetailStageContent.hasInfoSection(castCount: 1, director: nil, writers: []))
        #expect(DetailStageContent.hasInfoSection(castCount: 0, director: "X", writers: []))
    }

    @Test func blankCrewDoesNotCountAsContent() {
        #expect(!DetailStageContent.hasInfoSection(castCount: 0, director: "", writers: [""]))
    }

    // MARK: Serie: Pfeil nur bei erreichbarem Inhalt

    @Test func seriesWithoutAnythingBelowShowsNoArrow() {
        #expect(!DetailStageContent.seriesHasContentBelow(hasInfoSection: false, seasonCount: 0, visibleEpisodeCount: 0))
        // Eine einzelne Staffel zeigt keine Chip-Reihe, und ohne Folgen bleibt nur der Leerzustand.
        #expect(!DetailStageContent.seriesHasContentBelow(hasInfoSection: false, seasonCount: 1, visibleEpisodeCount: 0))
    }

    @Test func seriesArrowFollowsEachReachableBlock() {
        #expect(DetailStageContent.seriesHasContentBelow(hasInfoSection: true, seasonCount: 0, visibleEpisodeCount: 0))
        #expect(DetailStageContent.seriesHasContentBelow(hasInfoSection: false, seasonCount: 2, visibleEpisodeCount: 0))
        #expect(DetailStageContent.seriesHasContentBelow(hasInfoSection: false, seasonCount: 1, visibleEpisodeCount: 3))
    }
}
