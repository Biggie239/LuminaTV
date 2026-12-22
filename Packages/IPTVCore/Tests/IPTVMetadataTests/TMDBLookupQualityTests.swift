import Foundation
import SwiftData
import Testing
import IPTVModels
@testable import IPTVMetadata

/// Güte der Zuordnung im Lookup (B-902, Plan 5.2): Resolution und Abnahmefälle.
@Suite struct TMDBLookupQualityTests {
    private typealias Fixture = TMDBStoreFixture

    private let searchPath = "/3/search/movie"

    private func matrixRouter() throws -> TMDBRoutedTransport {
        let router = TMDBRoutedTransport()
        router.respond("/3/search/movie", data: try tmdbFixture("tmdb2-search-movie"))
        router.respond("/3/movie/603", data: try tmdbFixture("tmdb2-movie-full"))
        return router
    }

    // Ein Wegwerf-Tupel, das jeder Test sofort zerlegt; ein eigener Typ brächte hier nur Rauschen.
    // swiftlint:disable large_tuple
    private func make(
        _ router: TMDBRoutedTransport
    ) throws -> (lookup: TMDBLookup, store: TMDBTitleStore, container: ModelContainer) {
    // swiftlint:enable large_tuple
        let (store, container) = try Fixture.makeStore()
        return (TMDBLookup(access: .test(router), store: store), store, container)
    }

    private func matrix(id: Int? = 603) throws -> EnrichmentIdentity {
        try Fixture.identity("The Matrix", .movie, id: id)
    }

    private func rowCount(_ container: ModelContainer) throws -> Int {
        try ModelContext(container).fetchCount(FetchDescriptor<CachedTMDBTitle>())
    }

    // MARK: - Güte in der Resolution

    @Test func theQualityOfAProviderIDHitIsTrusted() async throws {
        let (lookup, _, _) = try make(try matrixRouter())
        #expect(try await lookup.resolve(try matrix(id: 603)).quality == .trusted)
    }

    @Test func theQualityOfANameHitWithoutAYearIsWeak() async throws {
        let (lookup, _, _) = try make(try matrixRouter())
        #expect(try await lookup.resolve(try matrix(id: nil)).quality == .weak)
    }

    @Test func theQualityOfANameHitWithAMatchingYearIsTrusted() async throws {
        let (lookup, _, _) = try make(try matrixRouter())
        #expect(try await lookup.resolve(try matrix(id: nil), year: 1999).quality == .trusted)
    }

