import Foundation
import SwiftData
import Testing
import IPTVModels
@testable import IPTVMetadata

/// Zweitsuche in der Präfixsprache (B-923): Das Gerät ist **fest englisch**; „DE - Zurück in die
/// Zukunft“ findet die englische Suche nicht, die deutsche schon. Übernommen wird nur die
/// Werknummer, alle Daten kommen danach in der Gerätesprache.
@Suite struct TMDBLookupPrefixLanguageTests {
    private typealias Fixture = TMDBStoreFixture
    private typealias Bed = TMDBLoaderBed

    private static let germanName = "Zurück in die Zukunft"
    private static let englishName = "Back to the Future"

    /// Antworten nach Sprache: englische Suche leer, deutsche Suche mit Treffer, Abruf englisch.
    private func router(
        english: String = Bed.emptySearch,
        german: String = Bed.search(Bed.searchHit(105, TMDBLookupPrefixLanguageTests.germanName, year: 1985)),
        detail: Int = 200
    ) -> TMDBRoutedTransport {
        let router = TMDBRoutedTransport()
        router.route("/3/search/movie") { url in
            let body = url.tmdbQuery["language"] == "en-US" ? english : german
            return TMDBTransport.Response(statusCode: 200, data: Data(body.utf8), retryAfter: nil)
        }
        router.respond("/3/movie/105", status: detail, json: Bed.detail(105, Self.englishName, year: 1985))
        return router
    }

    // swiftlint:disable large_tuple
    private func make(
        _ router: TMDBRoutedTransport
    ) throws -> (lookup: TMDBLookup, store: TMDBTitleStore, container: ModelContainer) {
    // swiftlint:enable large_tuple
        let (store, container) = try Fixture.makeStore()
        let access = TMDBAccess.test(
            router, gate: .test(defaultThrottlePause: .milliseconds(10)), language: .english
        )
        return (TMDBLookup(access: access, store: store), store, container)
    }

    private func identity(_ title: String = "DE - \(TMDBLookupPrefixLanguageTests.germanName)", id: Int? = nil) throws -> EnrichmentIdentity {
        try Fixture.identity(title, .movie, id: id)
    }

    private func rowCount(_ container: ModelContainer) throws -> Int {
        try ModelContext(container).fetchCount(FetchDescriptor<CachedTMDBTitle>())
    }

    private func languages(_ router: TMDBRoutedTransport) -> [String] {
        router.urls.map { "\($0.path)|\($0.tmdbQuery["language"] ?? "-")" }
    }

    // MARK: - Der Weg und das Budget

    @Test func theSecondSearchOnlyTakesTheIDAndTheDetailsComeInTheDeviceLanguage() async throws {
        let router = router()
        let (lookup, _, container) = try make(router)

        let result = try await lookup.resolve(try identity())

        #expect(languages(router) == ["/3/search/movie|en-US", "/3/search/movie|de", "/3/movie/105|en-US"])
        let details = try #require(result.details)
        #expect(details.tmdbID == 105)
        // Der Titel stammt aus dem englischen Abruf, nie aus dem deutschen Suchtreffer.
        #expect(details.matchedTitle == Self.englishName)
        #expect(details.artworkLanguage == MetadataContentLanguage.english.rawValue)
        #expect(try rowCount(container) == 1)
    }

    @Test func aFullDetailRequestUsesTheFullCallInTheDeviceLanguage() async throws {
        let router = router()
        router.respond("/3/movie/105", data: try tmdbFixture("tmdb2-movie-full"))
        let (lookup, _, _) = try make(router)

        let result = try await lookup.resolve(try identity(), requiresFullDetails: true)

        #expect(languages(router) == ["/3/search/movie|en-US", "/3/search/movie|de", "/3/movie/105|en-US"])
        #expect(router.urls.last?.tmdbQuery["append_to_response"] != nil)
        #expect(result.details?.hasFullDetails == true)
    }

