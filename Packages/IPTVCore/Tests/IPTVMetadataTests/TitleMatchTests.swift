import Testing
@testable import IPTVMetadata

/// Ein quellenneutraler Kandidat für den allgemeinen Matcher: Primärname plus weitere Namen
/// (bei TMDB der Originaltitel). Seit B-902 PR 8 gibt es keine quellenspezifische Fassung mehr.
private struct Hit: TitleMatchCandidate {
    let matchID: Int
    let matchYear: Int?
    let matchNames: [String]
}

private func hit(_ id: Int, _ name: String, year: Int? = nil, otherNames: [String] = []) -> Hit {
    Hit(matchID: id, matchYear: year, matchNames: [name] + otherNames)
}

@Suite("TitleMatch Faltung")
struct TitleMatchFoldTests {
    @Test func foldsCaseDiacriticsSharpSAmpersandAndPunctuation() {
        #expect(TitleMatch.folded("Straße") == "strasse")
        #expect(TitleMatch.folded("Amélie") == "amelie")
        #expect(TitleMatch.folded("Tom & Jerry") == "tom and jerry")
        #expect(TitleMatch.folded("Matrix : Génération!") == "matrix generation")
        #expect(TitleMatch.folded("  Mehrfach   Leerraum ") == "mehrfach leerraum")
    }

    @Test func keepsOtherScripts() {
        #expect(TitleMatch.folded("Матрица") == "матрица")
        #expect(TitleMatch.folded("黑客帝国") == "黑客帝国")
    }

    @Test func queryIsSanitizedBeforeFolding() {
        #expect(TitleMatch.normalizedQuery("DE - The Matrix (1999)") == "the matrix")
    }
}

@Suite("TitleMatch best()")
struct TitleMatchBestTests {
    @Test func primaryNameMatchesUniquely() {
        let hits = [hit(1, "Inception", year: 2010), hit(2, "Inception: The Cobol Job", year: 2010)]
        #expect(TitleMatch.best(query: "Inception", year: 2010, in: hits)?.matchID == 1)
    }

    @Test func fuzzyFirstHitIsNeverTaken() {
        let hits = [hit(1, "Matrix Reloaded", year: 2003), hit(2, "Matrix Revolutions", year: 2003)]
        #expect(TitleMatch.best(query: "Matrix", year: 2003, in: hits) == nil)
    }

    @Test func matchesOnlyThroughAnotherName() {
        // Der Katalog führt den deutschen Verleihtitel, der Primärname ist englisch.
        let hits = [hit(10, "Haunted Mansion", year: 2003, otherNames: ["Die Geistervilla", "The Haunted Mansion"])]
        #expect(TitleMatch.best(query: "DE - Die Geistervilla (2003)", year: 2003, in: hits)?.matchID == 10)
        #expect(TitleMatch.best(query: "The Haunted Mansion", year: nil, in: hits)?.matchID == 10)
    }

    @Test func sameIDWithDifferentNamesIsOrderIndependent() {
        let nonMatching = hit(7, "Unrelated", year: 2001)
        let matching = hit(7, "Unrelated", year: 2001, otherNames: ["Wanted"])
        #expect(TitleMatch.best(query: "Wanted", year: nil, in: [nonMatching, matching])?.matchID == 7)
        #expect(TitleMatch.best(query: "Wanted", year: nil, in: [matching, nonMatching])?.matchID == 7)
    }

    @Test func yearDecidesBetweenSameNamedTitles() {
        let hits = [hit(1, "Crash", year: 1996), hit(2, "Crash", year: 2004), hit(3, "Crash", year: 2008)]
        #expect(TitleMatch.best(query: "Crash (2004)", year: 2004, in: hits)?.matchID == 2)
    }

    @Test func tieWithoutYearIsNoMatch() {
        let hits = [hit(1, "Crawl", year: 2019), hit(2, "Crawl", year: 1986), hit(3, "Crawl", year: 2011)]
        #expect(TitleMatch.best(query: "Crawl", year: nil, in: hits) == nil)
    }

    @Test func tieWithinTheSameYearIsNoMatch() {
        let hits = [hit(1, "The Stranger", year: 2022), hit(2, "The Stranger", year: 2022)]
        #expect(TitleMatch.best(query: "The Stranger", year: 2022, in: hits) == nil)
    }

    @Test func tieBetweenAnotherNameAndPrimaryNameIsStillATie() {
        let hits = [
            hit(1, "Nacht", year: 2000),
            hit(2, "Night", year: 2000, otherNames: ["Nacht"]),
        ]
        #expect(TitleMatch.best(query: "Nacht", year: 2000, in: hits) == nil)
    }

    @Test func unknownYearFallsBackToTheSoleExactTitle() {
        // Der Anbieter nennt ein falsches Jahr; es gibt nur einen titelgleichen Treffer.
        let hits = [hit(1, "Inside Man", year: 2006)]
        #expect(TitleMatch.best(query: "Inside Man (2007)", year: 2007, in: hits)?.matchID == 1)
    }

    @Test func wrongYearWithSeveralExactTitlesIsNoMatch() {
        let hits = [hit(1, "Crash", year: 1996), hit(2, "Crash", year: 2004)]
        #expect(TitleMatch.best(query: "Crash", year: 2010, in: hits) == nil)
    }

    @Test func duplicateHitsDoNotCreateAFalseTie() {
        let hits = [hit(1, "Friends", year: 1994), hit(1, "Friends", year: 1994)]
        #expect(TitleMatch.best(query: "Friends", year: nil, in: hits)?.matchID == 1)
    }

    @Test func emptyQueryNeverMatches() {
        #expect(TitleMatch.best(query: "  ", year: nil, in: [hit(1, "")]) == nil)
        #expect(TitleMatch.best(query: "DE - (2020)", year: 2020, in: [hit(1, "")]) == nil)
    }
}
