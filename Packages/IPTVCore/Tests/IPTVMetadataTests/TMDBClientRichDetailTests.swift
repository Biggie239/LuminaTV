import Foundation
import Testing
import IPTVModels
@testable import IPTVMetadata

/// Anhänge des Detailabrufs, Suche und Staffel (B-902, Plan 11): IMDb-Nummer, Altersfreigabe, Besetzung, Treffer, Folgen.
@Suite struct TMDBClientRichDetailTests {
    private func client(
        _ router: TMDBRoutedTransport, language: MetadataContentLanguage = .german
    ) -> TMDBClient {
        TMDBClient(apiKey: tmdbTestKey, transport: router.transport, language: language)
    }

    private func full(
        _ data: Data, mediaType: TitleMediaType = .movie, language: MetadataContentLanguage = .german
    ) async throws -> TMDBFullDetail {
        let router = TMDBRoutedTransport()
        router.respond("/3/", data: data)
        return try await client(router, language: language).fullDetails(id: 603, mediaType: mediaType)
    }

    // MARK: - IMDb-Nummer

    @Test func aMovieTakesTheIMDbIDDirectly() async throws {
        let data = try tmdbFixtureObject("tmdb2-movie-full") { $0.removeValue(forKey: "external_ids") }
        #expect(try await full(data).details.imdbID == "tt0133093")
    }

    @Test func aSeriesTakesTheIMDbIDFromExternalIDs() async throws {
        let result = try await full(try tmdbFixture("tmdb2-tv-full"), mediaType: .tv)
        #expect(result.details.imdbID == "tt0903747")
    }

    @Test func externalIDsWinOverTheDirectField() async throws {
        let data = try tmdbFixtureObject("tmdb2-movie-full") {
            $0["imdb_id"] = "tt0000001"
            $0["external_ids"] = ["imdb_id": "tt0000002"]
        }
        #expect(try await full(data).details.imdbID == "tt0000002")
    }

    /// Eine leere oder ungültige Nummer in `external_ids` verdrängt die gültige am Film nicht.
    @Test func anEmptyExternalIDFallsBackToTheDirectField() async throws {
        let data = try tmdbFixtureObject("tmdb2-movie-full") {
            $0["imdb_id"] = "tt0000001"
            $0["external_ids"] = ["imdb_id": ""]
        }
        #expect(try await full(data).details.imdbID == "tt0000001")
    }

    @Test(arguments: ["", "tt", "123", "ttabc", "tt12x4", "nm0000206", "TT0133093", "tt-1", "tt 123", "tt１２３"])
    func anInvalidIMDbIDIsNil(_ raw: String) async throws {
        let data = try tmdbFixtureObject("tmdb2-movie-full") {
            $0["external_ids"] = ["imdb_id": raw]
            $0.removeValue(forKey: "imdb_id")
        }
        #expect(try await full(data).details.imdbID == nil)
    }

    @Test func aMissingIMDbIDIsNil() async throws {
        let data = try tmdbFixtureObject("tmdb2-movie-full") {
            $0["external_ids"] = ["imdb_id": NSNull()]
            $0.removeValue(forKey: "imdb_id")
        }
        #expect(try await full(data).details.imdbID == nil)
    }

    // MARK: - Altersfreigabe

    @Test func aMovieShowsTheGermanCertificationAndSkipsEmptyOnes() async throws {
        let rich = try await full(try tmdbFixture("tmdb2-movie-full")).rich
        #expect(rich.ageRating == "16")
        #expect(rich.ageRatingRegion == "DE")
    }

    @Test func aMovieNeverFallsBackToTheUSCertification() async throws {
        let rich = try await full(try tmdbFixture("tmdb2-movie-no-de-cert")).rich
        #expect(rich.ageRating == nil)
        #expect(rich.ageRatingRegion == nil)
    }

    @Test func aMovieWithOnlyEmptyGermanCertificationsHasNone() async throws {
        let data = try tmdbFixtureObject("tmdb2-movie-full") {
            $0["release_dates"] = ["results": [
                ["iso_3166_1": "DE", "release_dates": [["certification": ""], ["certification": "  "]]]
            ]]
        }
        #expect(try await full(data).rich.ageRating == nil)
    }

    @Test func aSeriesPrefersTheGermanRating() async throws {
        let rich = try await full(try tmdbFixture("tmdb2-tv-full"), mediaType: .tv).rich
        #expect(rich.ageRating == "16")
        #expect(rich.ageRatingRegion == "DE")
    }

    /// Eine US-Einstufung ist keine FSK — die Region muss das sagen, damit die Anzeige nicht „FSK TV-MA" schreibt.
    @Test func aSeriesFallsBackToUSAndSaysSo() async throws {
        let data = try tmdbFixtureObject("tmdb2-tv-full") {
            $0["content_ratings"] = ["results": [["iso_3166_1": "US", "rating": "TV-MA"]]]
        }
        let rich = try await full(data, mediaType: .tv).rich
        #expect(rich.ageRating == "TV-MA")
        #expect(rich.ageRatingRegion == "US")
    }

