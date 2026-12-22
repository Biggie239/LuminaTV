import Foundation
import Testing
import IPTVModels
@testable import IPTVMetadata

/// Der Wochen-Trend-Abruf des TMDB-Clients (B-902 PR 6): Pfad je Art, Seite und Sprache, Decoding.
@Suite struct TMDBClientTrendingTests {
    private let json = #"""
    {"page":2,"total_pages":7,"results":[
      {"id":603,"title":"Matrix","original_title":"The Matrix","overview":"Text","poster_path":"/m.jpg",
       "backdrop_path":"/b.jpg","release_date":"1999-03-30","vote_average":8.2,"vote_count":900}]}
    """#

    private func client(_ router: TMDBRoutedTransport, language: MetadataContentLanguage = .german) -> TMDBClient {
        TMDBClient(apiKey: tmdbTestKey, transport: router.transport, language: language)
    }

    @Test func derFilmPfadTraegtSeiteSpracheUndSchluessel() async throws {
        let router = TMDBRoutedTransport()
        router.respond("/3/trending/movie/week", json: json)
        let page = try await client(router, language: .english).trending(mediaType: .movie, page: 2)

        let url = try #require(router.urls.first)
        #expect(router.paths == ["/3/trending/movie/week"])
        #expect(url.tmdbQuery == ["api_key": tmdbTestKey, "language": "en-US", "page": "2"])
        #expect(page.totalPages == 7)
        let hit = try #require(page.hits.first)
        #expect(hit.id == 603)
        #expect(hit.mediaType == .movie)
        #expect(hit.title == "Matrix")
        #expect(hit.originalTitle == "The Matrix")
        #expect(hit.year == 1999)
        #expect(hit.posterURL == "https://image.tmdb.org/t/p/w500/m.jpg")
        #expect(hit.voteCount == 900)
    }

    @Test func dieSerienListeNutztDenTVPfad() async throws {
        let router = TMDBRoutedTransport()
        router.respond("/3/trending/tv/week", json: #"""
        {"results":[{"id":1399,"name":"Thrones","original_name":"Game of Thrones","poster_path":"/t.jpg",
                     "first_air_date":"2011-04-17"}]}
        """#)
        let page = try await client(router).trending(mediaType: .tv, page: 1)

        #expect(router.paths == ["/3/trending/tv/week"])
        #expect(page.totalPages == 1, "ohne Seitenzahl gilt eine Seite")
        #expect(page.hits.first?.title == "Thrones")
        #expect(page.hits.first?.year == 2011)
    }

    @Test func eineUngueltigeSeiteWirdNichtGesendet() async {
        let router = TMDBRoutedTransport()
        await #expect(throws: TMDBError.badResponse) {
            _ = try await client(router).trending(mediaType: .movie, page: 0)
        }
        #expect(router.urls.isEmpty)
    }

    @Test func kaputteAntwortUndStatusfehlerWerdenAbgebildet() async {
        let router = TMDBRoutedTransport()
        router.respond("/3/trending/movie/week", json: "[]")
        await #expect(throws: TMDBError.badResponse) { _ = try await client(router).trending(mediaType: .movie, page: 1) }

        router.respond("/3/trending/movie/week", status: 429, data: Data(), retryAfter: 4)
        await #expect(throws: TMDBError.throttled(retryAfter: 4)) {
            _ = try await client(router).trending(mediaType: .movie, page: 1)
        }
        router.respond("/3/trending/movie/week", status: 401, data: Data())
        await #expect(throws: TMDBError.unauthorized) { _ = try await client(router).trending(mediaType: .movie, page: 1) }
    }
}
