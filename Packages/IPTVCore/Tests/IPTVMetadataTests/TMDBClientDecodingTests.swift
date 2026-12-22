import Foundation
import Testing
import IPTVModels
@testable import IPTVMetadata

/// Decoding des TMDB-Clients (B-902, Plan 11): Teil-Zeile, Vollabruf, Anhänge, Staffel.
@Suite struct TMDBClientDecodingTests {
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

    private func partial(
        _ data: Data, mediaType: TitleMediaType = .movie, language: MetadataContentLanguage = .german
    ) async throws -> TMDBTitleDetails {
        let router = TMDBRoutedTransport()
        router.respond("/3/", data: data)
        return try await client(router, language: language).details(id: 603, mediaType: mediaType)
    }

    // MARK: - Teil-Zeile (Kurzabruf)

    @Test func partialDetailsCarryWhatATileNeeds() async throws {
        let details = try await partial(try tmdbFixture("tmdb2-movie-partial"))

        #expect(details.tmdbID == 603)
        #expect(details.mediaType == .movie)
        #expect(details.hasFullDetails == false)
        #expect(details.posterURL == "https://image.tmdb.org/t/p/w500/matrix-poster.jpg")
        #expect(details.backdropURL == "https://image.tmdb.org/t/p/w1280/matrix-backdrop.jpg")
        #expect(details.year == 1999)
        #expect(details.genre == "Action, Science Fiction")
        #expect(details.rating == "8.2")
        #expect(details.matchedTitle == "The Matrix")
        #expect(details.artworkLanguage == "de-DE")
    }

    @Test func partialDetailsPutTheTextInTheColumnOfTheContentLanguage() async throws {
        let german = try await partial(try tmdbFixture("tmdb2-movie-partial"), language: .german)
        #expect(german.plotDeu == "Ein Hacker entdeckt, dass die Realität eine Simulation ist.")
        #expect(german.plotEng == nil)

        let english = try await partial(try tmdbFixture("tmdb2-movie-partial"), language: .english)
        #expect(english.plotEng == "Ein Hacker entdeckt, dass die Realität eine Simulation ist.")
        #expect(english.plotDeu == nil)
        #expect(english.artworkLanguage == "en-US")
    }

    @Test func anEmptyOverviewIsNoText() async throws {
        let data = try tmdbFixtureObject("tmdb2-movie-partial") { $0["overview"] = "   " }
        let details = try await partial(data)
        #expect(details.plotDeu == nil)
    }

    @Test func aRatingOfZeroIsNoRating() async throws {
        let data = try tmdbFixtureObject("tmdb2-movie-partial") { $0["vote_average"] = 0 }
        #expect(try await partial(data).rating == nil)
    }

    @Test func theRatingGoesThroughTheProviderFormat() async throws {
        let data = try tmdbFixtureObject("tmdb2-movie-partial") { $0["vote_average"] = 7.25; $0["vote_count"] = 321 }
        let details = try await partial(data)
        #expect(details.rating == ProviderRating.normalized("7.25"))
        #expect(details.rating == "7.3")
        #expect(details.voteCount == 321)
    }

    @Test func aSeriesTakesNameAndFirstAirDate() async throws {
        let details = try await partial(try tmdbFixture("tmdb2-tv-full"), mediaType: .tv)
        #expect(details.matchedTitle == "Breaking Bad")
        #expect(details.year == 2008)
        #expect(details.mediaType == .tv)
    }

    @Test func nonImageBackdropPathsAreDropped() async throws {
        let data = try tmdbFixtureObject("tmdb2-movie-partial") {
            $0["poster_path"] = "https://evil.example/p.jpg"
            $0["backdrop_path"] = NSNull()
        }
        let details = try await partial(data)
        #expect(details.posterURL == nil)
        #expect(details.backdropURL == nil)
    }

    // MARK: - Vollabruf

    @Test func fullDetailsOfAMovieCarryEverything() async throws {
        let result = try await full(try tmdbFixture("tmdb2-movie-full"))
        let details = result.details

        #expect(details.hasFullDetails)
        #expect(details.tmdbID == 603)
        #expect(details.imdbID == "tt0133093")
        #expect(details.year == 1999)
        #expect(details.genre == "Action, Science Fiction")
        #expect(details.rating == "8.2")
        #expect(details.voteCount == 25_000)
        #expect(details.artworkLanguage == "de-DE")
        #expect(result.rich.runtimeMinutes == 136)
    }

    @Test func bothTextsComeFromTheTranslations() async throws {
        let details = try await full(try tmdbFixture("tmdb2-movie-full")).details
        #expect(details.plotDeu == "Ein Hacker erfährt, dass die Realität eine Simulation ist.")
        #expect(details.plotEng == "A hacker learns that reality is a simulation.")
    }

    /// Die Übersetzung gewinnt, auch wenn der Basistext in der Abrufsprache etwas anderes sagt.
    @Test func theTranslationBeatsTheBaseText() async throws {
        let german = try await full(try tmdbFixture("tmdb2-movie-full"), language: .german).details
        let english = try await full(try tmdbFixture("tmdb2-movie-full"), language: .english).details
        #expect(german.plotDeu != "Basistext in der Abrufsprache.")
        #expect(english.plotEng != "Basistext in der Abrufsprache.")
        #expect(english.plotDeu == german.plotDeu)
    }

    /// Ohne Übersetzungen steht der Basistext **nur** für die Abrufsprache ein.
    @Test func theBaseTextIsAFallbackForTheRequestLanguageOnly() async throws {
        let data = try tmdbFixtureObject("tmdb2-movie-full") { $0.removeValue(forKey: "translations") }

        let german = try await full(data, language: .german).details
        #expect(german.plotDeu == "Basistext in der Abrufsprache.")
        #expect(german.plotEng == nil)

        let english = try await full(data, language: .english).details
        #expect(english.plotEng == "Basistext in der Abrufsprache.")
        #expect(english.plotDeu == nil)
    }

    @Test func anEmptyTranslationFallsBackToTheBaseTextOfTheRequestLanguage() async throws {
        let data = try tmdbFixtureObject("tmdb2-movie-full") {
            $0["translations"] = ["translations": [
                ["iso_3166_1": "DE", "iso_639_1": "de", "data": ["title": "Matrix", "overview": ""]]
            ]]
        }
        let details = try await full(data, language: .german).details
        #expect(details.plotDeu == "Basistext in der Abrufsprache.")
        #expect(details.plotEng == nil)
    }

    @Test func aPreferredCountryTranslationWinsOverAnotherCountryOfTheSameLanguage() async throws {
        let data = try tmdbFixtureObject("tmdb2-movie-full") {
            $0["translations"] = ["translations": [
                ["iso_3166_1": "AT", "iso_639_1": "de", "data": ["overview": "Österreich-Text"]],
                ["iso_3166_1": "DE", "iso_639_1": "de", "data": ["overview": "Deutschland-Text"]]
            ]]
        }
        #expect(try await full(data).details.plotDeu == "Deutschland-Text")
    }

    @Test func anotherCountryIsTheFallbackWhenThePreferredHasNoText() async throws {
        let data = try tmdbFixtureObject("tmdb2-movie-full") {
            $0["translations"] = ["translations": [
                ["iso_3166_1": "AT", "iso_639_1": "de", "data": ["overview": "Österreich-Text"]],
                ["iso_3166_1": "DE", "iso_639_1": "de", "data": ["overview": ""]]
            ]]
        }
        #expect(try await full(data).details.plotDeu == "Österreich-Text")
    }
}