    @Test func aSeriesWithoutAnyRatingHasNoRegionEither() async throws {
        let data = try tmdbFixtureObject("tmdb2-tv-full") {
            $0["content_ratings"] = ["results": [["iso_3166_1": "FR", "rating": "-12"]]]
        }
        let rich = try await full(data, mediaType: .tv).rich
        #expect(rich.ageRating == nil)
        #expect(rich.ageRatingRegion == nil)
    }

    // MARK: - Besetzung, Regie, Drehbuch, Laufzeit

    @Test func theCastIsCappedAtTwelveInTMDBOrder() async throws {
        let rich = try await full(try tmdbFixture("tmdb2-movie-full")).rich

        #expect(rich.cast.count == 12)
        #expect(rich.cast.first == CastMember(
            name: "Cast 1", character: "Neo", profileURL: "https://image.tmdb.org/t/p/w185/neo.jpg"
        ))
        #expect(rich.cast.last?.name == "Cast 12")
        #expect(rich.cast[1].profileURL == nil)
        #expect(rich.cast[2].character == nil, "Eine leere Rolle ist keine Rolle.")
    }

    @Test func castWithoutANameIsSkipped() async throws {
        let data = try tmdbFixtureObject("tmdb2-movie-full") {
            $0["credits"] = ["cast": [
                ["name": "", "character": "X"], ["name": "Echt", "character": "Y", "profile_path": "/e.jpg"]
            ], "crew": []]
        }
        #expect(try await full(data).rich.cast.map(\.name) == ["Echt"])
    }

    @Test func theDirectorIsTheFirstOne() async throws {
        #expect(try await full(try tmdbFixture("tmdb2-movie-full")).rich.director == "Lana Wachowski")
    }

    @Test func writersAreDeduplicatedAndLimitedToWriterAndScreenplay() async throws {
        let rich = try await full(try tmdbFixture("tmdb2-movie-full")).rich
        #expect(rich.writers == ["Writer A", "Screen B"])
    }

    @Test func aMovieWithoutCreditsHasNoCastDirectorOrWriters() async throws {
        let result = try await full(try tmdbFixture("tmdb2-movie-no-cert"))
        #expect(result.rich.cast.isEmpty)
        #expect(result.rich.director == nil)
        #expect(result.rich.writers.isEmpty)
        #expect(result.details.rating == "6.7")
    }

    @Test func aRuntimeOfZeroIsUnknown() async throws {
        #expect(try await full(try tmdbFixture("tmdb2-movie-no-cert")).rich.runtimeMinutes == nil)
    }

    @Test func aSeriesTakesTheFirstEpisodeRuntime() async throws {
        #expect(try await full(try tmdbFixture("tmdb2-tv-full"), mediaType: .tv).rich.runtimeMinutes == 47)
    }

    @Test func anEmptyEpisodeRuntimeListIsUnknown() async throws {
        let data = try tmdbFixtureObject("tmdb2-tv-full") { $0["episode_run_time"] = [Int]() }
        #expect(try await full(data, mediaType: .tv).rich.runtimeMinutes == nil)
    }

    /// Ein kaputter Anhang ist ein Fehler, kein leeres Feld — sonst gälte eine Zeile ohne
    /// Übersetzungen als „vollständig" und der Neuabruf bliebe bis zum Ablauf aus.
    @Test(arguments: [
        ("translations", #""kaputt""#), ("translations", "17"), ("credits", #""kaputt""#), ("credits", "[1,2]"),
        ("external_ids", #""kaputt""#), ("release_dates", "5"), ("runtime", #""abc""#)
    ])
    func aBrokenAppendageFailsTheFullFetch(_ key: String, _ jsonValue: String) async throws {
        let value = try JSONSerialization.jsonObject(with: Data(jsonValue.utf8), options: .fragmentsAllowed)
        let data = try tmdbFixtureObject("tmdb2-movie-full") { $0[key] = value }
        let router = TMDBRoutedTransport()
        router.respond("/3/", data: data)
        await #expect(throws: TMDBError.badResponse) {
            try await client(router).fullDetails(id: 603, mediaType: .movie)
        }
    }

    @Test(arguments: ["translations", "credits", "external_ids", "release_dates", "runtime"])
    func aNullOrMissingAppendageIsFine(_ key: String) async throws {
        let withNull = try tmdbFixtureObject("tmdb2-movie-full") { $0[key] = NSNull() }
        let without = try tmdbFixtureObject("tmdb2-movie-full") { $0.removeValue(forKey: key) }
        #expect(try await full(withNull).details.tmdbID == 603)
        #expect(try await full(without).details.tmdbID == 603)
    }

    @Test func nullTranslationsFallBackToTheBaseTextOfTheRequestLanguage() async throws {
        let data = try tmdbFixtureObject("tmdb2-movie-full") { $0["translations"] = NSNull() }
        let details = try await full(data, language: .german).details
        #expect(details.plotDeu == "Basistext in der Abrufsprache.")
        #expect(details.plotEng == nil)
    }

    // MARK: - Suche

    @Test func searchDecodesHitsInTMDBOrder() async throws {
        let router = TMDBRoutedTransport()
        router.respond("/3/search/movie", data: try tmdbFixture("tmdb2-search-movie"))
        let hits = try await client(router).search(title: "The Matrix", mediaType: .movie, year: nil)

        #expect(hits.map(\.id) == [603, 999_999])
        let first = try #require(hits.first)
        #expect(first.title == "The Matrix")
        #expect(first.year == 1999)
        #expect(first.mediaType == .movie)
        #expect(first.posterURL == "https://image.tmdb.org/t/p/w500/matrix-poster.jpg")
        #expect(first.backdropURL == "https://image.tmdb.org/t/p/w1280/matrix-backdrop.jpg")
        #expect(first.overview == "Ein Hacker entdeckt, dass die Realität eine Simulation ist.")
        #expect(first.rating == "8.2")
    }

    @Test func aSearchWithoutResultsIsAnEmptyList() async throws {
        let router = TMDBRoutedTransport()
        router.respond("/3/search/", json: #"{"page":1,"results":[],"total_results":0}"#)
        #expect(try await client(router).search(title: "Nichts", mediaType: .tv, year: nil).isEmpty)
    }

    @Test func aSeriesHitTakesFirstAirDate() async throws {
        let router = TMDBRoutedTransport()
        router.respond("/3/search/tv", json: """
        {"results":[{"id":1396,"name":"Breaking Bad","original_name":"Breaking Bad","first_air_date":"2008-01-20"}]}
        """)
        let hit = try #require(try await client(router).search(title: "Breaking Bad", mediaType: .tv, year: nil).first)
        #expect(hit.year == 2008)
        #expect(hit.mediaType == .tv)
        #expect(hit.originalTitle == "Breaking Bad")
    }

    @Test(arguments: [("", nil), ("abc", nil), ("1799-01-01", nil), ("199", nil), ("1999", 1999), ("2019-05-01", 2019)])
    func aReleaseDateGivesAYearOnlyWhenItLooksLikeOne(_ raw: String, _ expected: Int?) async throws {
        let router = TMDBRoutedTransport()
        router.respond("/3/search/movie", json: #"{"results":[{"id":1,"title":"X","release_date":"\#(raw)"}]}"#)
        let hit = try #require(try await client(router).search(title: "X", mediaType: .movie, year: nil).first)
        #expect(hit.year == expected)
    }

    // MARK: - Staffel

    @Test func aSeasonDecodesEpisodesWithStillImages() async throws {
        let router = TMDBRoutedTransport()
        router.respond("/3/tv/1396/season/1", data: try tmdbFixture("tmdb2-season"))
        let episodes = try await client(router).season(tvID: 1396, season: 1)

        #expect(episodes.map(\.episodeNumber) == [1, 2, 3], "Die Folge ohne Nummer fällt weg.")
        #expect(episodes.allSatisfy { $0.seasonNumber == 1 })

        let first = episodes[0]
        #expect(first.title == "Pilot")
        #expect(first.plot == "Walter White erhält eine Diagnose.")
        #expect(first.stillURL == "https://image.tmdb.org/t/p/w300/ep1-still.jpg")

        #expect(episodes[1].plot == nil, "Eine leere Beschreibung ist keine.")
        #expect(episodes[1].stillURL == nil)
        #expect(episodes[1].title == "Katzensack")
        #expect(episodes[2].stillURL == nil, "Ein fremder Host wird nie zur Bildadresse.")
    }

    @Test func aSeasonTheResponseDoesNotMatchGivesNothing() async throws {
        let router = TMDBRoutedTransport()
        router.respond("/3/tv/1396/season/2", data: try tmdbFixture("tmdb2-season"))
        #expect(try await client(router).season(tvID: 1396, season: 2).isEmpty)
    }

    @Test func anUnknownSeasonIsNotFound() async throws {
        let router = TMDBRoutedTransport()
        router.respond("/3/tv/1396/season/9", status: 404, json: #"{"status_code":34,"success":false}"#)
        await #expect(throws: TMDBError.notFound) { try await client(router).season(tvID: 1396, season: 9) }
    }

    @Test func aSeasonWithoutEpisodesIsEmptyNotAnError() async throws {
        let router = TMDBRoutedTransport()
        router.respond("/3/tv/5/season/0", json: #"{"season_number":0,"episodes":[]}"#)
        #expect(try await client(router).season(tvID: 5, season: 0).isEmpty)
    }

    /// Ein Fehler-Envelope an der Stelle eines Anhangs ist kein leerer Anhang.
    @Test(arguments: ["translations", "credits", "external_ids", "release_dates"])
    func anErrorEnvelopeInPlaceOfAnAppendageIsABadResponse(_ key: String) async throws {
        let data = try tmdbFixtureObject("tmdb2-movie-full") {
            $0[key] = ["success": false, "status_code": 34, "status_message": "not found"]
        }
        let router = TMDBRoutedTransport()
        router.respond("/3/movie/603", data: data)
        let client = TMDBClient(apiKey: tmdbTestKey, transport: router.transport, language: .german)
        await #expect(throws: TMDBError.badResponse) { try await client.fullDetails(id: 603, mediaType: .movie) }
    }
}
