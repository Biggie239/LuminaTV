import Testing
@testable import IPTVDesignSystem

/// B-597 — die Meta-Zeile beider Home-Bühnen.
///
/// Diese Tests sichern den Produktentscheid ab, dass iPhone/iPad und Apple TV **dieselben** drei
/// Angaben in derselben Reihenfolge zeigen: Bewertung, Jahr, Genre. Die Zeile hängt an drei
/// optionalen Feldern, von denen im echten Bestand regelmäßig eines fehlt — genau das ist der
/// Teil, der ohne Oberfläche prüfbar sein muss.
@Suite struct HeroMetaSegmentsTests {
    @Test func allThreeFieldsKeepTheAgreedOrder() {
        let segments = HeroMetaSegments.build(ratingText: "7,8", yearText: "2024", genreText: "Drama")

        #expect(segments.map(\.text) == ["★ 7,8", "2024", "Drama"])
        // Die Kennung ist zugleich die Position — die Ansicht setzt daran den Mittelpunkt-Trenner.
        #expect(segments.map(\.id) == [0, 1, 2])
    }

    /// Nur die Bewertung trägt die Akzentfarbe. Die Ansicht entscheidet die Farbe, der Bauer sagt
    /// ihr nur, welches Segment die Bewertung ist.
    @Test func onlyTheRatingIsMarkedAsSuch() {
        let segments = HeroMetaSegments.build(ratingText: "6,1", yearText: "1999", genreText: "Komödie")

        #expect(segments.filter(\.isRating).map(\.text) == ["★ 6,1"])
    }

    /// Fehlende und leere Felder entfallen geräuschlos — und die Positionen rücken auf, sonst
    /// setzte die Ansicht einen führenden Trennpunkt vor das erste sichtbare Segment.
    @Test(arguments: [
        (String?.none, String?.some("2024"), String?.some("Drama"), ["2024", "Drama"]),
        (String?.some("7,8"), String?.none, String?.some("Drama"), ["★ 7,8", "Drama"]),
        (String?.some("7,8"), String?.some("2024"), String?.none, ["★ 7,8", "2024"]),
        (String?.some(""), String?.some("2024"), String?.some(""), ["2024"])
    ])
    func missingFieldsCollapseWithoutGaps(
        rating: String?, year: String?, genre: String?, expected: [String]
    ) {
        let segments = HeroMetaSegments.build(ratingText: rating, yearText: year, genreText: genre)

        #expect(segments.map(\.text) == expected)
        #expect(segments.map(\.id) == Array(0..<expected.count))
    }

    /// Ohne jede Angabe bleibt die Zeile leer — die Ansicht rendert dann gar nichts, statt einen
    /// leeren Streifen zu hinterlassen, der die Bühnenhöhe verschöbe.
    @Test func nothingAtAllYieldsAnEmptyRow() {
        #expect(HeroMetaSegments.build(ratingText: nil, yearText: nil, genreText: nil).isEmpty)
    }

    /// Die VoiceOver-Ansage lässt das Sternchen weg: „Stern 7,8" ist keine Aussage.
    @Test func theSpokenPhraseNamesTheRatingInsteadOfDrawingIt() {
        let phrase = HeroMetaSegments.accessibilityPhrase(
            ratingText: "7,8", yearText: "2024", genreText: "Drama"
        )

        #expect(!phrase.contains("★"))
        #expect(phrase.contains("7,8"))
        #expect(phrase.hasSuffix("2024, Drama"))
    }

    @Test func theSpokenPhraseIsEmptyWhenNothingIsKnown() {
        #expect(HeroMetaSegments.accessibilityPhrase(ratingText: nil, yearText: nil, genreText: nil).isEmpty)
    }
}

// B-800 — Das Genre bei Accessibility-Textgrößen.
//
// **Warum das eine eigene Prüfung braucht.** Die Bühnen haben eine feste Höhe; läuft die Meta-Zeile
// bei großer Schrift auf zwei Zeilen, drückt sie den Inhaltsblock auseinander. Vorher trug jede
// Bühne diesen Dreisatz an ihrer eigenen Aufrufstelle, und die neu gebaute Coverflow-Bühne vergaß
// ihn prompt. Seitdem liegt die Regel an einer Stelle — und hier steht, dass
// sie die Ansage nicht mitkürzt.
@Suite struct HeroMetaSegmentsAccessibilitySizeTests {
    private let rating = "7,8"
    private let year = "2026"
    private let genre = "Thriller"

    @Test func normalSizesShowAllThreeSegments() {
        let segments = HeroMetaSegments.build(
            ratingText: rating, yearText: year, genreText: genre
        )
        #expect(segments.map(\.text) == ["★ 7,8", "2026", "Thriller"])
    }

    @Test func accessibilitySizesDropTheGenreFromTheVisibleRow() {
        let segments = HeroMetaSegments.build(
            ratingText: rating, yearText: year, genreText: genre, isAccessibilitySize: true
        )
        #expect(segments.map(\.text) == ["★ 7,8", "2026"])
        #expect(!segments.contains { $0.text.contains(genre) })
    }

    @Test func theSpokenPhraseKeepsTheGenreAtEverySize() {
        // Der Platz auf dem Bildschirm ist knapp, die Ansage ist es nicht: VoiceOver nennt das
        // Genre weiterhin, auch wenn es sichtbar entfallen ist.
        let phrase = HeroMetaSegments.accessibilityPhrase(
            ratingText: rating, yearText: year, genreText: genre
        )
        #expect(phrase.contains(genre))
        #expect(phrase.contains(year))
    }

    @Test func droppingTheGenreKeepsTheSegmentNumberingIntact() {
        // Die Ansicht setzt den Trennpunkt vor jedem Segment ab dem zweiten und zählt dafür nicht
        // selbst — eine Lücke in der Nummerierung ergäbe einen führenden Punkt.
        let segments = HeroMetaSegments.build(
            ratingText: rating, yearText: year, genreText: genre, isAccessibilitySize: true
        )
        #expect(segments.map(\.id) == Array(0..<segments.count))
    }

    @Test func normalSizeRemainsTheDefault() {
        // Wer den Schalter vergisst, bekommt die volle Zeile — nicht versehentlich die gekürzte.
        let implicit = HeroMetaSegments.build(ratingText: rating, yearText: year, genreText: genre)
        #expect(implicit.count == 3)
    }
}
