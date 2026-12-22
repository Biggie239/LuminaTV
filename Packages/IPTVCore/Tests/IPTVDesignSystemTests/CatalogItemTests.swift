import SwiftUI
import Testing
@testable import IPTVDesignSystem

@Suite struct CatalogItemTests {
    @Test func singleSeriesFilterRemainsVisibleWithoutFiltering() throws {
        let presentation = try #require(CatalogFilterPresentation.make(
            options: ["DE"], allLabel: "Alle", keepsSingleOptionVisible: true
        ))

        #expect(presentation.options == ["DE"])
        #expect(presentation.selection == "DE")
        #expect(presentation.isVisible)
        #expect(!presentation.appliesFilter)
    }

    @Test func singleHiddenFilterStillAppliesExistingSelection() throws {
        let presentation = try #require(CatalogFilterPresentation.make(
            options: ["DE"], allLabel: "Alle", keepsSingleOptionVisible: false
        ))

        #expect(!presentation.isVisible)
        #expect(presentation.appliesFilter)
    }

    @Test func multipleFiltersKeepAllChoiceAndApplyFiltering() throws {
        let presentation = try #require(CatalogFilterPresentation.make(
            options: ["DE", "EN"], allLabel: "Alle", keepsSingleOptionVisible: true
        ))

        #expect(presentation.options == ["Alle", "DE", "EN"])
        #expect(presentation.selection == "Alle")
        #expect(presentation.isVisible)
        #expect(presentation.appliesFilter)
    }

    /// B-481: `withPoster` setzt NUR Poster-URL + Artwork-Flag; alles andere (insbesondere der
    /// Fortschrittsbalken) bleibt erhalten. Genau das macht den gezielten Poster-Refresh der
    /// Home-Reihen verhaltensgleich zum früheren vollständigen Snapshot-Neuaufbau.
    @Test func withPosterSetsPosterAndPreservesEverythingElse() {
        let original = CatalogItem(
            title: "Testtitel", year: "2026", genre: "Drama", kind: .film,
            gradientTop: .red, gradientBottom: .black,
            watchProgress: 0.42, channelName: "Quelle X", airTime: "20:15",
            posterURLString: "logo.png", posterIsArtwork: false
        )

        let updated = original.withPoster("https://img.tmdb.org/poster.jpg")

        // Poster gesetzt und als echtes Artwork markiert.
        #expect(updated.posterURLString == "https://img.tmdb.org/poster.jpg")
        #expect(updated.posterIsArtwork == true)
        // Alles andere unverändert — v.a. der Fortschritt bleibt erhalten.
        #expect(updated.id == original.id)
        #expect(updated.title == original.title)
        #expect(updated.year == original.year)
        #expect(updated.genre == original.genre)
        #expect(updated.kind == original.kind)
        #expect(updated.watchProgress == 0.42)
        #expect(updated.channelName == "Quelle X")
        #expect(updated.airTime == "20:15")
    }

    /// Ein bereits als Artwork markiertes Item behält das Flag; nur die URL wechselt (Geschwister-
    /// Karten, die dasselbe Poster teilen, bekommen so denselben aktualisierten Wert).
    @Test func withPosterReplacesExistingArtworkURL() {
        let original = CatalogItem(
            title: "T", year: "", genre: "", kind: .series,
            gradientTop: .blue, gradientBottom: .black,
            posterURLString: "alt.jpg", posterIsArtwork: true
        )

        let updated = original.withPoster("neu.jpg")

        #expect(updated.posterURLString == "neu.jpg")
        #expect(updated.posterIsArtwork == true)
        #expect(updated.title == "T")
    }

    @Test func withBackdropSetsOnlyTheBackdropField() {
        let item = CatalogItem(
            title: "Testfilm", year: "2024", genre: "Action", kind: .film,
            gradientTop: .black, gradientBottom: .gray,
            posterURLString: "https://img/poster.jpg", posterIsArtwork: true
        )

        let updated = item.withBackdrop("https://img/backdrop.jpg")

        #expect(updated.backdropURLString == "https://img/backdrop.jpg")
        #expect(updated.posterURLString == "https://img/poster.jpg")
        #expect(updated.posterIsArtwork == true)
        #expect(updated.title == item.title)
        #expect(updated.id == item.id)
    }

    @Test func heroImagePrefersBackdropThenFallsBackToPoster() {
        let withoutBackdrop = CatalogItem(
            title: "Ohne", year: "2024", genre: "Action", kind: .film,
            gradientTop: .black, gradientBottom: .gray,
            posterURLString: "https://img/poster.jpg", posterIsArtwork: true
        )
        #expect(withoutBackdrop.heroImageURLString == "https://img/poster.jpg")

        let withBackdrop = withoutBackdrop.withBackdrop("https://img/backdrop.jpg")
        #expect(withBackdrop.heroImageURLString == "https://img/backdrop.jpg")

        let empty = CatalogItem(
            title: "Leer", year: "2024", genre: "Action", kind: .film,
            gradientTop: .black, gradientBottom: .gray
        )
        #expect(empty.heroImageURLString == nil)
    }

    @Test func heroImageWithUnavailableFilterFallsBackAndStopsAtNil() {
        let item = CatalogItem(
            title: "Rückfall", year: "2024", genre: "Action", kind: .film,
            gradientTop: .black, gradientBottom: .gray,
            posterURLString: "https://img/poster.jpg", posterIsArtwork: true
        ).withBackdrop("https://img/backdrop.jpg")
        #expect(item.heroImageURLString(isUnavailable: { _ in false }) == item.heroImageURLString)
        #expect(item.heroImageURLString(isUnavailable: { $0 == "https://img/backdrop.jpg" }) == "https://img/poster.jpg")
        #expect(item.heroImageURLString(isUnavailable: { _ in true }) == nil)
    }

    /// B-889-Rückfall: Fällt das gewählte Szenenbild aus, rückt das Anbieter-Querbild
    /// vor dem Plakat nach; fällt auch dieses aus, das Plakat; erst dann `nil`.
    @Test func heroImageFallsBackToTheProviderBackdropBeforeThePoster() {
        let item = CatalogItem(
            title: "T", year: "2024", genre: "Drama", kind: .film, gradientTop: .black, gradientBottom: .black,
            posterURLString: "https://img/c.jpg", backdropURLString: "https://enriched/a.jpg",
            providerBackdropURLString: "https://provider/b.jpg"
        )
        #expect(item.heroImageURLString(isUnavailable: { _ in false }) == "https://enriched/a.jpg")
        #expect(item.heroImageURLString(isUnavailable: { $0 == "https://enriched/a.jpg" }) == "https://provider/b.jpg")
        let dead: Set = ["https://enriched/a.jpg", "https://provider/b.jpg"]
        #expect(item.heroImageURLString(isUnavailable: { dead.contains($0) }) == "https://img/c.jpg")
        #expect(item.heroImageURLString(isUnavailable: { _ in true }) == nil)
        // Die Eigenschaft ohne Filter bleibt unverändert.
        #expect(item.heroImageURLString == "https://enriched/a.jpg")
        #expect(item.withProviderBackdrop("https://x/y.jpg").providerBackdropURLString == "https://x/y.jpg")
    }

    @Test func posterIsArtworkForDisplayCoversTMDBProviderLiveAndEmpty() {
        #expect(CatalogItem.posterIsArtworkForDisplay(resolvedPosterURL: "https://tmdb/poster.jpg", kind: .film))
        #expect(CatalogItem.posterIsArtworkForDisplay(resolvedPosterURL: "https://provider/poster.jpg", kind: .series))
        #expect(!CatalogItem.posterIsArtworkForDisplay(resolvedPosterURL: "https://logo.png", kind: .live))
        #expect(!CatalogItem.posterIsArtworkForDisplay(resolvedPosterURL: nil, kind: .film))
    }
}
