import Foundation
import Testing
import IPTVModels
@testable import IPTVMetadata

/// Anfrageform und Fehlerabbildung des TMDB-Clients (B-902, Plan 11). Der Schlüssel steckt im
/// Query-String (ADR 0002) und darf nirgends als Text auftauchen.
@Suite struct TMDBClientRequestAndErrorTests {
    private func client(
        _ router: TMDBRoutedTransport, language: MetadataContentLanguage = .german
    ) -> TMDBClient {
        TMDBClient(apiKey: tmdbTestKey, transport: router.transport, language: language)
    }

    private func movieRouter() throws -> TMDBRoutedTransport {
        let router = TMDBRoutedTransport()
        router.respond("/3/movie/603", data: try tmdbFixture("tmdb2-movie-partial"))
        return router
    }

    // MARK: - Anfrageform

    @Test func detailsRequestShape() async throws {
        let router = try movieRouter()
        _ = try await client(router).details(id: 603, mediaType: .movie)

        let url = try #require(router.urls.first)
        #expect(router.urls.count == 1)
        #expect(url.scheme == "https")
        #expect(url.host == "api.themoviedb.org")
        #expect(url.path == "/3/movie/603")
        #expect(url.tmdbQuery == ["api_key": tmdbTestKey, "language": "de-DE"])
    }

    @Test func detailsForASeriesUseTheTVPath() async throws {
        let router = TMDBRoutedTransport()
        router.respond("/3/tv/1396", data: try tmdbFixture("tmdb2-tv-full"))
        _ = try await client(router).details(id: 1396, mediaType: .tv)
        #expect(router.paths == ["/3/tv/1396"])
    }

    @Test func theRequestCarriesTheContentLanguage() async throws {
        let router = try movieRouter()
        _ = try await client(router, language: .english).details(id: 603, mediaType: .movie)
        #expect(router.urls.first?.tmdbQuery["language"] == "en-US")
    }

    @Test func fullDetailsAppendTheMovieExtras() async throws {
        let router = TMDBRoutedTransport()
        router.respond("/3/movie/603", data: try tmdbFixture("tmdb2-movie-full"))
        _ = try await client(router).fullDetails(id: 603, mediaType: .movie)

        let query = try #require(router.urls.first).tmdbQuery
        #expect(query["append_to_response"] == "credits,release_dates,external_ids,translations")
        #expect(query["api_key"] == tmdbTestKey)
        #expect(query["language"] == "de-DE")
        #expect(router.paths == ["/3/movie/603"], "Ein Abruf — keine Einzelaufrufe für Besetzung, Freigabe und IDs.")
    }

    @Test func fullDetailsAppendTheSeriesExtras() async throws {
        let router = TMDBRoutedTransport()
        router.respond("/3/tv/1396", data: try tmdbFixture("tmdb2-tv-full"))
        _ = try await client(router).fullDetails(id: 1396, mediaType: .tv)

        #expect(router.urls.first?.tmdbQuery["append_to_response"] == "credits,content_ratings,external_ids,translations")
    }

    @Test func movieSearchUsesYear() async throws {
        let router = TMDBRoutedTransport()
        router.respond("/3/search/movie", data: try tmdbFixture("tmdb2-search-movie"))
        _ = try await client(router).search(title: "The Matrix", mediaType: .movie, year: 1999)

        let query = try #require(router.urls.first).tmdbQuery
        #expect(router.paths == ["/3/search/movie"])
        #expect(query["query"] == "The Matrix")
        #expect(query["year"] == "1999")
        #expect(query["first_air_date_year"] == nil)
        #expect(query["language"] == "de-DE")
    }

