import Foundation
import SwiftData
import Testing
import IPTVModels
@testable import IPTVMetadata

/// Regressionstests zu PR #734: kein Jahr in der Suche, Ablehnung aus einer
/// gespeicherten Teil-Zeile, Vervollständigung ohne Netz, kaputte Anhänge.
@Suite struct TMDBLookupReviewTests {
    private typealias Fixture = TMDBStoreFixture

    private let day: TimeInterval = 24 * 60 * 60

    // Ein Wegwerf-Tupel, das jeder Test sofort zerlegt; ein eigener Typ brächte hier nur Rauschen.
    // swiftlint:disable large_tuple
    private func make(
        _ router: TMDBRoutedTransport, recorder: TMDBRejectionRecorder? = nil
    ) throws -> (lookup: TMDBLookup, store: TMDBTitleStore, container: ModelContainer) {
    // swiftlint:enable large_tuple
        let (store, container) = try Fixture.makeStore()
        let access = TMDBAccess.test(router, recorder: recorder, gate: .test(defaultThrottlePause: .milliseconds(10)))
        return (TMDBLookup(access: access, store: store), store, container)
    }

    private func matrix(id: Int?) throws -> EnrichmentIdentity { try Fixture.identity("The Matrix", .movie, id: id) }

    private func titleRows(_ container: ModelContainer) throws -> [CachedTMDBTitle] {
        try ModelContext(container).fetch(FetchDescriptor<CachedTMDBTitle>(sortBy: [SortDescriptor(\.tmdbID)]))
    }

    /// Die Fixture „voller Abruf" unter einer anderen TMDB-Nummer (der Ersatz-Treffer).
    private func fullFixture(id: Int) throws -> Data {
        try tmdbFixtureObject("tmdb2-movie-full") { $0["id"] = id }
    }

    // MARK: - 1. Kein Jahr an den Server

    @Test func theSearchSendsNoYearEvenWhenTheCatalogYearIsKnown() async throws {
        let router = TMDBRoutedTransport()
        router.respond("/3/search/movie", data: try tmdbFixture("tmdb2-search-movie"))
        let (lookup, _, _) = try make(router)

        _ = try await lookup.resolve(try matrix(id: nil), year: 1999)

        let query = try #require(router.urls.first).tmdbQuery
        #expect(query["year"] == nil)
        #expect(query["first_air_date_year"] == nil)
        #expect(query["query"] == "The Matrix")
    }

