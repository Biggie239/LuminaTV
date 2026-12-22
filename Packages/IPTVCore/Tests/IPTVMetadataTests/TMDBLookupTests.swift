import Foundation
import SwiftData
import Testing
import IPTVModels
@testable import IPTVMetadata

/// Zuordnung Katalogzeile → TMDB (B-902, Plan 4 und 10.3): Cache zuerst, dann die Kennung direkt,
/// dann Titel und Jahr. Die Anfragenzahlen stehen im Plan (10.3) und sind hier der Beleg.
@Suite struct TMDBLookupTests {
    private typealias Fixture = TMDBStoreFixture

    private let searchPath = "/3/search/movie"

    /// Router für „The Matrix" (603): Suche, Kurz- und Vollabruf.
    private func matrixRouter() throws -> TMDBRoutedTransport {
        let router = TMDBRoutedTransport()
        router.respond("/3/search/movie", data: try tmdbFixture("tmdb2-search-movie"))
        router.respond("/3/movie/603", data: try tmdbFixture("tmdb2-movie-full"))
        return router
    }

    // Ein Wegwerf-Tupel, das jeder Test sofort zerlegt; ein eigener Typ brächte hier nur Rauschen.
    // swiftlint:disable large_tuple
    private func make(
        _ router: TMDBRoutedTransport, recorder: TMDBRejectionRecorder? = nil
    ) throws -> (lookup: TMDBLookup, store: TMDBTitleStore, container: ModelContainer) {
    // swiftlint:enable large_tuple
        let (store, container) = try Fixture.makeStore()
        return (TMDBLookup(access: .test(router, recorder: recorder), store: store), store, container)
    }

    private func matrix(id: Int? = 603) throws -> EnrichmentIdentity {
        try Fixture.identity("The Matrix", .movie, id: id)
    }

    private func rowCount(_ container: ModelContainer) throws -> Int {
        try ModelContext(container).fetchCount(FetchDescriptor<CachedTMDBTitle>())
    }

    // MARK: - Abbruch

    @Test func aCancelledLookupDoesNotStartTheSearch() async throws {
        let router = TMDBRoutedTransport()
        let (lookup, _, _) = try make(router)
        let identity = try matrix(id: nil)

        let task = Task { () -> Bool in
            try? await Task.sleep(for: .seconds(10))
            return (try? await lookup.resolve(identity)) != nil
        }
        task.cancel()

        #expect(await task.value == false)
        #expect(router.urls.isEmpty)
    }

    @Test func aCancelledLookupWithAProviderIDDoesNotStartTheDirectCall() async throws {
        let router = TMDBRoutedTransport()
        let (lookup, _, _) = try make(router)
        let identity = try matrix(id: 603)

        let task = Task { () -> Bool in
            try? await Task.sleep(for: .seconds(10))
            return (try? await lookup.resolve(identity)) != nil
        }
        task.cancel()

        #expect(await task.value == false)
        #expect(router.urls.isEmpty)
    }

    // MARK: - Cache vor Netz

    @Test func aWarmCacheNeverGoesToTheNetwork() async throws {
        let router = TMDBRoutedTransport()
        let (lookup, store, _) = try make(router)
        try await store.store(Fixture.details(603), searchKey: try matrix().searchKey)

        let byID = try await lookup.resolve(try matrix(id: 603))
        let byName = try await lookup.resolve(try matrix(id: nil))
        let detail = try await lookup.resolve(try matrix(id: 603), requiresFullDetails: true)

        #expect(byID.details?.tmdbID == 603)
        #expect(byName.details?.tmdbID == 603)
        #expect(detail.details?.hasFullDetails == true)
        #expect(router.urls.isEmpty, "Ein Cache-Treffer geht nie ins Netz (Transportzähler 0).")
    }

    /// Warmer Cache ohne Netz **und ohne Zugang**: Die Fabrik liefert nil, gespeicherte Daten erscheinen trotzdem.
    @Test func aWarmCacheWorksWithoutAnyAccess() async throws {
        let (store, _) = try Fixture.makeStore()
        try await store.store(Fixture.details(603), searchKey: try matrix().searchKey)
        let lookup = TMDBLookup(makeAccess: { nil }, store: store, language: .german)

        let result = try await lookup.resolve(try matrix(id: 603))

        #expect(result.details?.tmdbID == 603)
        #expect(result.quality == .trusted)
        #expect(result.rejectedProviderKey == nil)
    }

    @Test func aColdCacheWithoutAnAccessIsUnauthorizedWithoutAnyReport() async throws {
        let (store, container) = try Fixture.makeStore()
        let lookup = TMDBLookup(makeAccess: { nil }, store: store, language: .german)

        await #expect(throws: TMDBError.unauthorized) { try await lookup.resolve(try matrix(id: 603)) }
        await #expect(throws: TMDBError.unauthorized) { try await lookup.resolve(try matrix(id: nil)) }
        #expect(try rowCount(container) == 0)
    }

