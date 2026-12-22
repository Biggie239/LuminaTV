import Foundation
import Testing
import IPTVMetadata
@testable import IPTVDesignSystem
@testable import IPTVPlayer_iOS

/// B-909 PR 3 (Plan 7.1, 7.2, 17 Punkt 9 und 10): Die Wertungsreihe als reine Funktion — Reihenfolge, Logos,
/// Ansagen, Tomate und Klecks, Wegfall der TMDB-Kapsel, die unveränderte heutige Kapsel und der Wort-Rückfall
/// bei fehlendem Logo-Asset. Die Ansagen kommen aus dem App-Katalog in fester Sprache (nicht der Simulator-Locale).
@Suite("Wertungsreihe — Zusammensetzer (B-909 PR 3)")
struct DetailRatingComposerHostedTests {
    private let all = ExternalRatings(
        imdb: .init(value: 7.8, votes: 1_200_000), rottenTomatoes: 93, metacritic: 74, letterboxd: 3.8
    )

    private func chips(
        base: DetailRatingComposer.Base? = .init(value: "7.6", origin: .tmdb), external: ExternalRatings?,
        language: String = "de"
    ) throws -> [RatingChip] {
        let path = try #require(Bundle.main.path(forResource: language, ofType: "lproj"))
        let bundle = try #require(Bundle(path: path))
        return DetailRatingComposer.chips(
            base: base, external: external, locale: Locale(identifier: language), bundle: bundle
        )
    }

    /// Leerraum vereinheitlichen (geschütztes und schmales Leerzeichen der Zahlenformate).
    private func plain(_ text: String?) -> String? {
        text?.replacingOccurrences(of: "\u{00A0}", with: " ").replacingOccurrences(of: "\u{202F}", with: " ")
    }

    // MARK: - Reihenfolge und Wegfall

    @Test func withAnImdbRatingTheOrderIsImdbTomatoesMetacriticLetterboxdAndTheTodayCapsuleIsGone() throws {
        let result = try chips(external: all)
        #expect(result.map(\.id) == ["imdb", "rottenTomatoes", "metacritic", "letterboxd"])
        #expect(!result.contains { $0.id == "rating" }, "TMDB entfällt, sobald IMDb gezeigt wird (F3)")
    }

    @Test func withoutAnImdbRatingTheTmdbCapsuleStaysFirstWithTheTmdbLogo() throws {
        let external = ExternalRatings(rottenTomatoes: 93, metacritic: 74)
        let result = try chips(external: external)
        #expect(result.map(\.id) == ["rating", "rottenTomatoes", "metacritic"])
        #expect(result[0].logo == DetailRatingComposer.Logo.tmdb)
        #expect(result[0].source == "TMDB")
        #expect(result[0].value == "7,6")
        #expect(result[0].spoken == nil, "Ansage über den bestehenden Schlüssel: Bewertung TMDB 7,6")
    }

    @Test func aProviderRatingNextToOtherCapsulesKeepsTheStarAndHasNoSource() throws {
        let result = try chips(base: .init(value: "6.1", origin: .provider), external: ExternalRatings(metacritic: 74))
        #expect(result.map(\.id) == ["rating", "metacritic"])
        #expect(result[0].logo == nil && result[0].source == nil && result[0].spoken == nil)
    }

    @Test func withoutExternalRatingsExactlyTheTodayCapsuleRemainsUnchanged() throws {
        let expected = [RatingChip(id: "rating", value: "7.6", source: nil, logo: nil, spoken: nil)]
        #expect(try chips(external: nil) == expected)
        #expect(try chips(external: ExternalRatings()) == expected, "leere Fremdwertungen: wie ohne")
        #expect(try chips(base: .init(value: "7.6", origin: .provider), external: nil) == expected)
        #expect(try chips(base: nil, external: nil).isEmpty)
    }

    @Test func externalRatingsAloneStandWithoutATodayCapsule() throws {
        #expect(try chips(base: nil, external: ExternalRatings(imdb: .init(value: 8.1))).map(\.id) == ["imdb"])
    }