    @Test func seriesSearchUsesFirstAirDateYear() async throws {
        let router = TMDBRoutedTransport()
        router.respond("/3/search/tv", json: #"{"results":[]}"#)
        _ = try await client(router).search(title: "Breaking Bad", mediaType: .tv, year: 2008)

        let query = try #require(router.urls.first).tmdbQuery
        #expect(router.paths == ["/3/search/tv"])
        #expect(query["first_air_date_year"] == "2008")
        #expect(query["year"] == nil)
    }

    @Test func searchWithoutAYearSendsNoYearParameter() async throws {
        let router = TMDBRoutedTransport()
        router.respond("/3/search/movie", json: #"{"results":[]}"#)
        _ = try await client(router).search(title: "Dune", mediaType: .movie, year: nil)

        let query = try #require(router.urls.first).tmdbQuery
        #expect(query["year"] == nil)
        #expect(query["first_air_date_year"] == nil)
    }

    /// Ein „&" im Titel darf den Query-String nicht aufspalten („Tom & Jerry" suchte sonst „Tom ").
    @Test func anAmpersandInTheTitleStaysInsideTheQueryValue() async throws {
        let router = TMDBRoutedTransport()
        router.respond("/3/search/movie", json: #"{"results":[]}"#)
        _ = try await client(router).search(title: "Tom & Jerry", mediaType: .movie, year: nil)

        let url = try #require(router.urls.first)
        #expect(url.tmdbQuery["query"] == "Tom & Jerry")
        #expect(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.count == 3)
    }

    /// Ein „+" im Titel darf beim Server nicht als Leerzeichen ankommen („C++" suchte sonst „C  ").
    @Test func aPlusInTheTitleIsPercentEncoded() async throws {
        let router = TMDBRoutedTransport()
        router.respond("/3/search/movie", json: #"{"results":[]}"#)
        _ = try await client(router).search(title: "C++", mediaType: .movie, year: nil)

        let url = try #require(router.urls.first)
        #expect(url.absoluteString.contains("query=C%2B%2B"))
        #expect(url.tmdbQuery["query"] == "C++")
    }

    @Test func seasonRequestShape() async throws {
        let router = TMDBRoutedTransport()
        router.respond("/3/tv/1396/season/1", data: try tmdbFixture("tmdb2-season"))
        _ = try await client(router, language: .english).season(tvID: 1396, season: 1)

        let url = try #require(router.urls.first)
        #expect(url.path == "/3/tv/1396/season/1")
        #expect(url.tmdbQuery == ["api_key": tmdbTestKey, "language": "en-US"])
    }

    @Test func invalidNumbersFailWithoutARequest() async throws {
        let router = TMDBRoutedTransport()
        let client = client(router)

        await #expect(throws: TMDBError.badResponse) { try await client.details(id: 0, mediaType: .movie) }
        await #expect(throws: TMDBError.badResponse) { try await client.fullDetails(id: -1, mediaType: .tv) }
        await #expect(throws: TMDBError.badResponse) { try await client.season(tvID: 0, season: 1) }
        await #expect(throws: TMDBError.badResponse) { try await client.season(tvID: 5, season: -1) }
        #expect(router.urls.isEmpty)
    }

    // MARK: - Fehlerabbildung

    private func failingCall(_ router: TMDBRoutedTransport) async -> TMDBError? {
        do {
            _ = try await client(router).details(id: 603, mediaType: .movie)
            return nil
        } catch let error as TMDBError {
            return error
        } catch {
            return nil
        }
    }

    @Test func status401IsUnauthorized() async {
        let router = TMDBRoutedTransport()
        router.respond("/3/", status: 401, json: #"{"status_code":7,"success":false}"#)
        #expect(await failingCall(router) == .unauthorized)
    }

    @Test func status404IsNotFound() async {
        let router = TMDBRoutedTransport()
        router.respond("/3/", status: 404, json: #"{"status_code":34,"success":false}"#)
        #expect(await failingCall(router) == .notFound)
    }

    @Test func status429CarriesTheRetryAfterHint() async {
        let router = TMDBRoutedTransport()
        router.respond("/3/", status: 429, json: "{}", retryAfter: 17)
        #expect(await failingCall(router) == .throttled(retryAfter: 17))
    }

    @Test func status429WithoutAHintHasNoWaitTime() async {
        let router = TMDBRoutedTransport()
        router.respond("/3/", status: 429, json: "{}")
        #expect(await failingCall(router) == .throttled(retryAfter: nil))
    }

    @Test func otherStatusCodesAreBadResponses() async {
        for status in [400, 403, 500, 503] {
            let router = TMDBRoutedTransport()
            router.respond("/3/", status: status, json: "irgendwas")
            #expect(await failingCall(router) == .badResponse, "HTTP \(status)")
        }
    }

    /// TMDB meldet manche Fehler mit 200 im Fehler-Envelope. 7, 10 und 3: Schlüssel zurückgewiesen;
    /// 34: nicht gefunden; 25: Drosselung — jeweils ohne dass der Aufrufer den Statuscode kennt.
    @Test(arguments: [
        (7, TMDBError.unauthorized), (10, .unauthorized), (3, .unauthorized),
        (34, .notFound), (25, .throttled(retryAfter: nil)), (11, .badResponse)
    ])
    func anErrorEnvelopeOn200IsMapped(_ code: Int, _ expected: TMDBError) async {
        let router = TMDBRoutedTransport()
        router.respond("/3/", status: 200, json: #"{"status_code":\#(code),"status_message":"x","success":false}"#)
        #expect(await failingCall(router) == expected)
    }

    @Test func anEnvelopeOnANon2xxStatusIsAlsoMapped() async {
        let router = TMDBRoutedTransport()
        router.respond("/3/", status: 500, json: #"{"status_code":34,"success":false}"#)
        #expect(await failingCall(router) == .notFound)
    }

    @Test func brokenJSONIsABadResponse() async {
        let router = TMDBRoutedTransport()
        router.respond("/3/", status: 200, json: "<html>kein JSON</html>")
        #expect(await failingCall(router) == .badResponse)
    }

    @Test func aTransportErrorBecomesOnlyItsCode() async {
        let router = TMDBRoutedTransport()
        router.fail("/3/", with: URLError(.notConnectedToInternet))
        #expect(await failingCall(router) == .network(.notConnectedToInternet))
    }

    @Test func aNonURLErrorBecomesANetworkErrorWithoutCode() async {
        struct Other: Error {}
        let router = TMDBRoutedTransport()
        router.fail("/3/", with: Other())
        #expect(await failingCall(router) == .network(nil))
    }

    @Test func aCancellationStaysACancellation() async throws {
        let router = TMDBRoutedTransport()
        router.fail("/3/", with: CancellationError())
        await #expect(throws: CancellationError.self) {
            try await client(router).details(id: 603, mediaType: .movie)
        }
    }

    // MARK: - Kein Schlüssel in Fehlern und Beschreibungen

    /// Der rohe `URLError` trägt die Adresse samt Schlüssel — der Client reicht nur den Code weiter.
    @Test func noErrorShowsTheKey() async throws {
        let failing = try #require(URL(string: "https://api.themoviedb.org/3/movie/603?api_key=\(tmdbTestKey)"))
        let router = TMDBRoutedTransport()
        router.fail("/3/", with: URLError(.timedOut, userInfo: [NSURLErrorFailingURLErrorKey: failing]))

        var texts: [String] = []
        do {
            _ = try await client(router).details(id: 603, mediaType: .movie)
            Issue.record("Erwartet: ein Fehler")
        } catch {
            texts = ["\(error)", String(describing: error), String(reflecting: error), (error as NSError).description]
            var dumped = ""
            dump(error, to: &dumped)
            texts.append(dumped)
        }
        #expect(!texts.isEmpty)
        for text in texts { #expect(!text.contains(tmdbTestKey), "Schlüssel in: \(text)") }
    }

    @Test func everyErrorKindIsFreeOfTheKey() async {
        let cases: [TMDBError] = [
            .unauthorized, .notFound, .throttled(retryAfter: 3), .badResponse, .network(.timedOut), .network(nil)
        ]
        for error in cases {
            #expect(!"\(error)".contains(tmdbTestKey))
        }
    }

    @Test func theClientDescriptionHidesTheKey() {
        let client = TMDBClient(apiKey: tmdbTestKey, transport: TMDBRoutedTransport().transport, language: .german)

        var dumped = ""
        dump(client, to: &dumped)
        let texts = [
            "\(client)", String(describing: client), String(reflecting: client), client.description,
            client.debugDescription, dumped,
            String(describing: Mirror(reflecting: client).children.map { "\($0.label ?? ""):\($0.value)" })
        ]
        for text in texts { #expect(!text.contains(tmdbTestKey), "Schlüssel in: \(text)") }
        #expect(client.description.contains("de-DE"))
    }

    @Test func theResolvedKeyShowsOnlyItsFingerprint() {
        let key = ResolvedTMDBKey(apiKey: tmdbTestKey, fingerprint: "fp-abc")

        var dumped = ""
        dump(key, to: &dumped)
        let texts = ["\(key)", String(describing: key), String(reflecting: key), key.description, dumped]
        for text in texts {
            #expect(!text.contains(tmdbTestKey), "Schlüssel in: \(text)")
            #expect(text.contains("fp-abc"))
        }
    }

    // MARK: - Bildadressen

    @Test func imageURLBuildsTheCanonicalAddress() {
        #expect(TMDBClient.imageURL(path: "/matrix-poster.jpg", size: .poster)
            == "https://image.tmdb.org/t/p/w500/matrix-poster.jpg")
        #expect(TMDBClient.imageURL(path: "/b.jpg", size: .backdrop) == "https://image.tmdb.org/t/p/w1280/b.jpg")
        #expect(TMDBClient.imageURL(path: "/p.png", size: .profile) == "https://image.tmdb.org/t/p/w185/p.png")
        #expect(TMDBClient.imageURL(path: "/s_1-a.jpg", size: .still) == "https://image.tmdb.org/t/p/w300/s_1-a.jpg")
    }

    @Test(arguments: [
        "https://evil.example/x.jpg", "//evil.example/x.jpg", "http://image.tmdb.org/x.jpg",
        "/a/b.jpg", "/../x.jpg", "/x.jpg?token=1", "/x.jpg#frag", "x.jpg", "", "/", "/a b.jpg",
        "/x.jpg%2F..", "/ü.jpg", "/x.jpg\n"
    ])
    func imageURLRejectsAnythingButASimpleFileName(_ path: String) {
        #expect(TMDBClient.imageURL(path: path, size: .poster) == nil)
    }

    @Test func imageURLRejectsNil() {
        #expect(TMDBClient.imageURL(path: nil, size: .poster) == nil)
    }

    @Test func imageHostIsTheOnlyAllowedHost() throws {
        let url = try #require(TMDBClient.imageURL(path: "/x.jpg", size: .poster).flatMap(URL.init(string:)))
        #expect(url.host == TMDBClient.imageHost)
        #expect(url.scheme == "https")
        #expect(url.query == nil)
    }
}
