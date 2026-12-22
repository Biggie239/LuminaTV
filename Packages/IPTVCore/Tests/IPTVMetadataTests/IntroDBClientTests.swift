import Foundation
import IPTVModels
import Testing
@testable import IPTVMetadata

/// Adresse, Kopfzeilen, Antwortfälle und Kanonisierung des IntroDB-Clients (B-907, Plan 3.3).
@Suite struct IntroDBClientTests {
    private let reference = IntroDBTestRefs.a

    // MARK: - Adresse

    @Test func theAddressIsBuiltOverURLComponentsWithExactlyThreeValues() async throws {
        let fake = IntroDBScriptedTransport()
        _ = try await fake.client().segments(for: reference)
        let url = try #require(fake.requests.first?.url)
        let components = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false))
        #expect(components.scheme == "https")
        #expect(components.host == "api.introdb.app")
        #expect(components.path == "/segments")
        #expect(components.queryItems?.map(\.name) == ["imdb_id", "season", "episode"])
        #expect(components.queryItems?.map(\.value) == ["tt0123456", "2", "3"])
        #expect(components.user == nil && components.password == nil && components.port == nil)
        #expect(components.fragment == nil)
    }

    @Test(arguments: [
        "https://user@api.introdb.app/segments?imdb_id=tt0123456&season=1&episode=1",
        "https://user:pw@api.introdb.app/segments?imdb_id=tt0123456&season=1&episode=1",
        "https://api.introdb.app:8443/segments?imdb_id=tt0123456&season=1&episode=1",
        "https://api.introdb.app/segments?imdb_id=tt0123456&season=1&episode=1#frag",
        "https://api.introdb.app.evil.example/segments?imdb_id=tt0123456&season=1&episode=1",
        "https://evil.example/segments?imdb_id=tt0123456&season=1&episode=1",
        "http://api.introdb.app/segments?imdb_id=tt0123456&season=1&episode=1",
        "https://api.introdb.app/other?imdb_id=tt0123456&season=1&episode=1",
        "https://api.introdb.app/segments?imdb_id=tt0123456&season=1",
        "https://api.introdb.app/segments?imdb_id=tt0123456&season=1&episode=1&extra=1",
        "https://api.introdb.app/segments?season=1&imdb_id=tt0123456&episode=1",
        "https://api.introdb.app/segments"
    ])
    func theAddressCheckRejectsEveryOtherShape(text: String) throws {
        let url = try #require(URL(string: text))
        #expect(!IntroDBClient.isAcceptable(url))
    }

    @Test func theAddressCheckAcceptsTheBuiltForm() throws {
        let request = try IntroDBClient.makeRequest(for: reference)
        #expect(IntroDBClient.isAcceptable(try #require(request.url)))
    }

    // MARK: - Kopfzeilen und Sitzungsform

    @Test func theHeadersAreFixedAndNothingElseIsSet() async throws {
        let fake = IntroDBScriptedTransport()
        _ = try await fake.client().segments(for: reference)
        let request = try #require(fake.requests.first)
        #expect(request.httpMethod == "GET")
        #expect(request.value(forHTTPHeaderField: "Accept") == "application/json")
        #expect(request.value(forHTTPHeaderField: "User-Agent") == IntroDBClient.userAgent)
        #expect(request.value(forHTTPHeaderField: "Accept-Language") == "en")
        #expect(Set(request.allHTTPHeaderFields?.keys.map { $0 } ?? []) == ["Accept", "User-Agent", "Accept-Language"])
        #expect(request.httpBody == nil)
        #expect(request.httpShouldHandleCookies == false)
        #expect(request.timeoutInterval == 8)
        #expect(request.cachePolicy == .reloadIgnoringLocalAndRemoteCacheData)
    }

    @Test func theUserAgentIsAnonymous() async throws {
        let fake = IntroDBScriptedTransport()
        _ = try await fake.client().segments(for: reference)
        let value = try #require(fake.requests.first?.value(forHTTPHeaderField: "User-Agent"))
        #expect(value == IntroDBClient.userAgent)
        // Leer hieße: URLSession setzt seine Standardkennung mit App-Name und Build ein.
        #expect(!value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        #expect(!value.localizedCaseInsensitiveContains("LuminaTV"))
        #expect(value.rangeOfCharacter(from: .decimalDigits) == nil, "Keine Versionsnummer")
        let appVersion = (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? ""
        #expect(appVersion.isEmpty || !value.contains(appVersion))
    }

    // MARK: - Antworten

    @Test func aFullAnswerIsCanonicalizedThroughTheValueTypes() async throws {
        let outcome = try await IntroDBScriptedTransport().client().segments(for: reference)
        guard case .found(let segments, let flags) = outcome else { Issue.record("\(outcome)"); return }
        #expect(segments.intro == SkipSegment(kind: .intro, start: 12, end: 58))
        #expect(segments.recap == SkipSegment(kind: .recap, start: 0, end: 10))
        #expect(segments.outro == SkipSegment(kind: .outro, start: 2400, end: 2700))
        #expect(segments.introSubmissionCount == 2)
        #expect(segments.recapSubmissionCount == 1)
        #expect(segments.outroSubmissionCount == 3)
        #expect(flags == IntroDBNoFlags(intro: false, recap: false, outro: false))
    }

    @Test func millisecondsWinAndSecondsAreTheFallback() throws {
        let both = #"{"intro":{"start_ms":12500,"end_ms":58500,"start_sec":1,"end_sec":2}}"#
        let secondsOnly = #"{"intro":{"start_sec":7,"end_sec":9.5}}"#
        guard case .found(let first, _) = try IntroDBDTOs.outcome(from: Data(both.utf8)),
              case .found(let second, _) = try IntroDBDTOs.outcome(from: Data(secondsOnly.utf8))
        else { Issue.record("keine Marken"); return }
        #expect(first.intro == SkipSegment(kind: .intro, start: 12.5, end: 58.5))
        #expect(second.intro == SkipSegment(kind: .intro, start: 7, end: 9.5))
    }

    @Test func allNullIsNotFoundAndTheNoFlagsAreKept() async throws {
        let fake = IntroDBScriptedTransport { _ in IntroDBFixtures.ok(IntroDBFixtures.allNullWithFlags) }
        let outcome = try await fake.client().segments(for: reference)
        #expect(outcome == .notFound(IntroDBNoFlags(intro: true, recap: true, outro: false)))
    }

    @Test func aMovieCountsAsNotFoundEvenWithSegments() throws {
        let json = #"{"is_movie":true,"intro":{"start_sec":5,"end_sec":60},"outro":{"start_sec":6000,"end_sec":6300}}"#
        #expect(try IntroDBDTOs.outcome(from: Data(json.utf8)) == .notFound(IntroDBNoFlags()))
    }

    @Test func postCreditsIsIgnored() throws {
        let only = #"{"intro":null,"recap":null,"outro":null,"post_credits":{"start_sec":6300,"end_sec":6400}}"#
        #expect(try IntroDBDTOs.outcome(from: Data(only.utf8)) == .notFound(IntroDBNoFlags()))
        let with = #"{"intro":{"start_sec":5,"end_sec":60},"post_credits":{"start_sec":6300,"end_sec":6400}}"#
        guard case .found(let segments, _) = try IntroDBDTOs.outcome(from: Data(with.utf8)) else {
            Issue.record("keine Marken")
            return
        }
        #expect(segments.all.map(\.kind) == [.intro])
    }

    @Test func brokenSegmentsFallOutIndividually() throws {
        let json = """
        {"intro":{"start_sec":60,"end_sec":10},"recap":"kaputt","outro":{"start_sec":2400,"end_sec":2700,
         "submission_count":-3}}
        """
        guard case .found(let segments, _) = try IntroDBDTOs.outcome(from: Data(json.utf8)) else {
            Issue.record("keine Marken")
            return
        }
        #expect(segments.intro == nil && segments.recap == nil)
        #expect(segments.outro != nil && segments.outroSubmissionCount == nil)
    }

    @Test(arguments: ["[]", "\"text\"", "null", "", "{nicht json", "42"])
    func aBodyThatIsNotAnObjectIsABadResponse(body: String) async {
        let fake = IntroDBScriptedTransport { _ in IntroDBFixtures.ok(body) }
        await #expect(throws: IntroDBError.badResponse) { try await fake.client().segments(for: reference) }
    }

    @Test func status400IsInvalidNotAnError() async throws {
        let fake = IntroDBScriptedTransport(status: 400, json: IntroDBFixtures.invalidQuery)
        #expect(try await fake.client().segments(for: reference) == .invalid)
        #expect(fake.calls == 1)
    }

    @Test func status429CarriesRetryAfter() async {
        let withHeader = IntroDBScriptedTransport(status: 429, retryAfter: 90)
        await #expect(throws: IntroDBError.rateLimited(retryAfter: 90)) {
            try await withHeader.client().segments(for: reference)
        }
        let without = IntroDBScriptedTransport(status: 429)
        await #expect(throws: IntroDBError.rateLimited(retryAfter: nil)) {
            try await without.client().segments(for: reference)
        }
    }

    @Test(arguments: [301, 302, 307, 404, 500, 503])
    func everyOtherStatusIsABadResponseWithoutASecondRequest(status: Int) async {
        let fake = IntroDBScriptedTransport(status: status)
        await #expect(throws: IntroDBError.badResponse) { try await fake.client().segments(for: reference) }
        #expect(fake.calls == 1, "keine Zweitanfrage, auch nicht bei einer Weiterleitung")
    }

    // MARK: - Fehler

    @Test func aNetworkErrorKeepsOnlyTheCodeNeverTheAddress() async {
        let fake = IntroDBScriptedTransport { request in
            throw URLError(.notConnectedToInternet, userInfo: [NSURLErrorFailingURLErrorKey: request.url as Any])
        }
        do {
            _ = try await fake.client().segments(for: reference)
            Issue.record("kein Fehler")
        } catch {
            #expect(error as? IntroDBError == .network(.notConnectedToInternet))
            let text = String(describing: error) + String(reflecting: error)
            #expect(!text.contains("introdb") && !text.contains("tt0123456"))
        }
    }

    @Test func aNonURLErrorBecomesNetworkWithoutACode() async {
        struct Strange: Error {}
        let fake = IntroDBScriptedTransport { _ in throw Strange() }
        await #expect(throws: IntroDBError.network(nil)) { try await fake.client().segments(for: reference) }
    }

    @Test func aCancelledTaskStaysACancellationError() async {
        let latch = MDBListTestLatch()
        let fake = IntroDBScriptedTransport()
        fake.setLatch(latch)
        let client = fake.client()
        let reference = reference
        let task = Task { try await client.segments(for: reference) }
        await latch.waitForArrivals(1)
        task.cancel()
        do {
            _ = try await task.value
            Issue.record("kein Fehler")
        } catch {
            #expect(error is CancellationError)
        }
    }

    @Test func preparingSendsNothingUntilStart() throws {
        let fake = IntroDBScriptedTransport()
        let prepared = try fake.client().prepare(for: reference)
        #expect(fake.calls == 0)
        prepared.start()
        #expect(fake.calls == 1)
    }

    @Test func theClientDescriptionRevealsNothing() {
        let client = IntroDBScriptedTransport().client()
        #expect(String(describing: client) == "IntroDBClient")
        #expect(String(reflecting: client) == "IntroDBClient")
    }
}
