import Foundation
import SwiftData
import Testing
import IPTVModels
@testable import IPTVMetadata

/// Grundregeln des `TMDBTitleStore` (B-902, Plan 6.1): Round-Trip, Leseregel, Haltbarkeit, Upsert,
/// Teil- gegen Volldetails, Sprachwechsel.
@Suite struct TMDBTitleStoreTests {
    private typealias Fixture = TMDBStoreFixture
    private let day: TimeInterval = 24 * 60 * 60

    private func rowCount(_ container: ModelContainer) throws -> Int {
        try ModelContext(container).fetchCount(FetchDescriptor<CachedTMDBTitle>())
    }

    // MARK: - Round-Trip, Haltbarkeit

    @Test func storeThenCachedRoundtripsEveryColumn() async throws {
        let (store, _) = try Fixture.makeStore()
        let identity = try Fixture.identity(id: 603)
        try await store.store(Fixture.details(), searchKey: identity.searchKey)

        let cached = try #require(try await store.cached(identity, contentLanguage: .german))

        #expect(cached == Fixture.details())
        #expect(cached.imdbID == "tt0133093")
        #expect(cached.matchedTitle == "Matrix")
        #expect(cached.matchedOriginalTitle == "The Matrix")
        #expect(cached.voteCount == 25_000)
    }

    @Test func nothingStoredIsNoHit() async throws {
        let (store, _) = try Fixture.makeStore()
        #expect(try await store.cached(try Fixture.identity(id: 603)) == nil)
        #expect(try await store.cached(try Fixture.identity()) == nil)
    }

    @Test func rowsOlderThanThirtyDaysAreNoHit() async throws {
        let (store, _) = try Fixture.makeStore()
        let identity = try Fixture.identity(id: 603)
        let now = Date()
        try await store.store(Fixture.details(), fetchedAt: now.addingTimeInterval(-31 * day))
        #expect(try await store.cached(identity, now: now, contentLanguage: .german) == nil)
    }

    @Test func rowsWithinThirtyDaysAreStillReturned() async throws {
        let (store, _) = try Fixture.makeStore()
        let identity = try Fixture.identity(id: 603)
        let now = Date()
        try await store.store(Fixture.details(), fetchedAt: now.addingTimeInterval(-29 * day))
        #expect(try await store.cached(identity, now: now, contentLanguage: .german) != nil)
    }

    @Test func theLimitItselfStillCounts() async throws {
        let (store, _) = try Fixture.makeStore()
        let identity = try Fixture.identity(id: 603)
        let now = Date()
        try await store.store(Fixture.details(), fetchedAt: now.addingTimeInterval(-TMDBTitleStore.defaultMaxAge))
        #expect(try await store.cached(identity, now: now, contentLanguage: .german) != nil)
    }

    @Test func nameRowsExpireLikeIDRows() async throws {
        let (store, _) = try Fixture.makeStore()
        let identity = try Fixture.identity()
        try await store.store(
            Fixture.details(), searchKey: identity.searchKey, fetchedAt: Date(timeIntervalSinceNow: -40 * day)
        )
        #expect(try await store.cached(identity, contentLanguage: .german) == nil)
    }

    @Test func aCustomMaxAgeIsHonoured() async throws {
        let (store, _) = try Fixture.makeStore()
        let identity = try Fixture.identity(id: 603)
        let now = Date()
        try await store.store(Fixture.details(), fetchedAt: now.addingTimeInterval(-2 * day))
        #expect(try await store.cached(identity, maxAge: day, now: now, contentLanguage: .german) == nil)
        #expect(try await store.cached(identity, maxAge: 3 * day, now: now, contentLanguage: .german) != nil)
    }

    // MARK: - Upsert, Medienart

    @Test func upsertDoesNotCreateDuplicates() async throws {
        let (store, container) = try Fixture.makeStore()
        try await store.store(Fixture.details())
        try await store.store(Fixture.details(plotDeu: "Aktualisierter Plot"))

        let cached = try await store.cached(try Fixture.identity(id: 603), contentLanguage: .german)
        #expect(cached?.plotDeu == "Aktualisierter Plot")
        #expect(try rowCount(container) == 1)
    }

    @Test func movieAndSeriesWithTheSameNumberAreIndependent() async throws {
        let (store, container) = try Fixture.makeStore()
        try await store.store(Fixture.details(42, mediaType: .movie, plotDeu: "Film"))
        try await store.store(Fixture.details(42, mediaType: .tv, plotDeu: "Serie"))

        #expect(try await store.cached(try Fixture.identity("Egal", .movie, id: 42), contentLanguage: .german)?.plotDeu == "Film")
        #expect(try await store.cached(try Fixture.identity("Egal", .tv, id: 42), contentLanguage: .german)?.plotDeu == "Serie")
        #expect(try rowCount(container) == 2)
    }

    @Test func aNonPositiveNumberIsNeverStored() async throws {
        let (store, container) = try Fixture.makeStore()
        try await store.store(Fixture.details(0))
        try await store.store(Fixture.details(-5))
        #expect(try rowCount(container) == 0)
    }

    // MARK: - Leseregel