    @Test func theSecondVisitComesFromTheCache() async throws {
        let router = try matrixRouter()
        let (lookup, _, _) = try make(router)

        _ = try await lookup.resolve(try matrix(id: nil))
        let afterFirst = router.urls.count
        let second = try await lookup.resolve(try matrix(id: nil))

        #expect(second.details?.tmdbID == 603)
        #expect(router.urls.count == afterFirst)
    }

    // MARK: - Anfragenzahlen (Plan 10.3)

    @Test func aTileWithAProviderIDCostsExactlyOneRequest() async throws {
        let router = try matrixRouter()
        let (lookup, store, _) = try make(router)

        let result = try await lookup.resolve(try matrix(id: 603))

        #expect(router.paths == ["/3/movie/603"])
        #expect(router.urls.first?.tmdbQuery["append_to_response"] == nil, "Die Kachel braucht den Kurzabruf.")
        #expect(result.details?.tmdbID == 603)
        #expect(result.details?.hasFullDetails == false)
        #expect(result.rich == nil)
        #expect(result.quality == .trusted)
        #expect(result.rejectedProviderKey == nil)
        // Die Zeile ist danach auch unter dem Namen auffindbar.
        #expect(try await store.cached(try matrix(id: nil), contentLanguage: .german)?.tmdbID == 603)
    }

    @Test func aTileWithoutAProviderIDCostsOneSearchAndNoDetailCall() async throws {
        let router = try matrixRouter()
        let (lookup, _, _) = try make(router)

        let result = try await lookup.resolve(try matrix(id: nil))

        #expect(router.paths == [searchPath], "Der Suchtreffer trägt alles, was die Kachel braucht.")
        #expect(result.details?.tmdbID == 603)
        #expect(result.details?.hasFullDetails == false)
        #expect(result.details?.posterURL == "https://image.tmdb.org/t/p/w500/matrix-poster.jpg")
        #expect(result.details?.plotDeu == "Ein Hacker entdeckt, dass die Realität eine Simulation ist.")
        #expect(result.details?.plotEng == nil)
    }

