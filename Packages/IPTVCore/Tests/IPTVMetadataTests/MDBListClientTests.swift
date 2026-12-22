import Foundation
import Testing
@testable import IPTVMetadata

/// Anfrageform, Fehlerabbildung und Schlüsselschutz des MDBList-Clients (B-909). Der Schlüssel steckt im
/// Query-String (ADR 0002) und darf nirgends als Text auftauchen.
@Suite struct MDBListClientTests {
    private let reset = 1_795_478_400

    // MARK: - Anfrageform

    @Test func aMovieRequestShape() async throws {
        let recorder = MDBListRecordingTransport(json: MDBListFixtures.movie)
        _ = try await recorder.client().title(tmdbID: 603, mediaType: .movie)

        let url = try #require(recorder.urls.first)
        #expect(recorder.urls.count == 1)
        #expect(url.scheme == "https")
        #expect(url.host == "api.mdblist.com")
        #expect(URLComponents(url: url, resolvingAgainstBaseURL: false)?.path == "/tmdb/movie/603/", "`URL.path` schneidet den Schrägstrich ab")
        #expect(url.absoluteString.contains("/tmdb/movie/603/?"), "Schrägstrich am Ende")
        #expect(url.query == "apikey=\(mdblistTestKey)")
    }

    @Test func aSeriesRequestUsesShowAndTheTrailingSlash() async throws {
        let recorder = MDBListRecordingTransport(json: MDBListFixtures.show)
        _ = try await recorder.client().title(tmdbID: 1396, mediaType: .tv)
        let url = try #require(recorder.urls.first)
        #expect(URLComponents(url: url, resolvingAgainstBaseURL: false)?.path == "/tmdb/show/1396/")
        #expect(url.absoluteString.hasPrefix("https://api.mdblist.com/tmdb/show/1396/?apikey="))
    }

    @Test func theAccountRequestShape() async throws {
        let recorder = MDBListRecordingTransport(json: MDBListFixtures.account())
        _ = try await recorder.client().account()
        let url = try #require(recorder.urls.first)
        #expect(url.host == "api.mdblist.com")
        #expect(url.path == "/user")
        #expect(url.query == "apikey=\(mdblistTestKey)")
    }