    @Test func aTitleYearIsNotSentEitherAndASeriesQueryHasNoYear() async throws {
        let router = TMDBRoutedTransport()
        router.respond("/3/search/tv", json: #"{"results":[]}"#)
        let (lookup, _, _) = try make(router)

        _ = try await lookup.resolve(try Fixture.identity("Foundation (2020)", .tv, id: nil))

        let query = try #require(router.urls.first).tmdbQuery
        #expect(query["year"] == nil)
        #expect(query["first_air_date_year"] == nil)
    }

    /// Der Anbieter nennt 2020, TMDB kennt die Erstausstrahlung 2019: Mit Jahresfilter beim Server wäre der
    /// Treffer nie angekommen. Jetzt wird er gefunden und ist durch die ±1-Toleranz vertrauenswürdig.
    @Test func aSeriesWithAProviderYearOfOneOffIsFoundAndTrusted() async throws {
        let router = TMDBRoutedTransport()
        router.respond("/3/search/tv", json: """
        {"results":[{"id":93740,"name":"Foundation","original_name":"Foundation","first_air_date":"2019-09-24"}]}
        """)
        let (lookup, _, _) = try make(router)

        let result = try await lookup.resolve(try Fixture.identity("Foundation", .tv, id: nil), year: 2020)

        #expect(result.details?.tmdbID == 93740)
        #expect(result.details?.year == 2019)
        #expect(result.quality == .trusted)
        #expect(router.urls.first?.tmdbQuery["first_air_date_year"] == nil)
    }

    @Test func twoSameNamedWorksStillResolveByTheExactYear() async throws {
        let router = TMDBRoutedTransport()
        router.respond("/3/search/movie", json: """
        {"results":[{"id":1,"title":"Dune","release_date":"1984-12-14"},{"id":2,"title":"Dune","release_date":"2021-09-15"}]}
        """)
        let (lookup, _, _) = try make(router)
        let identity = try Fixture.identity("Dune", .movie, id: nil)

        let newer = try await lookup.resolve(identity, year: 2021)
        #expect(newer.details?.tmdbID == 2)
        #expect(newer.quality == .trusted)

        let (otherLookup, _, _) = try make(router)
        #expect(try await otherLookup.resolve(identity, year: 1984).details?.tmdbID == 1)
        #expect(try await make(router).lookup.resolve(identity).details == nil, "Ohne Jahr bleibt es mehrdeutig.")
    }

    /// Auf Client-Ebene bleibt der Jahresparameter erhalten, wenn er übergeben wird.
    @Test func theClientStillSendsTheYearWhenGivenOne() async throws {
        let router = TMDBRoutedTransport()
        router.respond("/3/search/", json: #"{"results":[]}"#)
        let client = TMDBClient(apiKey: tmdbTestKey, transport: router.transport, language: .german)

        _ = try await client.search(title: "X", mediaType: .movie, year: 2001)
        _ = try await client.search(title: "X", mediaType: .tv, year: 2001)

        #expect(router.urls[0].tmdbQuery["year"] == "2001")
        #expect(router.urls[1].tmdbQuery["first_air_date_year"] == "2001")
    }

    // MARK: - 2. Ablehnung aus einer gespeicherten Teil-Zeile

    /// Die Kachel hat die Kennung als Teil-Zeile gespeichert; die Detailseite bekommt dafür 404.
    @Test func aPartialRowOfTheProviderIDThatTurnsOutUnknownIsRejectedBeforeTheSearch() async throws {
        let router = TMDBRoutedTransport()
        router.respond("/3/movie/603", data: try tmdbFixture("tmdb2-movie-partial"))
        router.respond("/3/search/movie", json: """
        {"results":[{"id":604,"title":"The Matrix","release_date":"1999-03-30"}]}
        """)
        let (lookup, store, container) = try make(router)
        let identity = try matrix(id: 603)

        // Die Kachel: ein Kurzabruf, als Teil-Zeile gespeichert.
        _ = try await lookup.resolve(identity)
        #expect(router.paths == ["/3/movie/603"])

        // Danach kennt TMDB die Nummer nicht mehr; der Ersatz steht unter 604.
        router.respond("/3/movie/603", status: 404, json: #"{"status_code":34,"success":false}"#)
        router.respond("/3/movie/604", data: try fullFixture(id: 604))
        let log = TMDBEventLog()

        let result = try await lookup.resolve(identity, requiresFullDetails: true) { [router] key in
            log.append("rejected \(key.id) nach \(router.urls.count) Anfragen")
        }

        #expect(log.events == ["rejected 603 nach 2 Anfragen"], "Die Ablehnung kommt vor der Folgesuche.")
        #expect(result.rejectedProviderKey == identity.providerKey)
        #expect(result.details?.tmdbID == 604)
        #expect(result.details?.hasFullDetails == true)
        #expect(result.completionError == nil)
        #expect(try titleRows(container).map(\.tmdbID).contains(604))
        #expect(try await store.cached(identity.droppingProviderID, contentLanguage: .german)?.tmdbID == 604)
        // Kachel 1 + Detail 404 + Suche + Detail des Ersatzes = 4 Aufrufe insgesamt, davon 3 für die Detailseite.
        #expect(Array(router.paths.dropFirst()) == ["/3/movie/603", "/3/search/movie", "/3/movie/604"],
                "Detail 404, Suche, Detail des Ersatzes — ohne den toten Treffer erneut zu holen.")
    }

    /// Dieselbe Lage, aber die Teil-Zeile wurde per Hand eingetragen (Name und Kennung).
    @Test func aStoredPartialRowOfTheIDCostsThreeRequestsOnTheDetailPage() async throws {
        let router = TMDBRoutedTransport()
        router.respond("/3/movie/603", status: 404, json: "{}")
        router.respond("/3/search/movie", json: """
        {"results":[{"id":604,"title":"The Matrix","release_date":"1999-03-30"}]}
        """)
        router.respond("/3/movie/604", data: try fullFixture(id: 604))
        let (lookup, store, _) = try make(router)
        let identity = try matrix(id: 603)
        try await store.store(Fixture.details(603, full: false), searchKey: identity.searchKey)

        let result = try await lookup.resolve(identity, requiresFullDetails: true)

        #expect(router.paths == ["/3/movie/603", "/3/search/movie", "/3/movie/604"])
        #expect(result.details?.tmdbID == 604)
        #expect(result.rejectedProviderKey == identity.providerKey)
    }

    /// Liefert die Suche neben dem Ersatz auch die tote Nummer, wird sie nicht
    /// erneut gewählt (sonst wäre es nach der Matcher-Regel sogar mehrdeutig).
    @Test func theSearchNeverPicksANumberThatJustReturned404() async throws {
        let router = TMDBRoutedTransport()
        router.respond("/3/movie/603", status: 404, json: #"{"status_code":34,"success":false}"#)
        router.respond("/3/search/movie", json: """
        {"results":[{"id":603,"title":"The Matrix","release_date":"1999-03-30"},
                    {"id":604,"title":"The Matrix","release_date":"1999-03-30"}]}
        """)
        router.respond("/3/movie/604", data: try fullFixture(id: 604))
        let (lookup, _, _) = try make(router)

        let result = try await lookup.resolve(try matrix(id: 603), requiresFullDetails: true)

        #expect(result.details?.tmdbID == 604)
        #expect(router.paths == ["/3/movie/603", "/3/search/movie", "/3/movie/604"])
    }

    /// Nach einer 404 auf die Kennung wird eine Namens-Teilzeile nicht vervollständigt
    /// (Budget 3), sondern als Rückfall gehalten — scheitert die Suche, kommt sie mit Fehler zurück.
    @Test func afterAProviderID404AStoredNamePartialRowSurvivesAFailedSearch() async throws {
        let router = TMDBRoutedTransport()
        router.respond("/3/movie/603", status: 404, json: #"{"status_code":34,"success":false}"#)
        router.respond("/3/search/movie", status: 429, json: "{}", retryAfter: 0)
        let (lookup, store, _) = try make(router)
        let identity = try matrix(id: 603)
        try await store.store(Fixture.details(700, full: false), searchKey: identity.searchKey)

        let result = try await lookup.resolve(identity, requiresFullDetails: true)

        #expect(result.details?.tmdbID == 700)
        #expect(result.details?.hasFullDetails == false)
        #expect(result.completionError == .throttled(retryAfter: 0))
        #expect(result.rejectedProviderKey == identity.providerKey)
        #expect(router.paths == ["/3/movie/603", "/3/search/movie"])
    }

    /// Kennung tot, Namens-Teilzeile mit anderer Nummer vorhanden, Ersatz per Suche —
    /// höchstens drei Anfragen (Kennung, Suche, Detail des Ersatzes), die Teilzeile wird nicht angefragt.
    @Test func aRejectedIDWithAStaleNamePartialRowStaysWithinThreeRequests() async throws {
        let router = TMDBRoutedTransport()
        router.respond("/3/movie/603", status: 404, json: #"{"status_code":34,"success":false}"#)
        router.respond("/3/movie/700", status: 404, json: #"{"status_code":34,"success":false}"#)
        router.respond("/3/search/movie", json: """
        {"results":[{"id":604,"title":"The Matrix","release_date":"1999-03-30"}]}
        """)
        router.respond("/3/movie/604", data: try fullFixture(id: 604))
        let (lookup, store, _) = try make(router)
        let identity = try matrix(id: 603)
        try await store.store(Fixture.details(700, full: false), searchKey: identity.searchKey)

        let result = try await lookup.resolve(identity, requiresFullDetails: true)

        #expect(result.details?.tmdbID == 604)
        #expect(result.details?.hasFullDetails == true)
        #expect(router.paths == ["/3/movie/603", "/3/search/movie", "/3/movie/604"])
    }

    /// Teil-Zeilen unter Kennung (603) **und** Namen (700), beide tot — die Namenszeile
    /// wird nach der Zurückweisung nicht angefragt; es bleibt bei drei Anfragen.
    @Test func partialRowsUnderIDAndNameStayWithinThreeRequests() async throws {
        let router = TMDBRoutedTransport()
        router.respond("/3/movie/603", status: 404, json: #"{"status_code":34,"success":false}"#)
        router.respond("/3/movie/700", status: 404, json: #"{"status_code":34,"success":false}"#)
        router.respond("/3/search/movie", json: """
        {"results":[{"id":604,"title":"The Matrix","release_date":"1999-03-30"}]}
        """)
        router.respond("/3/movie/604", data: try fullFixture(id: 604))
        let (lookup, store, _) = try make(router)
        let identity = try matrix(id: 603)
        try await store.store(Fixture.details(603, full: false))
        try await store.store(Fixture.details(700, full: false), searchKey: identity.searchKey)

        let result = try await lookup.resolve(identity, requiresFullDetails: true)

        #expect(result.details?.tmdbID == 604)
        #expect(router.paths == ["/3/movie/603", "/3/search/movie", "/3/movie/604"])
    }

    /// Wählt die Suche genau die Nummer der Rückfall-Teilzeile und liefert deren
    /// Detailabruf 404, ist diese Zeile kein Rückfall mehr — die 404 wird geworfen.
    @Test func aFallbackRowWhoseNumberJustReturned404IsNotReturned() async throws {
        let router = TMDBRoutedTransport()
        router.respond("/3/movie/603", status: 404, json: #"{"status_code":34,"success":false}"#)
        router.respond("/3/search/movie", json: """
        {"results":[{"id":700,"title":"The Matrix","release_date":"1999-03-30"}]}
        """)
        router.respond("/3/movie/700", status: 404, json: #"{"status_code":34,"success":false}"#)
        let (lookup, store, _) = try make(router)
        let identity = try matrix(id: 603)
        try await store.store(Fixture.details(700, full: false), searchKey: identity.searchKey)

        await #expect(throws: TMDBError.notFound) {
            _ = try await lookup.resolve(identity, requiresFullDetails: true)
        }
        #expect(router.paths == ["/3/movie/603", "/3/search/movie", "/3/movie/700"])
    }

    /// Eine Namens-Teilzeile (ohne Kennung), deren Nummer es nicht mehr gibt: frische Suche, keine Ablehnung.
    @Test func aNamePartialRowThatReturns404TriggersAFreshSearch() async throws {
        let router = TMDBRoutedTransport()
        router.respond("/3/movie/603", status: 404, json: "{}")
        router.respond("/3/search/movie", json: """
        {"results":[{"id":604,"title":"The Matrix","release_date":"1999-03-30"}]}
        """)
        router.respond("/3/movie/604", data: try fullFixture(id: 604))
        let (lookup, store, _) = try make(router)
        let identity = try matrix(id: nil)
        try await store.store(Fixture.details(603, full: false), searchKey: identity.searchKey)
        let log = TMDBEventLog()

        let result = try await lookup.resolve(identity, requiresFullDetails: true) { _ in log.append("rejected") }

        #expect(router.paths == ["/3/movie/603", "/3/search/movie", "/3/movie/604"])
        #expect(result.details?.tmdbID == 604)
        #expect(result.rejectedProviderKey == nil, "Ohne Kennung gibt es nichts zurückzuweisen.")
        #expect(log.events.isEmpty)
    }

    // MARK: - 3. Vervollständigen scheitert: Teil-Zeile bleibt, nichts wird geschrieben

    private struct Snapshot: Equatable {
        let rows: Int
        let fetchedAt: Date?
        let hasFull: Bool?
        let plotDeu: String?
        let searchKey: String?
        let richPayload: Data?
    }

    private func snapshot(_ container: ModelContainer) throws -> Snapshot {
        let rows = try titleRows(container)
        let row = rows.first
        return Snapshot(
            rows: rows.count, fetchedAt: row?.fetchedAt, hasFull: row?.hasFullDetails, plotDeu: row?.plotDeu,
            searchKey: row?.searchKey, richPayload: row?.richPayload
        )
    }

    private enum Cause: Sendable, CustomTestStringConvertible {
        case noAccess, offline, throttled, unauthorized, serverError

        var expected: TMDBError {
            switch self {
            case .noAccess, .unauthorized: .unauthorized
            case .offline: .network(.notConnectedToInternet)
            case .throttled: .throttled(retryAfter: nil)
            case .serverError: .badResponse
            }
        }

        var testDescription: String { "\(self)" }
    }

    private static let causes: [Cause] = [.noAccess, .offline, .throttled, .unauthorized, .serverError]

    private func lookup(for cause: Cause, store: TMDBTitleStore, router: TMDBRoutedTransport) -> TMDBLookup {
        if case .noAccess = cause { return TMDBLookup(makeAccess: { nil }, store: store, language: .german) }
        switch cause {
        case .offline: router.fail("/3/", with: URLError(.notConnectedToInternet))
        case .throttled: router.respond("/3/", status: 429, json: "{}")
        case .unauthorized: router.respond("/3/", status: 401, json: "{}")
        default: router.respond("/3/", status: 500, json: "{}")
        }
        let access = TMDBAccess.test(router, gate: .test(defaultThrottlePause: .milliseconds(10)))
        return TMDBLookup(access: access, store: store)
    }

    @Test(arguments: causes, [true, false])
    private func aFailedCompletionKeepsThePartialRowAndWritesNothing(_ cause: Cause, _ byID: Bool) async throws {
        let (store, container) = try Fixture.makeStore()
        let router = TMDBRoutedTransport()
        let identity = try matrix(id: byID ? 603 : nil)
        try await store.store(
            Fixture.details(603, full: false), searchKey: try matrix(id: nil).searchKey,
            fetchedAt: Date(timeIntervalSinceNow: -5 * day)
        )
        let before = try snapshot(container)
        let lookup = lookup(for: cause, store: store, router: router)

        let result = try await lookup.resolve(identity, requiresFullDetails: true)

        #expect(result.completionError == cause.expected)
        #expect(result.details?.tmdbID == 603)
        #expect(result.details?.hasFullDetails == false)
        #expect(result.details?.plotDeu == "Deutscher Plot")
        #expect(result.rich == nil)
        #expect(result.rejectedProviderKey == nil)
        #expect(try snapshot(container) == before, "Die Cache-Zeile bleibt unverändert; kein Schreibvorgang.")
        if cause != .noAccess { #expect(router.urls.count == 1, "Kein Rückfall auf die Suche.") }
    }

    @Test func aFailedCompletionOfA401StillReportsTheFingerprint() async throws {
        let router = TMDBRoutedTransport()
        router.respond("/3/", status: 401, json: "{}")
        let recorder = TMDBRejectionRecorder()
        let (lookup, store, _) = try make(router, recorder: recorder)
        let identity = try matrix(id: nil)
        try await store.store(Fixture.details(603, full: false), searchKey: identity.searchKey)

        let result = try await lookup.resolve(identity, requiresFullDetails: true)

        #expect(result.completionError == .unauthorized)
        #expect(recorder.fingerprints == ["fp-test"])
    }

    @Test func aSuccessfulCompletionHasNoCompletionError() async throws {
        let router = TMDBRoutedTransport()
        router.respond("/3/movie/603", data: try tmdbFixture("tmdb2-movie-full"))
        let (lookup, store, _) = try make(router)
        let identity = try matrix(id: nil)
        try await store.store(Fixture.details(603, full: false), searchKey: identity.searchKey)

        let result = try await lookup.resolve(identity, requiresFullDetails: true)

        #expect(result.completionError == nil)
        #expect(result.details?.hasFullDetails == true)
    }

    @Test func aCancellationDuringCompletionStaysACancellation() async throws {
        let router = TMDBRoutedTransport()
        router.fail("/3/", with: CancellationError())
        let (lookup, store, container) = try make(router)
        let identity = try matrix(id: nil)
        try await store.store(Fixture.details(603, full: false), searchKey: identity.searchKey)
        let before = try snapshot(container)

        await #expect(throws: CancellationError.self) {
            try await lookup.resolve(identity, requiresFullDetails: true)
        }
        #expect(try snapshot(container) == before)
    }
}