    @Test func theSecondVisitComesFromTheCache() async throws {
        let router = router()
        let (lookup, _, _) = try make(router)
        _ = try await lookup.resolve(try identity())
        let before = router.urls.count

        let again = try await lookup.resolve(try identity())

        #expect(again.details?.tmdbID == 105)
        #expect(router.urls.count == before)
    }

    @Test func noHitInEitherSearchCostsTwoRequestsAndNothingIsStored() async throws {
        let router = router(german: Bed.emptySearch)
        let (lookup, _, container) = try make(router)

        let result = try await lookup.resolve(try identity())

        #expect(result.details == nil)
        #expect(languages(router) == ["/3/search/movie|en-US", "/3/search/movie|de"])
        #expect(try rowCount(container) == 0)
    }

    /// Kein fremdes Sprachpräfix oder Gerätesprache oder Anbieter-Kürzel: nie eine Zweitsuche.
    @Test(arguments: ["Zurück in die Zukunft", "EN - Zurück in die Zukunft", "US - Zurück in die Zukunft",
                      "NF - Zurück in die Zukunft", "CA - Zurück in die Zukunft"])
    func noForeignPrefixMeansNoSecondSearch(title: String) async throws {
        let router = router()
        let (lookup, _, _) = try make(router)

        let result = try await lookup.resolve(try identity(title))

        #expect(result.details == nil)
        #expect(languages(router) == ["/3/search/movie|en-US"])
    }

    @Test func aHitInTheFirstSearchNeverStartsTheSecondSearch() async throws {
        let router = router(english: Bed.search(Bed.searchHit(105, Self.germanName, year: 1985)))
        let (lookup, _, _) = try make(router)

        _ = try await lookup.resolve(try identity())

        #expect(languages(router) == ["/3/search/movie|en-US"])
    }

    /// Das Alphabet der Wege: Name, Treffer der Zweitsuche, Vollabruf → erwartete Anfragenzahl.
    @Test(arguments: [
        ("Zurück in die Zukunft", true, false, 1), ("Zurück in die Zukunft", true, true, 1),
        ("DE - Zurück in die Zukunft", false, false, 2), ("DE - Zurück in die Zukunft", false, true, 2),
        ("DE - Zurück in die Zukunft", true, false, 3), ("DE - Zurück in die Zukunft", true, true, 3),
    ])
    func theBudgetPerPath(title: String, secondHit: Bool, full: Bool, requests: Int) async throws {
        let router = router(german: secondHit ? Bed.search(Bed.searchHit(105, Self.germanName, year: 1985)) : Bed.emptySearch)
        router.respond("/3/movie/105", data: try tmdbFixture("tmdb2-movie-full"))
        let (lookup, _, _) = try make(router)

        _ = try await lookup.resolve(try identity(title), requiresFullDetails: full)

        #expect(router.urls.count == requests)
    }