    @Test func aSeriesWithoutLetterboxdShowsAtMostThreeCapsules() throws {
        let show = ExternalRatings(imdb: .init(value: 9.5, votes: 2_700_000), rottenTomatoes: 96, metacritic: 87)
        #expect(try chips(external: show).map(\.id) == ["imdb", "rottenTomatoes", "metacritic"])
    }

    // MARK: - Tomate und Klecks

    @Test(arguments: [(59, "RatingLogoRTRotten"), (60, "RatingLogoRTFresh"), (1, "RatingLogoRTRotten"), (100, "RatingLogoRTFresh")])
    func theTomatoAppearsFromSixtyPercentAndTheSplatBelow(percent: Int, expected: String) throws {
        #expect(DetailRatingComposer.tomatoLogo(for: percent) == expected)
        let tomato = try #require(chips(external: ExternalRatings(rottenTomatoes: percent)).first { $0.id == "rottenTomatoes" })
        #expect(tomato.logo == expected)
    }

    // MARK: - Werte

    @Test func germanValuesUseTheDeviceLanguage() throws {
        let result = try chips(external: all)
        #expect(result[0].value == "7,8", "IMDb ohne Stimmenzahl (B-958)")
        #expect(plain(result[1].value) == "93 %")
        #expect(result[2].value == "74")
        #expect(result[3].value == "3,8")
        #expect(result.compactMap(\.logo) == ["RatingLogoIMDb", "RatingLogoRTFresh", "RatingLogoMetacritic", "RatingLogoLetterboxd"])
    }

    @Test func englishValuesUseTheDeviceLanguage() throws {
        let result = try chips(external: all, language: "en")
        #expect(result[0].value == "7.8")
        #expect(plain(result[1].value) == "93%")
        #expect(result[3].value == "3.8")
    }

    @Test func imdbWithoutVotesShowsOnlyTheScore() throws {
        let result = try chips(external: ExternalRatings(imdb: .init(value: 7.0)))
        #expect(result[0].value == "7,0")
        #expect(result[0].spoken == "Bewertung IMDb 7,0 von 10")
    }

    // MARK: - Ansagen

    @Test func germanAnnouncementsFollowThePlan() throws {
        let result = try chips(external: all)
        #expect(plain(result[0].spoken) == "Bewertung IMDb 7,8 von 10")
        #expect(plain(result[1].spoken) == "Bewertung Rotten Tomatoes 93 Prozent")
        #expect(plain(result[2].spoken) == "Bewertung Metacritic 74 von 100")
        #expect(plain(result[3].spoken) == "Bewertung Letterboxd 3,8 von 5")
    }

    @Test func englishAnnouncementsAreTranslated() throws {
        let result = try chips(external: all, language: "en")
        #expect(plain(result[0].spoken) == "IMDb rating 7.8 out of 10")
        #expect(plain(result[1].spoken) == "Rotten Tomatoes rating 93 percent")
        #expect(plain(result[2].spoken) == "Metacritic rating 74 out of 100")
        #expect(plain(result[3].spoken) == "Letterboxd rating 3.8 out of 5")
    }

    /// B-958: Die Zahl der Stimmen erscheint weder sichtbar noch in der Ansage, egal wie groß sie ist.
    @Test(arguments: [523, 3_400, 45_000, 2_700_000])
    func theVoteCountIsNeitherShownNorSpoken(votes: Int) throws {
        let result = try chips(external: ExternalRatings(imdb: .init(value: 7.8, votes: votes)))
        #expect(result[0].value == "7,8")
        #expect(plain(result[0].spoken) == "Bewertung IMDb 7,8 von 10")
    }

    // MARK: - Logos und Wort-Rückfall

    @Test(arguments: ["RatingLogoIMDb", "RatingLogoRTFresh", "RatingLogoRTRotten", "RatingLogoMetacritic", "RatingLogoLetterboxd", "TMDBLogo"])
    func everyLogoAssetResolvesInTheAppBundle(name: String) {
        #expect(RatingLogo.isAvailable(name), "\(name) fehlt im App-Katalog")
        #expect(RatingCapsule.presentation(logo: name, source: "X") == .logo(name))
    }