    @Test func aRejectedProviderIDCostsTheDirectCallPlusTheSearch() async throws {
        let router = try matrixRouter()
        router.respond("/3/movie/999", status: 404, json: #"{"status_code":34,"success":false}"#)
        let (lookup, store, container) = try make(router)
        let identity = try matrix(id: 999)
        let log = TMDBEventLog()

        let result = try await lookup.resolve(identity) { [router] key in
            // Der Befund wird gemeldet, bevor die Folgesuche beginnt.
            log.append("rejected \(key.id) nach \(router.urls.count) Anfrage(n)")
        }

        #expect(router.paths == ["/3/movie/999", searchPath])
        #expect(log.events == ["rejected 999 nach 1 Anfrage(n)"])
        #expect(result.rejectedProviderKey == identity.providerKey)
        #expect(result.details?.tmdbID == 603, "Gefunden über den Namen.")
        // Die falsche Kennung darf an der Zeile nicht hängen: 999 findet nichts, der Name findet 603.
        #expect(try await store.cached(identity, contentLanguage: .german) == nil)
        #expect(try await store.cached(identity.droppingProviderID, contentLanguage: .german)?.tmdbID == 603)
        #expect(try rowCount(container) == 1)
    }

    @Test func aRejectedProviderIDWithoutATitleHitIsNoMatchAndCachesNothing() async throws {
        let router = TMDBRoutedTransport()
        router.respond("/3/movie/999", status: 404, json: "{}")
        router.respond(searchPath, json: #"{"results":[]}"#)
        let (lookup, _, container) = try make(router)
        let identity = try Fixture.identity("Völlig Unbekannt", .movie, id: 999)

        let result = try await lookup.resolve(identity)

        #expect(result.details == nil)
        #expect(result.quality == nil)
        #expect(result.rejectedProviderKey == identity.providerKey)
        #expect(try rowCount(container) == 0)
    }

    @Test func aDetailPageWithAProviderIDCostsOneRequest() async throws {
        let router = try matrixRouter()
        let (lookup, _, _) = try make(router)

        let result = try await lookup.resolve(try matrix(id: 603), requiresFullDetails: true)

        #expect(router.paths == ["/3/movie/603"])
        #expect(router.urls.first?.tmdbQuery["append_to_response"] == "credits,release_dates,external_ids,translations")
        #expect(result.details?.hasFullDetails == true)
        #expect(result.rich?.director == "Lana Wachowski")
        #expect(result.details?.imdbID == "tt0133093")
    }

    @Test func aDetailPageWithoutAProviderIDCostsSearchPlusDetail() async throws {
        let router = try matrixRouter()
        let (lookup, _, _) = try make(router)

        let result = try await lookup.resolve(try matrix(id: nil), requiresFullDetails: true)

        #expect(router.paths == [searchPath, "/3/movie/603"])
        #expect(result.details?.hasFullDetails == true)
        #expect(result.rich != nil)
    }

    @Test func aDetailPageWithARejectedIDCostsThreeRequests() async throws {
        let router = try matrixRouter()
        router.respond("/3/movie/999", status: 404, json: "{}")
        let (lookup, _, _) = try make(router)
        let identity = try matrix(id: 999)

        let result = try await lookup.resolve(identity, requiresFullDetails: true)

        #expect(router.paths == ["/3/movie/999", searchPath, "/3/movie/603"])
        #expect(result.rejectedProviderKey == identity.providerKey)
        #expect(result.details?.hasFullDetails == true)
    }

    /// Eine Teil-Zeile im Cache wird bei Detailbedarf über ihre bekannte Nummer vervollständigt — ohne Suche.
    @Test func aPartialRowInTheCacheNeedsOnlyTheDetailCall() async throws {
        let router = try matrixRouter()
        let (lookup, store, _) = try make(router)
        let identity = try matrix(id: nil)
        try await store.store(Fixture.details(603, full: false), searchKey: identity.searchKey)

        let result = try await lookup.resolve(identity, requiresFullDetails: true)

        #expect(router.paths == ["/3/movie/603"])
        #expect(result.details?.hasFullDetails == true)
        #expect(result.rich != nil)
        // Die Zeile ist danach vollständig; ein weiterer Besuch kostet nichts.
        _ = try await lookup.resolve(identity, requiresFullDetails: true)
        #expect(router.paths.count == 1)
    }

    @Test func aPartialRowSatisfiesATileWithoutAnyRequest() async throws {
        let router = TMDBRoutedTransport()
        let (lookup, store, _) = try make(router)
        let identity = try matrix(id: nil)
        try await store.store(Fixture.details(603, full: false), searchKey: identity.searchKey)

        let result = try await lookup.resolve(identity)

        #expect(result.details?.tmdbID == 603)
        #expect(router.urls.isEmpty)
    }

    @Test func aFullFetchWithoutTheCacheStoresTheRowAndTheNextTileNeedsNothing() async throws {
        let router = try matrixRouter()
        let (lookup, _, _) = try make(router)

        _ = try await lookup.resolve(try matrix(id: 603), requiresFullDetails: true)
        let count = router.urls.count
        let tile = try await lookup.resolve(try matrix(id: 603))

        #expect(tile.details?.hasFullDetails == true)
        #expect(router.urls.count == count)
    }

    @Test func theDetailTitleIsTheMainKeyAndTheCatalogNameTheAlternate() async throws {
        let router = try matrixRouter()
        let (lookup, store, _) = try make(router)
        let grid = try Fixture.identity("Matrix (1999) 4K", .movie, id: nil)

        let result = try await lookup.resolve(grid, detailTitle: "The Matrix", year: 1999)

        #expect(result.details?.tmdbID == 603)
        #expect(router.urls.first?.tmdbQuery["query"] == "The Matrix")
        #expect(router.urls.first?.tmdbQuery["year"] == nil, "Der Lookup schickt kein Jahr; es wählt nur lokal.")
        #expect(router.urls.first?.tmdbQuery["first_air_date_year"] == nil)
        // Beide Namen führen später zur Zeile.
        #expect(try await store.cached(grid, contentLanguage: .german)?.tmdbID == 603)
        #expect(try await store.cached(
            try Fixture.identity("The Matrix", .movie, id: nil),
            nameKey: TitleSearchKey.make(title: "The Matrix", mediaType: .movie, year: 1999),
            contentLanguage: .german
        )?.tmdbID == 603)
    }

    @Test func aSeriesLookupUsesTheSeriesEndpoints() async throws {
        let router = TMDBRoutedTransport()
        router.respond("/3/tv/1396", data: try tmdbFixture("tmdb2-tv-full"))
        let (lookup, _, _) = try make(router)

        let result = try await lookup.resolve(try Fixture.identity("Breaking Bad", .tv, id: 1396), requiresFullDetails: true)

        #expect(router.paths == ["/3/tv/1396"])
        #expect(result.details?.mediaType == .tv)
        #expect(result.rich?.ageRating == "16")
    }

    @Test func anAmbiguousSearchIsNoMatchAndCachesNothing() async throws {
        let router = TMDBRoutedTransport()
        router.respond(searchPath, json: """
        {"results":[{"id":1,"title":"Dune","release_date":"1984-12-14"},{"id":2,"title":"Dune","release_date":"2021-09-15"}]}
        """)
        let (lookup, _, container) = try make(router)

        let result = try await lookup.resolve(try Fixture.identity("Dune", .movie, id: nil))

        #expect(result.details == nil)
        #expect(result.quality == nil)
        #expect(try rowCount(container) == 0)
    }
}