    @Test func aRejectedProviderKeyWithASecondHitCostsFourRequests() async throws {
        let router = router()
        router.respond("/3/movie/999", status: 404, json: #"{"status_code":34,"success":false}"#)
        let (lookup, _, _) = try make(router)

        let result = try await lookup.resolve(try identity(id: 999))

        #expect(result.details?.tmdbID == 105)
        #expect(result.rejectedProviderKey != nil)
        #expect(router.urls.count == 4)
    }

    // MARK: - Treffer-Regeln

    @Test func anUnrelatedSecondHitIsNoMatch() async throws {
        let router = router(german: Bed.search(Bed.searchHit(7, "Ganz anderer Film", year: 1985)))
        let (lookup, _, container) = try make(router)

        let result = try await lookup.resolve(try identity())

        #expect(result.details == nil)
        #expect(router.urls.count == 2)
        #expect(try rowCount(container) == 0)
    }

    @Test func twoEqualSecondHitsOfTheSameYearAreAmbiguousAndNoMatch() async throws {
        let router = router(german: Bed.search(
            Bed.searchHit(105, Self.germanName, year: 1985), Bed.searchHit(106, Self.germanName, year: 1985)
        ))
        let (lookup, _, _) = try make(router)

        let result = try await lookup.resolve(try identity())

        #expect(result.details == nil)
        #expect(router.urls.count == 2)
    }

    @Test func theCatalogYearDecidesBetweenSecondHitsOfTheSameName() async throws {
        let router = router(german: Bed.search(
            Bed.searchHit(900, Self.germanName, year: 2015), Bed.searchHit(105, Self.germanName, year: 1985)
        ))
        let (lookup, _, _) = try make(router)

        let result = try await lookup.resolve(try identity("DE - \(Self.germanName) (1985)"))

        #expect(result.details?.tmdbID == 105)
    }

    @Test func aDeadNumberIsNeverChosenByTheSecondSearch() async throws {
        let router = router()
        router.respond("/3/movie/105", status: 404, json: #"{"status_code":34,"success":false}"#)
        let (lookup, _, _) = try make(router)

        // Die Kennung 105 ist tot; die Zweitsuche liefert genau diese Nummer und darf sie nicht wählen.
        let result = try await lookup.resolve(try identity(id: 105))

        #expect(result.details == nil)
        #expect(router.count(prefix: "/3/movie/105") == 1)
        #expect(result.deadTMDBIDs == [105])
    }

    @Test func a404OnTheFollowUpCallIsThrownAndTheNumberIsDead() async throws {
        let router = router(detail: 404)
        let (lookup, _, container) = try make(router)

        await #expect(throws: TMDBError.notFound) { try await lookup.resolve(try identity()) }
        #expect(try rowCount(container) == 0)
    }

    /// Eine Teilzeile **derselben** Nummer, die der Rückfall nach der Kennungs-Rückweisung hielte, ist nach
    /// der 404 auf den Folgeabruf tot: Die Detail-Fassade liefert sie weder als Ergebnis noch als Rückfall.
    @Test func aStoredPartialRowOfTheDeadNumberIsNoFallbackForTheDetailFacade() async throws {
        let router = router(detail: 404)
        router.respond("/3/movie/999", status: 404, json: #"{"status_code":34,"success":false}"#)
        let (lookup, store, _) = try make(router)
        let id = try identity(id: 999)
        try await store.store(
            TMDBStoreFixture.details(105, full: false, artworkLanguage: MetadataContentLanguage.english.rawValue),
            searchKey: id.searchKey
        )

        let detail = try await lookup.resolveForDetail(id)

        // Reihenfolge: Kennung 999 (404), englische Suche, deutsche Suche, Folgeabruf 105 (404).
        #expect(router.count(prefix: "/3/movie/105") == 1)
        #expect(detail.resolution == nil)
        #expect(detail.fallback == nil)
    }

    /// Gegenprobe: Eine Teilzeile mit **anderer** Nummer bleibt Rückfall — die 404 trifft nur die tote Nummer.
    @Test func aStoredPartialRowOfAnotherNumberStaysTheFallbackForTheDetailFacade() async throws {
        let router = router(detail: 404)
        router.respond("/3/movie/999", status: 404, json: #"{"status_code":34,"success":false}"#)
        let (lookup, store, _) = try make(router)
        let id = try identity(id: 999)
        try await store.store(
            TMDBStoreFixture.details(106, full: false, artworkLanguage: MetadataContentLanguage.english.rawValue),
            searchKey: id.searchKey
        )

        let detail = try await lookup.resolveForDetail(id)

        let kept = try #require(detail.resolution ?? detail.fallback)
        #expect(kept.details?.tmdbID == 106)
        #expect(kept.completionError == .notFound)
        #expect(kept.deadTMDBIDs.contains(105))
    }

    // MARK: - Präfix aus Katalogname oder Panel-Titel

    @Test func thePrefixComesFromTheCatalogNameWhenTheDetailTitleHasNone() async throws {
        let router = router(german: Bed.search(Bed.searchHit(105, Self.germanName, year: 1985)))
        let (lookup, _, _) = try make(router)

        _ = try await lookup.resolve(try identity(), detailTitle: Self.germanName)

        #expect(languages(router).contains("/3/search/movie|de"))
    }

    @Test func theDetailTitlePrefixIsTheFallbackWhenTheCatalogNameHasNone() async throws {
        let router = router()
        let (lookup, _, _) = try make(router)

        let result = try await lookup.resolve(try identity(Self.germanName), detailTitle: "DE - \(Self.germanName)")

        #expect(languages(router).contains("/3/search/movie|de"))
        #expect(result.details?.tmdbID == 105)
    }

    // MARK: - Fehler und Abbruch

    private struct Failure: Sendable {
        let status: Int?
        let code: URLError.Code?
        let expected: TMDBError
    }

    private static let failures = [
        Failure(status: 401, code: nil, expected: .unauthorized),
        Failure(status: 429, code: nil, expected: .throttled(retryAfter: nil)),
        Failure(status: 500, code: nil, expected: .badResponse),
        Failure(status: nil, code: .notConnectedToInternet, expected: .network(.notConnectedToInternet)),
    ]

    @Test(arguments: failures)
    private func aFailedSecondSearchIsThrownAndNothingIsStored(_ failure: Failure) async throws {
        let router = router()
        router.route("/3/search/movie") { url in
            if url.tmdbQuery["language"] == "en-US" {
                return TMDBTransport.Response(statusCode: 200, data: Data(Bed.emptySearch.utf8), retryAfter: nil)
            }
            if let code = failure.code { throw URLError(code) }
            return TMDBTransport.Response(statusCode: failure.status ?? 500, data: Data(#"{"x":1}"#.utf8), retryAfter: nil)
        }
        let (lookup, _, container) = try make(router)

        await #expect(throws: failure.expected) { try await lookup.resolve(try identity()) }
        #expect(try rowCount(container) == 0)
        #expect(router.count(prefix: "/3/movie") == 0)
    }

    @Test func aFailedFollowUpCallIsThrownAndNothingIsStored() async throws {
        let router = router(detail: 500)
        let (lookup, _, container) = try make(router)

        await #expect(throws: TMDBError.badResponse) { try await lookup.resolve(try identity()) }
        #expect(try rowCount(container) == 0)
    }

    @Test func aCancelledLookupDoesNotStartTheSecondSearch() async throws {
        let router = router()
        router.route("/3/search/movie") { _ in
            withUnsafeCurrentTask { $0?.cancel() }
            return TMDBTransport.Response(statusCode: 200, data: Data(Bed.emptySearch.utf8), retryAfter: nil)
        }
        let (lookup, _, _) = try make(router)
        let id = try identity()

        let task = Task { try await lookup.resolve(id) }
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(router.count(prefix: "/3/search/movie") == 1)
    }

    @Test func aLookupCancelledDuringTheSecondSearchDoesNotStartTheFollowUpCall() async throws {
        let router = router()
        router.route("/3/search/movie") { url in
            if url.tmdbQuery["language"] != "en-US" { withUnsafeCurrentTask { $0?.cancel() } }
            let body = url.tmdbQuery["language"] == "en-US"
                ? Bed.emptySearch : Bed.search(Bed.searchHit(105, Self.germanName, year: 1985))
            return TMDBTransport.Response(statusCode: 200, data: Data(body.utf8), retryAfter: nil)
        }
        let (lookup, _, container) = try make(router)
        let id = try identity()

        let task = Task { try await lookup.resolve(id) }
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(router.count(prefix: "/3/movie") == 0)
        #expect(try rowCount(container) == 0)
    }
}