    @Test func aMissingAssetFallsBackToTheNameOfTheService() {
        #expect(RatingLogo.isAvailable("RatingLogoDoesNotExist") == false)
        #expect(RatingCapsule.presentation(logo: "RatingLogoDoesNotExist", source: "IMDb") == .starAndWord("IMDb"))
        // Ohne Logo bleibt es beim bisherigen Aussehen.
        #expect(RatingCapsule.presentation(logo: nil, source: nil) == .starAndWord(nil))
        #expect(RatingCapsule.presentation(logo: nil, source: "TMDB") == .starAndWord("TMDB"))
        // Auch ein Asset, das nur dem Namen nach vorhanden ist, entscheidet nicht — die Auflösung zählt.
        #expect(RatingCapsule.presentation(logo: "RatingLogoIMDb", source: "IMDb", isAvailable: { _ in false }) == .starAndWord("IMDb"))
    }
}

/// B-909 PR 5: Die Wertungsliste, die der Apple TV an seine Reihe reicht (`DetailRatingComposer.ratings`), ist
/// auf allen Plattformen **dieselbe Abbildung** der Kapselliste — Logo, Quelle und Ansage gehen unverändert
/// durch, und ohne Fremdwertungen bleibt es exakt die eine Kapsel von heute. (Die Reihe selbst wohnt nur auf dem
/// Apple TV; ihre Darstellung prüfen die Rechnungen im Paket und der Prüfstand dort.)
@Suite("Wertungsliste für den Apple TV (B-909 PR 5)")
struct DetailRatingsTVMappingHostedTests {
    private let all = ExternalRatings(
        imdb: .init(value: 7.8, votes: 1_200_000), rottenTomatoes: 93, metacritic: 74, letterboxd: 3.8
    )

    @Test func everyChipFieldReachesTheRatingUnchanged() {
        let chips = DetailRatingComposer.chips(ratingText: "7.6", origin: .tmdb, external: all)
        let ratings = DetailRatingComposer.ratings(ratingText: "7.6", origin: .tmdb, external: all)
        #expect(ratings.count == chips.count)
        for (chip, rating) in zip(chips, ratings) {
            #expect(rating == DetailRating(id: chip.id, value: chip.value, source: chip.source, logo: chip.logo, spoken: chip.spoken))
        }
        #expect(ratings.map(\.id) == ["imdb", "rottenTomatoes", "metacritic", "letterboxd"])
    }

    @Test func withoutExternalRatingsTheListIsExactlyTheTodayCapsule() {
        let expected = [DetailRating(id: "rating", value: "7.6")]
        #expect(DetailRatingComposer.ratings(ratingText: "7.6", origin: .tmdb, external: nil) == expected)
        #expect(DetailRatingComposer.ratings(ratingText: "7.6", origin: .provider, external: ExternalRatings()) == expected)
        #expect(DetailRatingComposer.ratings(ratingText: nil, origin: nil, external: nil).isEmpty)
        #expect(DetailRatingComposer.ratings(ratingText: "", origin: .tmdb, external: nil).isEmpty)
    }

    @Test func theTvDisplayKeepsEveryComposedValueAndLocalisesOnlyTheStarCapsule() {
        let german = Locale(identifier: "de_DE")
        let ratings = DetailRatingComposer.ratings(ratingText: "7.6", origin: .tmdb, external: all)
        // Fremdwertungen und die TMDB-Kapsel mit Logo stehen fertig formatiert da und bleiben so.
        for rating in ratings {
            #expect(rating.displayValue(locale: german) == rating.value, "\(rating.id): „\(rating.value)“")
        }
        // Die Stern-Kapsel von heute folgt der Gerätesprache.
        let lone = DetailRatingComposer.ratings(ratingText: "7.6", origin: .tmdb, external: nil)
        #expect(lone.map { $0.displayValue(locale: german) } == ["7,6"])
        // Die Metacritic-Zahl wird nie zur Dezimalzahl.
        let metacritic = DetailRatingComposer.ratings(
            ratingText: "7.6", origin: .tmdb, external: ExternalRatings(metacritic: 74)
        )
        #expect(metacritic.last?.displayValue(locale: german) == "74")
    }
}
