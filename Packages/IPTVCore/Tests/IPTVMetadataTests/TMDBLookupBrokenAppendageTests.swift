import Foundation
import SwiftData
import Testing
import IPTVModels
@testable import IPTVMetadata

/// Kaputte Anhänge des Detailabrufs gelten im Lookup als Fehler und schreiben nichts.
@Suite struct TMDBLookupBrokenAppendageTests {
    private typealias Fixture = TMDBStoreFixture

    private let day: TimeInterval = 24 * 60 * 60

    // Ein Wegwerf-Tupel, das jeder Test sofort zerlegt; ein eigener Typ brächte hier nur Rauschen.
    // swiftlint:disable large_tuple
    private func make(
        _ router: TMDBRoutedTransport
    ) throws -> (lookup: TMDBLookup, store: TMDBTitleStore, container: ModelContainer) {
    // swiftlint:enable large_tuple
        let (store, container) = try Fixture.makeStore()
        let access = TMDBAccess.test(router, gate: .test(defaultThrottlePause: .milliseconds(10)))
        return (TMDBLookup(access: access, store: store), store, container)
    }

    private func matrix(id: Int?) throws -> EnrichmentIdentity { try Fixture.identity("The Matrix", .movie, id: id) }

    private func titleRows(_ container: ModelContainer) throws -> [CachedTMDBTitle] {
        try ModelContext(container).fetch(FetchDescriptor<CachedTMDBTitle>(sortBy: [SortDescriptor(\.tmdbID)]))
    }

    private func snapshot(_ container: ModelContainer) throws -> [String] {
        try titleRows(container).map {
            "\($0.tmdbID)|\($0.fetchedAt.timeIntervalSince1970)|\($0.hasFullDetails)|\($0.plotDeu ?? "-")|\($0.richPayload?.count ?? 0)"
        }
    }

    @Test(arguments: [("translations", "kaputt"), ("credits", "kaputt")])
    func aBrokenAppendageStoresNothingOnAColdCache(_ key: String, _ value: String) async throws {
        let router = TMDBRoutedTransport()
        router.respond("/3/movie/603", data: try tmdbFixtureObject("tmdb2-movie-full") { $0[key] = value })
        let (lookup, _, container) = try make(router)

        await #expect(throws: TMDBError.badResponse) {
            try await lookup.resolve(try matrix(id: 603), requiresFullDetails: true)
        }
        #expect(try titleRows(container).isEmpty)
    }

    @Test(arguments: [("translations", "kaputt"), ("credits", "kaputt")])
    func aBrokenAppendageKeepsTheExistingPartialRow(_ key: String, _ value: String) async throws {
        let router = TMDBRoutedTransport()
        router.respond("/3/movie/603", data: try tmdbFixtureObject("tmdb2-movie-full") { $0[key] = value })
        let (lookup, store, container) = try make(router)
        let identity = try matrix(id: nil)
        try await store.store(
            Fixture.details(603, full: false), searchKey: identity.searchKey,
            fetchedAt: Date(timeIntervalSinceNow: -2 * day)
        )
        let before = try snapshot(container)

        let result = try await lookup.resolve(identity, requiresFullDetails: true)

        #expect(result.completionError == .badResponse)
        #expect(result.details?.hasFullDetails == false)
        #expect(result.rich == nil)
        #expect(try snapshot(container) == before)
    }

    @Test func nullTranslationsSucceedThroughTheLookupAndAreStored() async throws {
        let router = TMDBRoutedTransport()
        router.respond("/3/movie/603", data: try tmdbFixtureObject("tmdb2-movie-full") { $0["translations"] = NSNull() })
        let (lookup, store, _) = try make(router)

        let result = try await lookup.resolve(try matrix(id: 603), requiresFullDetails: true)

        #expect(result.details?.hasFullDetails == true)
        #expect(result.completionError == nil)
        #expect(try await store.cached(try matrix(id: 603), contentLanguage: .german)?.hasFullDetails == true)
    }
}
