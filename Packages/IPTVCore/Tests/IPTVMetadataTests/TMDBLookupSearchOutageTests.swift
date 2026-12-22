import Foundation
import SwiftData
import Testing
import IPTVModels
@testable import IPTVMetadata

/// Ein 404 des Suchendpunkts ist ein Dienstfehler, kein Werk-Fehltreffer (B-923): Der
/// Lookup wirft ihn, in Erst- und Zweitsuche, und speichert nichts.
@Suite struct TMDBLookupSearchOutageTests {
    private typealias Fixture = TMDBStoreFixture
    private typealias Bed = TMDBLoaderBed

    private static let germanName = "Zurück in die Zukunft"
    private static let notFoundBody = #"{"status_code":34,"success":false}"#

    private func make(
        _ router: TMDBRoutedTransport
    ) throws -> (lookup: TMDBLookup, container: ModelContainer) {
        let (store, container) = try Fixture.makeStore()
        let access = TMDBAccess.test(router, gate: .test(defaultThrottlePause: .milliseconds(10)), language: .english)
        return (TMDBLookup(access: access, store: store), container)
    }

    private func rowCount(_ container: ModelContainer) throws -> Int {
        try ModelContext(container).fetchCount(FetchDescriptor<CachedTMDBTitle>())
    }

    @Test func aFirstSearch404IsThrownNotAMiss() async throws {
        let router = TMDBRoutedTransport()
        router.respond("/3/search/movie", status: 404, json: Self.notFoundBody)
        let (lookup, container) = try make(router)

        await #expect(throws: TMDBError.badResponse) {
            try await lookup.resolve(try Fixture.identity("DE - \(Self.germanName)", .movie))
        }
        // Keine Zweitsuche, kein Abruf, nichts gespeichert, keine tote Nummer.
        #expect(router.count(prefix: "/3/search/movie") == 1)
        #expect(router.count(prefix: "/3/movie") == 0)
        #expect(try rowCount(container) == 0)
    }

    @Test func aSecondSearch404IsThrownNotAMiss() async throws {
        let router = TMDBRoutedTransport()
        router.route("/3/search/movie") { url in
            if url.tmdbQuery["language"] == "en-US" {
                return TMDBTransport.Response(statusCode: 200, data: Data(Bed.emptySearch.utf8), retryAfter: nil)
            }
            return TMDBTransport.Response(statusCode: 404, data: Data(Self.notFoundBody.utf8), retryAfter: nil)
        }
        let (lookup, container) = try make(router)

        await #expect(throws: TMDBError.badResponse) {
            try await lookup.resolve(try Fixture.identity("DE - \(Self.germanName)", .movie))
        }
        #expect(router.count(prefix: "/3/search/movie") == 2)
        #expect(router.count(prefix: "/3/movie") == 0)
        #expect(try rowCount(container) == 0)
    }
}
