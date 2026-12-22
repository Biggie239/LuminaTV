import Testing
import IPTVModels
@testable import IPTVMetadata

/// Die allgemeine Treffer-Auswahl (`TitleMatch.best(query:year:in:)`) mit TMDB-Treffern (B-902).
/// Die Regeln sind die bisherigen; die quellenneutralen Prüfungen stehen in `TitleMatchTests`.
@Suite struct TMDBTitleMatchTests {
    private func hit(
        _ id: Int, _ title: String, original: String? = nil, year: Int? = nil, type: TitleMediaType = .movie
    ) -> TMDBSearchHit {
        TMDBSearchHit(id: id, mediaType: type, title: title, originalTitle: original, year: year)
    }

    @Test func aSingleExactTitleMatchWins() {
        let hits = [hit(1, "Inception", year: 2010), hit(2, "Inception: The Cobol Job", year: 2010)]
        #expect(TitleMatch.best(query: "Inception", year: 2010, in: hits)?.id == 1)
    }

    @Test func theFuzzyFirstHitIsNeverTaken() {
        let hits = [hit(1, "Matrix Reloaded", year: 2003), hit(2, "Matrix Revolutions", year: 2003)]
        #expect(TitleMatch.best(query: "Matrix", year: 2003, in: hits) == nil)
    }

    @Test func theOriginalTitleMatchesToo() {
        let hits = [hit(10, "Die Geistervilla", original: "Haunted Mansion", year: 2003)]
        #expect(TitleMatch.best(query: "Haunted Mansion", year: nil, in: hits)?.id == 10)
        #expect(TitleMatch.best(query: "DE - Die Geistervilla (2003)", year: 2003, in: hits)?.id == 10)
    }

    @Test func theYearDecidesBetweenSameNamedWorks() {
        let hits = [hit(1, "Dune", year: 1984), hit(2, "Dune", year: 2021)]
        #expect(TitleMatch.best(query: "Dune", year: 2021, in: hits)?.id == 2)
        #expect(TitleMatch.best(query: "Dune", year: 1984, in: hits)?.id == 1)
    }

    @Test func sameNamedWorksWithoutAYearAreAmbiguous() {
        let hits = [hit(1, "Dune", year: 1984), hit(2, "Dune", year: 2021)]
        #expect(TitleMatch.best(query: "Dune", year: nil, in: hits) == nil)
    }

    @Test func aTieInTheSameYearGivesNoMatch() {
        let hits = [hit(1, "Crash", year: 2004), hit(2, "Crash", year: 2004)]
        #expect(TitleMatch.best(query: "Crash", year: 2004, in: hits) == nil)
    }

    /// Wie bisher: Der Matcher prüft das Jahr nicht als Bedingung. Ob TMDB damit Anbieterdaten
    /// verdrängt, sagt erst `TMDBMatchQuality`.
    @Test func aSingleExactHitWithAClearlyDifferentYearIsAccepted() {
        let hits = [hit(1, "Dune", year: 1984)]
        #expect(TitleMatch.best(query: "Dune", year: 2021, in: hits)?.id == 1)
    }

    @Test func noYearHitFallsBackToAllExactMatchesAndNeedsExactlyOne() {
        #expect(TitleMatch.best(query: "Dune", year: 2000, in: [hit(1, "Dune", year: 1984)])?.id == 1)
        #expect(TitleMatch.best(query: "Dune", year: 2000, in: [hit(1, "Dune", year: 1984), hit(2, "Dune", year: 2021)]) == nil)
    }

    @Test func aHitWithoutAYearMatchesWithoutAQueryYear() {
        #expect(TitleMatch.best(query: "Dune", year: nil, in: [hit(1, "Dune", year: nil)])?.id == 1)
    }

    @Test func theSameNumberTwiceCountsOnce() {
        let hits = [hit(7, "Heat", year: 1995), hit(7, "Heat", year: 1995)]
        #expect(TitleMatch.best(query: "Heat", year: 1995, in: hits)?.id == 7)
        #expect(TitleMatch.best(query: "Heat", year: nil, in: hits)?.id == 7)
    }

    @Test func nothingMatchesAnEmptyQueryOrAnEmptyList() {
        #expect(TitleMatch.best(query: "", year: nil, in: [hit(1, "X")]) == nil)
        #expect(TitleMatch.best(query: "Heat", year: nil, in: [TMDBSearchHit]()) == nil)
    }

    @Test func comparisonIgnoresCaseDiacriticsAndPunctuation() {
        let hits = [hit(1, "Amélie", year: 2001)]
        #expect(TitleMatch.best(query: "AMELIE", year: 2001, in: hits)?.id == 1)
        #expect(TitleMatch.best(query: "Tom & Jerry", year: nil, in: [hit(2, "Tom and Jerry")])?.id == 2)
    }

    @Test func aHitWithoutAnyNameNeverMatches() {
        let nameless = TMDBSearchHit(id: 5, mediaType: .movie, title: nil, originalTitle: nil, year: 2000)
        #expect(TitleMatch.best(query: "Heat", year: 2000, in: [nameless]) == nil)
        #expect(nameless.matchNames.isEmpty)
    }

    @Test func theCandidateExposesNumberYearAndBothNames() {
        let candidate = hit(42, "Titel", original: "Original", year: 1999)
        #expect(candidate.matchID == 42)
        #expect(candidate.matchYear == 1999)
        #expect(candidate.matchNames == ["Titel", "Original"])
    }
}
