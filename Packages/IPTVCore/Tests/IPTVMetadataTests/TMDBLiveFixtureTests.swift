import Foundation
import Testing
import IPTVModels
@testable import IPTVMetadata

/// Echte TMDB-Antworten aus dem Spike 2026-11-20 (Plan 10.1),
/// gekürzt auf die gelesenen Teile (Übersetzungen de/en/fr, 14 Darsteller, Freigaben DE/US/FR).
/// Sie belegen, dass der Client die **reale** Form dekodiert — die übrigen Fixtures sind
/// nachgebaut.
///
/// Die Antworten gehören nicht zum veröffentlichten Quelltext. Übersprungen wird deshalb nur, wenn dessen
/// Marke vorliegt; fehlen die Dateien ohne sie, schlagen die Tests weiter fehl.
@Suite(.enabled(if: !PublicSourceRelease.isCurrent, "Echte TMDB-Antworten sind nicht Teil des veröffentlichten Quelltexts"))
struct TMDBLiveFixtureTests {
    private func client(_ router: TMDBRoutedTransport, language: MetadataContentLanguage = .german) -> TMDBClient {
        TMDBClient(apiKey: tmdbTestKey, transport: router.transport, language: language)
    }

    @Test func theRealMovieDetailCarriesEverythingInOneResponse() async throws {
        let router = TMDBRoutedTransport()
        router.respond("/3/movie/603", data: try tmdbFixture("tmdb2-live-movie-603-full-de"))
        let full = try await client(router).fullDetails(id: 603, mediaType: .movie)

        #expect(router.count(prefix: "/3/movie/603") == 1)
        #expect(full.details.hasFullDetails)
        #expect(full.details.imdbID == "tt0133093")
        #expect(full.details.matchedTitle == "Matrix")
        #expect(full.details.matchedOriginalTitle == "The Matrix")
        #expect(full.details.year == 1999)
        #expect(full.details.plotDeu?.hasPrefix("Der Hacker Neo") == true)
        #expect(full.details.plotEng?.isEmpty == false)
        #expect(full.details.voteCount == 29306)
        #expect(full.details.rating == "8.3")
        #expect(full.details.posterURL?.hasPrefix("https://image.tmdb.org/t/p/w500/") == true)
        #expect(full.details.backdropURL?.hasPrefix("https://image.tmdb.org/t/p/w1280/") == true)
        #expect(full.rich.ageRating == "16")
        #expect(full.rich.ageRatingRegion == "DE")
        #expect(full.rich.runtimeMinutes == 136)
        #expect(full.rich.cast.count == 12)
        #expect(full.rich.director != nil)
    }

    @Test func theRealSeriesDetailFallsBackOnNothingItDoesNotNeed() async throws {
        let router = TMDBRoutedTransport()
        router.respond("/3/tv/1396", data: try tmdbFixture("tmdb2-live-tv-1396-full-de"))
        let full = try await client(router).fullDetails(id: 1396, mediaType: .tv)

        #expect(full.details.imdbID == "tt0903747")
        #expect(full.details.plotDeu?.isEmpty == false)
        #expect(full.details.plotEng?.isEmpty == false)
        #expect(full.rich.ageRating == "16")
        #expect(full.rich.ageRatingRegion == "DE")
        // Breaking Bad führt `episode_run_time: []` — keine Laufzeit statt einer erfundenen.
        #expect(full.rich.runtimeMinutes == nil)
    }

    @Test func theRealLeanDetailIsAPartialRow() async throws {
        let router = TMDBRoutedTransport()
        router.respond("/3/movie/603", data: try tmdbFixture("tmdb2-live-movie-603-lean-de"))
        let details = try await client(router).details(id: 603, mediaType: .movie)

        #expect(!details.hasFullDetails)
        #expect(details.plotDeu?.isEmpty == false)
        #expect(details.plotEng == nil)
        #expect(details.posterURL != nil)
    }

    /// Die reale Suche nach „Matrix" liefert zwei titelgleiche Werke (603 von 1999 und 411948 von
    /// 1971). Ohne Jahr ist das nach der Matcher-Regel mehrdeutig, mit Jahr eindeutig.
    @Test func theRealSearchIsAmbiguousWithoutAYearAndClearWithOne() async throws {
        let router = TMDBRoutedTransport()
        router.respond("/3/search/movie", data: try tmdbFixture("tmdb2-live-search-movie-matrix-de"))
        let hits = try await client(router).search(title: "Matrix", mediaType: .movie, year: nil)

        #expect(hits.count == 20)
        #expect(TitleMatch.best(query: "Matrix", year: nil, in: hits) == nil)
        #expect(TitleMatch.best(query: "Matrix", year: 1999, in: hits)?.id == 603)
        #expect(TitleMatch.best(query: "The Matrix", year: nil, in: hits)?.id == 603)
    }

    @Test func theRealSeasonCarriesTitlesTextsAndStills() async throws {
        let router = TMDBRoutedTransport()
        router.respond("/3/tv/1396/season/1", data: try tmdbFixture("tmdb2-live-season-1396-1-de"))
        let episodes = try await client(router).season(tvID: 1396, season: 1)

        #expect(episodes.count == 7)
        #expect(episodes.first?.title == "Der Einstieg")
        #expect(episodes.allSatisfy { $0.stillURL?.hasPrefix("https://image.tmdb.org/t/p/w300/") == true })
    }

    @Test func theRealErrorsMapToTheirCases() async throws {
        let router = TMDBRoutedTransport()
        router.respond("/3/movie/1", status: 401, data: try tmdbFixture("tmdb2-live-invalid-key"))
        router.respond("/3/movie/2", status: 404, data: try tmdbFixture("tmdb2-live-movie-notfound"))

        await #expect(throws: TMDBError.unauthorized) { try await client(router).details(id: 1, mediaType: .movie) }
        await #expect(throws: TMDBError.notFound) { try await client(router).details(id: 2, mediaType: .movie) }
    }
}