    @Test func theKeyIsPercentEncodedAndCannotInjectParameters() async throws {
        let nasty = "a&b=c+d#e%f?g/h i"
        let recorder = MDBListRecordingTransport(json: MDBListFixtures.account())
        _ = try await recorder.client(key: nasty).account()

        let url = try #require(recorder.urls.first)
        let raw = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false)?.percentEncodedQuery)
        #expect(raw == "apikey=a%26b%3Dc%2Bd%23e%25f%3Fg%2Fh%20i")
        let components = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false))
        #expect(components.queryItems?.count == 1)
        #expect(components.queryItems?.first?.value == nasty, "kodiert und wieder lesbar")
        #expect(url.fragment == nil)
        #expect(url.host == "api.mdblist.com")
    }

    @Test func invalidIDsNeverReachTheNetwork() async {
        let recorder = MDBListRecordingTransport(json: MDBListFixtures.movie)
        for id in [0, -1, Int.min] {
            await #expect(throws: MDBListError.badResponse) {
                try await recorder.client().title(tmdbID: id, mediaType: .movie)
            }
        }
        #expect(recorder.urls.isEmpty)
    }

    // MARK: - Ergebnis und Kontingent

    @Test func aSuccessfulTitleCarriesRatingsAndHeaderQuota() async throws {
        let recorder = MDBListRecordingTransport(json: MDBListFixtures.movie, limit: 1000, remaining: 999, reset: reset)
        let result = try await recorder.client().title(tmdbID: 603, mediaType: .movie)

        #expect(result.outcome == .ratings(ExternalRatings(
            imdb: .init(value: 8.7, votes: 2_295_595), rottenTomatoes: 83, metacritic: 73, letterboxd: 4.2
        )))
        #expect(result.quota == MDBListQuota(limit: 1000, remaining: 999, resetAt: Date(timeIntervalSince1970: TimeInterval(reset))))
    }

    @Test func aNotFoundIsNoErrorAndKeepsItsHeaders() async throws {
        let recorder = MDBListRecordingTransport(
            status: 404, json: #"{"error":"Item not found"}"#, limit: 1000, remaining: 997, reset: reset
        )
        let result = try await recorder.client().title(tmdbID: 999_999_999, mediaType: .movie)
        #expect(result.outcome == .notFound)
        #expect(result.quota?.remaining == 997)
    }

    @Test func aNotFoundWithoutHeadersHasNoQuota() async throws {
        let result = try await MDBListRecordingTransport(status: 404).client().title(tmdbID: 1, mediaType: .tv)
        #expect(result == MDBListTitleResult(outcome: .notFound, quota: nil))
    }

    @Test func incompleteOrNegativeHeadersGiveNoQuota() async throws {
        let missingReset = MDBListRecordingTransport(json: MDBListFixtures.movie, limit: 1000, remaining: 5, reset: nil)
        let missingLimit = MDBListRecordingTransport(json: MDBListFixtures.movie, limit: nil, remaining: 5, reset: reset)
        let negative = MDBListRecordingTransport(json: MDBListFixtures.movie, limit: 1000, remaining: -1, reset: reset)
        for recorder in [missingReset, missingLimit, negative] {
            let result = try await recorder.client().title(tmdbID: 603, mediaType: .movie)
            #expect(result.quota == nil)
        }
    }

    @Test func theAccountQuotaComesFromTheBody() async throws {
        let recorder = MDBListRecordingTransport(json: MDBListFixtures.account(remaining: 123))
        let account = try await recorder.client().account()
        #expect(account.username == "erfundener_nutzer")
        #expect(account.quota == MDBListQuota(limit: 1000, remaining: 123, resetAt: Date(timeIntervalSince1970: TimeInterval(reset))))
    }

    // MARK: - Statusabbildung

    @Test func statusMapping() async {
        let cases: [(Int, MDBListError)] = [
            (400, .badResponse), (401, .unauthorized), (403, .forbidden),
            (500, .badResponse), (502, .badResponse), (302, .badResponse), (301, .badResponse),
        ]
        for (status, expected) in cases {
            let recorder = MDBListRecordingTransport(status: status, json: #"{"error":"x"}"#)
            await #expect(throws: expected, "Titel \(status)") {
                try await recorder.client().title(tmdbID: 603, mediaType: .movie)
            }
            await #expect(throws: expected, "Konto \(status)") { try await recorder.client().account() }
        }
    }

    @Test func aNotFoundOnTheAccountIsABadResponse() async {
        await #expect(throws: MDBListError.badResponse) {
            try await MDBListRecordingTransport(status: 404).client().account()
        }
    }

    @Test func rateLimitedCarriesRetryAfterAndQuota() async {
        let recorder = MDBListRecordingTransport(
            status: 429, json: #"{"error":"Daily API limit exceeded!"}"#, retryAfter: 3600,
            limit: 1000, remaining: 0, reset: reset
        )
        let expectedQuota = MDBListQuota(limit: 1000, remaining: 0, resetAt: Date(timeIntervalSince1970: TimeInterval(reset)))
        await #expect(throws: MDBListError.rateLimited(retryAfter: 3600, resetAt: expectedQuota.resetAt, quota: expectedQuota)) {
            try await recorder.client().title(tmdbID: 603, mediaType: .movie)
        }
        await #expect(throws: MDBListError.rateLimited(retryAfter: 3600, resetAt: nil, quota: nil)) {
            try await MDBListRecordingTransport(status: 429, retryAfter: 3600).client().account()
        }
        await #expect(throws: MDBListError.rateLimited(retryAfter: nil, resetAt: nil, quota: nil)) {
            try await MDBListRecordingTransport(status: 429).client().title(tmdbID: 1, mediaType: .movie)
        }
    }

    @Test func brokenJSONOnASuccessIsABadResponse() async {
        await #expect(throws: MDBListError.badResponse) {
            try await MDBListRecordingTransport(json: "<html>").client().title(tmdbID: 603, mediaType: .movie)
        }
        await #expect(throws: MDBListError.badResponse) {
            try await MDBListRecordingTransport(json: "{}").client().account()
        }
    }

    // MARK: - Transportfehler, Abbruch

    @Test func transportErrorsAreReducedToTheirCode() async {
        let recorder = MDBListRecordingTransport { url in
            throw URLError(.timedOut, userInfo: [NSURLErrorFailingURLErrorKey: url])
        }
        await #expect(throws: MDBListError.network(.timedOut)) {
            try await recorder.client().title(tmdbID: 603, mediaType: .movie)
        }
    }

    @Test func foreignErrorsHaveNoCode() async {
        struct Fremd: Error {}
        let recorder = MDBListRecordingTransport { _ in throw Fremd() }
        await #expect(throws: MDBListError.network(nil)) { try await recorder.client().account() }
    }

    @Test func aCancellationStaysACancellation() async {
        let recorder = MDBListRecordingTransport { _ in throw CancellationError() }
        await #expect(throws: CancellationError.self) {
            try await recorder.client().title(tmdbID: 603, mediaType: .movie)
        }
    }

    @Test func aCancelledTaskStaysACancellation() async {
        let recorder = MDBListRecordingTransport { _ in
            try await Task.sleep(for: .seconds(30))
            return MDBListTransport.Response(statusCode: 200, data: Data())
        }
        let client = recorder.client()
        let task = Task { try await client.account() }
        try? await Task.sleep(for: .milliseconds(50))
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
    }

    // MARK: - Kein Schlüssel in Fehlern und Beschreibungen

    @Test func noKeyInDescriptionsOfTheClient() {
        let client = MDBListClient(apiKey: mdblistTestKey)
        for text in [String(describing: client), String(reflecting: client), "\(client)"] {
            #expect(!text.contains(mdblistTestKey), "Beschreibung verrät den Schlüssel: \(text)")
        }
        var dumped = ""
        dump(client, to: &dumped)
        #expect(!dumped.contains(mdblistTestKey))
    }

    @Test func noKeyInAnyErrorDescription() async {
        let errors: [MDBListError] = [
            .unauthorized, .forbidden, .badResponse, .network(.timedOut), .network(nil),
            .rateLimited(retryAfter: 5, resetAt: nil, quota: nil),
        ]
        for error in errors {
            for text in [String(describing: error), String(reflecting: error), error.localizedDescription] {
                #expect(!text.contains(mdblistTestKey))
                #expect(!text.contains("apikey"))
                #expect(!text.contains("api.mdblist.com"))
            }
        }
        // Ein Transport, dessen Fehler die Adresse samt Schlüssel trägt, darf sie nicht durchreichen.
        let recorder = MDBListRecordingTransport { url in
            throw URLError(.cannotConnectToHost, userInfo: [NSURLErrorFailingURLErrorKey: url])
        }
        do {
            _ = try await recorder.client().title(tmdbID: 603, mediaType: .movie)
            Issue.record("Es hätte werfen müssen")
        } catch {
            for text in [String(describing: error), String(reflecting: error), error.localizedDescription] {
                #expect(!text.contains(mdblistTestKey))
                #expect(!text.contains("apikey"))
            }
        }
    }

    @Test func noKeyInQuotaOrResultDescriptions() async throws {
        let recorder = MDBListRecordingTransport(json: MDBListFixtures.movie, limit: 1000, remaining: 5, reset: reset)
        let result = try await recorder.client().title(tmdbID: 603, mediaType: .movie)
        #expect(!String(reflecting: result).contains(mdblistTestKey))
    }
}