    @Test func theQualityOfANameHitWithAClearlyDifferentYearIsWeak() async throws {
        let router = TMDBRoutedTransport()
        router.respond(searchPath, json: #"{"results":[{"id":5,"title":"Dune","release_date":"1984-12-14"}]}"#)
        let (lookup, _, _) = try make(router)

        // Der Matcher nimmt den Einzeltreffer an, die Güte stuft ihn zurück.
        let result = try await lookup.resolve(try Fixture.identity("Dune", .movie, id: nil), year: 2021)

        #expect(result.details?.tmdbID == 5)
        #expect(result.quality == .weak)
    }

    /// Nach einer Zurückweisung zählt die Kennung nicht mehr — auch nicht, wenn die gefundene Nummer zufällig gleich ist.
    @Test func aRejectedIDDoesNotMakeTheNameHitTrusted() async throws {
        let router = try matrixRouter()
        router.respond("/3/movie/999", status: 404, json: "{}")
        let (lookup, _, _) = try make(router)

        let result = try await lookup.resolve(try matrix(id: 999))

        #expect(result.details?.tmdbID == 603)
        #expect(result.quality == .weak)
    }

    // MARK: - Abnahmefälle Plan 5.2

    /// Besuchsreihenfolge 1: erst Kennung, dann Name. Beide Zeilen derselben Zeile, je eigene Güte.
    @Test func visitingByIDThenByNameKeepsEachEntrysOwnQuality() async throws {
        let (lookup, _, _) = try make(try matrixRouter())

        let first = try await lookup.resolve(try matrix(id: 603))
        let second = try await lookup.resolve(try matrix(id: nil))

        #expect(first.details?.tmdbID == 603)
        #expect(second.details?.tmdbID == 603)
        #expect(first.quality == .trusted)
        #expect(second.quality == .weak, "Der Namens-Treffer erbt nicht die Stufe des Kennungs-Treffers.")
    }

    /// Besuchsreihenfolge 2: erst Name, dann Kennung — dasselbe Ergebnis.
    @Test func visitingByNameThenByIDGivesTheSameQualities() async throws {
        let (lookup, _, _) = try make(try matrixRouter())

        let first = try await lookup.resolve(try matrix(id: nil))
        let second = try await lookup.resolve(try matrix(id: 603))

        #expect(first.quality == .weak)
        #expect(second.quality == .trusted, "Die Kennung hebt den Eintrag, nicht die Zeile.")
    }

    /// Zwei Playlists mit demselben Werk: eine mit Kennung, eine ohne. Ein Abruf genügt, jede behält ihre Güte.
    @Test func twoPlaylistsWithTheSameWorkShareOneRowAndOneRequest() async throws {
        let router = try matrixRouter()
        let (lookup, _, container) = try make(router)

        let playlistA = try await lookup.resolve(try matrix(id: 603), year: 1999)
        let playlistB = try await lookup.resolve(try matrix(id: nil), year: nil)
        let playlistC = try await lookup.resolve(try matrix(id: nil), year: 1999)

        #expect(router.urls.count == 1)
        #expect(try rowCount(container) == 1)
        #expect(playlistA.quality == .trusted)
        #expect(playlistB.quality == .weak)
        #expect(playlistC.quality == .trusted)
        #expect([playlistA, playlistB, playlistC].allSatisfy { $0.details?.tmdbID == 603 })
    }

    /// Warmer Cache ohne Netz: Die Güte kommt aus Eintrag und Zeile, nicht aus dem Cache-Zustand.
    @Test func aWarmCacheWithoutNetworkGivesTheSameQualities() async throws {
        let (store, _) = try Fixture.makeStore()
        // Mit Jahr angefragt gilt der Jahres-Schlüssel (Dune 1984 gegen 2021) — hier als Zweitname hinterlegt.
        let yearKey = TitleSearchKey.make(title: "The Matrix", mediaType: .movie, year: 2000)
        try await store.store(
            Fixture.details(603, year: 1999), searchKey: try matrix().searchKey, alternateSearchKey: yearKey
        )
        let lookup = TMDBLookup(makeAccess: { nil }, store: store, language: .german)

        #expect(try await lookup.resolve(try matrix(id: 603)).quality == .trusted)
        #expect(try await lookup.resolve(try matrix(id: nil)).quality == .weak)
        #expect(try await lookup.resolve(try matrix(id: nil), year: 2000).quality == .trusted)
    }

    /// Auch eine Teil-Zeile ist ein gespeicherter Treffer — offline zählen ihre Bilder.
    @Test func cachedDetailsAnswersForPartialAndFullRows() async throws {
        let (lookup, store, _) = try make(TMDBRoutedTransport())
        let identity = try matrix(id: nil)

        #expect(await lookup.cachedDetails(identity) == nil)

        try await store.store(Fixture.details(603, full: false), searchKey: identity.searchKey)
        let partial = await lookup.cachedDetails(identity)
        #expect(partial?.details.hasFullDetails == false, "Die Teil-Zeile wird geliefert, als Teil-Zeile erkennbar.")

        let yearKey = TitleSearchKey.make(title: "The Matrix", mediaType: .movie, year: 1999)
        try await store.store(
            Fixture.details(603, full: true), searchKey: identity.searchKey, alternateSearchKey: yearKey
        )
        let withoutYear = await lookup.cachedDetails(identity)
        #expect(withoutYear?.details.hasFullDetails == true)
        #expect(withoutYear?.quality == .weak, "Ohne Kennung und ohne Jahr ist die Zuordnung schwach.")
        let withYear = await lookup.cachedDetails(identity, year: 1999)
        #expect(withYear?.details.hasFullDetails == true)
        #expect(withYear?.quality == .trusted)
    }
}