    /// Mit Kennung zählt ausschließlich die Zeile dieser Kennung — nie die Namenszeile.
    @Test func withAProviderIDTheNameRowIsNeverUsed() async throws {
        let (store, _) = try Fixture.makeStore()
        let byName = try Fixture.identity()
        try await store.store(Fixture.details(603), searchKey: byName.searchKey)

        let otherID = try Fixture.identity(id: 604)

        #expect(try await store.cached(otherID, contentLanguage: .german) == nil,
                "Kennung 604 darf die unter dem Namen gespeicherte Zeile 603 nicht bekommen.")
        #expect(try await store.cached(byName, contentLanguage: .german)?.tmdbID == 603)
    }

    @Test func withAProviderIDTheRowIsFoundWithoutAnyName() async throws {
        let (store, _) = try Fixture.makeStore()
        try await store.store(Fixture.details(603))
        #expect(try await store.cached(try Fixture.identity("Ganz Anderer Titel", id: 603), contentLanguage: .german)?.tmdbID == 603)
    }

    @Test func theProviderIDRowRespectsTheMediaType() async throws {
        let (store, _) = try Fixture.makeStore()
        try await store.store(Fixture.details(603, mediaType: .movie))
        #expect(try await store.cached(try Fixture.identity("The Matrix", .tv, id: 603), contentLanguage: .german) == nil)
    }

    @Test func withoutAnIDTheNewestNameRowWins() async throws {
        let (store, _) = try Fixture.makeStore()
        let identity = try Fixture.identity()
        let now = Date()
        try await store.store(Fixture.details(1, plotDeu: "Alt"), searchKey: identity.searchKey, fetchedAt: now.addingTimeInterval(-100))
        try await store.store(Fixture.details(2, plotDeu: "Neu"), searchKey: identity.searchKey, fetchedAt: now.addingTimeInterval(-10))

        #expect(try await store.cached(identity, now: now, contentLanguage: .german)?.tmdbID == 2)
    }

    @Test func aTieInTimeTakesTheSmallestNumber() async throws {
        let (store, _) = try Fixture.makeStore()
        let identity = try Fixture.identity()
        let moment = Date()
        try await store.store(Fixture.details(9), searchKey: identity.searchKey, fetchedAt: moment)
        try await store.store(Fixture.details(4), searchKey: identity.searchKey, fetchedAt: moment)

        #expect(try await store.cached(identity, now: moment, contentLanguage: .german)?.tmdbID == 4)
    }

    @Test func theAlternateNameFindsTheRowToo() async throws {
        let (store, _) = try Fixture.makeStore()
        let grid = try Fixture.identity("Matrix (1999)")
        let detail = try Fixture.identity("The Matrix")
        try await store.store(Fixture.details(), searchKey: detail.searchKey, alternateSearchKey: grid.searchKey)

        #expect(try await store.cached(grid, contentLanguage: .german)?.tmdbID == 603)
        #expect(try await store.cached(detail, contentLanguage: .german)?.tmdbID == 603)
    }

    @Test func anExplicitNameKeyOverridesTheIdentityName() async throws {
        let (store, _) = try Fixture.makeStore()
        let identity = try Fixture.identity("The Matrix")
        try await store.store(Fixture.details(), searchKey: "movie|matrix|1999")

        #expect(try await store.cached(identity, nameKey: "movie|matrix|1999", contentLanguage: .german)?.tmdbID == 603)
        #expect(try await store.cached(identity, contentLanguage: .german) == nil)
    }

    @Test func theMostRecentlyConfirmedNameWins() async throws {
        let (store, _) = try Fixture.makeStore()
        let first = try Fixture.identity("Erster Name")
        let second = try Fixture.identity("Zweiter Name")
        try await store.store(Fixture.details(), searchKey: first.searchKey)
        try await store.store(Fixture.details(), searchKey: second.searchKey)

        #expect(try await store.cached(second, contentLanguage: .german)?.tmdbID == 603)
        #expect(try await store.cached(first, contentLanguage: .german) == nil, "Der verdrängte Name löst neu auf.")
    }

    @Test func storingWithoutANameKeepsTheExistingOne() async throws {
        let (store, _) = try Fixture.makeStore()
        let identity = try Fixture.identity()
        try await store.store(Fixture.details(), searchKey: identity.searchKey)
        try await store.store(Fixture.details(plotDeu: "Neuer Text"))

        #expect(try await store.cached(identity, contentLanguage: .german)?.plotDeu == "Neuer Text")
    }

    @Test func attachSearchKeyIsFirstWins() async throws {
        let (store, _) = try Fixture.makeStore()
        let byID = try Fixture.identity("Name A", id: 603)
        let other = try Fixture.identity("Name B")
        try await store.store(Fixture.details())

        try await store.attachSearchKey(tmdbID: 603, mediaType: .movie, searchKey: byID.searchKey)
        try await store.attachSearchKey(tmdbID: 603, mediaType: .movie, searchKey: other.searchKey)

        #expect(try await store.cached(byID.droppingProviderID, contentLanguage: .german)?.tmdbID == 603)
        #expect(try await store.cached(other, contentLanguage: .german) == nil, "Ein vorhandener Name wird nie überschrieben.")
    }

    @Test func attachSearchKeyFillsTheAlternateNameOnce() async throws {
        let (store, _) = try Fixture.makeStore()
        let primary = try Fixture.identity("Name A")
        let alternate = try Fixture.identity("Name B")
        try await store.store(Fixture.details(), searchKey: primary.searchKey)

        try await store.attachSearchKey(
            tmdbID: 603, mediaType: .movie, searchKey: primary.searchKey, alternateSearchKey: alternate.searchKey
        )

        #expect(try await store.cached(alternate, contentLanguage: .german)?.tmdbID == 603)
    }

    @Test func attachSearchKeyOnAMissingRowDoesNothing() async throws {
        let (store, container) = try Fixture.makeStore()
        try await store.attachSearchKey(tmdbID: 99, mediaType: .movie, searchKey: "x")
        #expect(try rowCount(container) == 0)
    }
}
