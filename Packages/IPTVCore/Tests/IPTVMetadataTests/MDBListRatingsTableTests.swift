import Foundation
import SwiftData
import Testing
import IPTVModels
import IPTVSync
@testable import IPTVMetadata

/// Lokaler Speicher der MDBList-Wertungen (B-909).
@Suite struct MDBListRatingsTableTests {
    private let sample = ExternalRatings(
        imdb: .init(value: 8.7, votes: 2_295_595), rottenTomatoes: 83, metacritic: 73, letterboxd: 4.2
    )

    /// Die Tabelle über einem **eigenen** Kontext (im Betrieb besitzt ihn allein `MDBListService`).
    private func makeStore() throws -> (store: MDBListRatingsTable, container: ModelContainer) {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        return (MDBListRatingsTable(context: ModelContext(container)), container)
    }

    private func rows(_ container: ModelContainer) throws -> [CachedMDBListRating] {
        try ModelContext(container).fetch(FetchDescriptor<CachedMDBListRating>())
    }

    // MARK: - Schreiben und Lesen

    @Test func nothingStoredIsNoHit() throws {
        let (store, _) = try makeStore()
        #expect(try store.cached(tmdbID: 603, mediaType: .movie) == nil)
    }

    @Test func storeThenCachedRoundtrips() throws {
        let (store, _) = try makeStore()
        let when = Date(timeIntervalSince1970: 1_800_000_000)
        try store.store(sample, tmdbID: 603, mediaType: .movie, fetchedAt: when)

        let stored = try #require(try store.cached(tmdbID: 603, mediaType: .movie))
        #expect(stored == MDBListStoredRatings(ratings: sample, fetchedAt: when, isUnknown: false))
    }

    @Test func theUnknownMarkerIsStoredAndRead() throws {
        let (store, _) = try makeStore()
        let when = Date(timeIntervalSince1970: 1_800_000_000)
        try store.storeUnknown(tmdbID: 42, mediaType: .tv, fetchedAt: when)

        let stored = try #require(try store.cached(tmdbID: 42, mediaType: .tv))
        #expect(stored == MDBListStoredRatings(ratings: nil, fetchedAt: when, isUnknown: true))
    }

    @Test func unknownReplacesRatingsAndRatingsReplaceUnknown() throws {
        let (store, container) = try makeStore()
        try store.store(sample, tmdbID: 7, mediaType: .movie)
        try store.storeUnknown(tmdbID: 7, mediaType: .movie)
        #expect(try store.cached(tmdbID: 7, mediaType: .movie)?.isUnknown == true)
        #expect(try store.cached(tmdbID: 7, mediaType: .movie)?.ratings == nil)

        try store.store(sample, tmdbID: 7, mediaType: .movie)
        let stored = try #require(try store.cached(tmdbID: 7, mediaType: .movie))
        #expect(!stored.isUnknown)
        #expect(stored.ratings == sample)
        #expect(try rows(container).count == 1)
    }

    @Test func aMovieAndASeriesWithTheSameNumberStaySeparate() throws {
        let (store, container) = try makeStore()
        let series = ExternalRatings(imdb: .init(value: 9.0))
        try store.store(sample, tmdbID: 100, mediaType: .movie)
        try store.store(series, tmdbID: 100, mediaType: .tv)

        #expect(try store.cached(tmdbID: 100, mediaType: .movie)?.ratings == sample)
        #expect(try store.cached(tmdbID: 100, mediaType: .tv)?.ratings == series)
        #expect(try rows(container).count == 2)
    }

    @Test func writingTwiceYieldsOneRowWithTheLatestValues() throws {
        let (store, container) = try makeStore()
        try store.store(sample, tmdbID: 603, mediaType: .movie, fetchedAt: Date(timeIntervalSince1970: 1))
        let newer = ExternalRatings(metacritic: 50)
        try store.store(newer, tmdbID: 603, mediaType: .movie, fetchedAt: Date(timeIntervalSince1970: 2))

        #expect(try rows(container).count == 1)
        let stored = try #require(try store.cached(tmdbID: 603, mediaType: .movie))
        #expect(stored.ratings == newer)
        #expect(stored.fetchedAt == Date(timeIntervalSince1970: 2))
    }

    @Test func invalidIDsAreNotStored() throws {
        let (store, container) = try makeStore()
        try store.store(sample, tmdbID: 0, mediaType: .movie)
        try store.storeUnknown(tmdbID: -3, mediaType: .tv)
        #expect(try rows(container).isEmpty)
    }

    @Test func emptyRatingsAreStoredAsTheyAre() throws {
        let (store, _) = try makeStore()
        try store.store(ExternalRatings(), tmdbID: 5, mediaType: .movie)
        let stored = try #require(try store.cached(tmdbID: 5, mediaType: .movie))
        #expect(stored.ratings?.isEmpty == true)
        #expect(!stored.isUnknown)
    }

    // MARK: - Nutzlast

    @Test func anUnknownPayloadVersionCountsAsNotPresent() throws {
        let (store, container) = try makeStore()
        try store.store(sample, tmdbID: 603, mediaType: .movie)
        let context = ModelContext(container)
        let row = try #require(try context.fetch(FetchDescriptor<CachedMDBListRating>()).first)
        row.payloadVersion = MDBListRatingsTable.payloadVersion + 1
        try context.save()

        #expect(try store.cached(tmdbID: 603, mediaType: .movie) == nil)
    }

    @Test func corruptOrMissingPayloadCountsAsNotPresent() throws {
        let (store, container) = try makeStore()
        let context = ModelContext(container)
        context.insert(CachedMDBListRating(
            tmdbID: 1, mediaTypeRawValue: "movie", payload: Data("kaputt".utf8),
            payloadVersion: MDBListRatingsTable.payloadVersion
        ))
        context.insert(CachedMDBListRating(
            tmdbID: 2, mediaTypeRawValue: "movie", payload: nil, payloadVersion: MDBListRatingsTable.payloadVersion
        ))
        try context.save()

        #expect(try store.cached(tmdbID: 1, mediaType: .movie) == nil)
        #expect(try store.cached(tmdbID: 2, mediaType: .movie) == nil)
    }

    // MARK: - Zeilendeckel, Löschen

    @Test func theRowLimitIsTwoThousand() {
        #expect(MDBListRatingsTable.rowLimit == 2_000)
    }

    @Test func overTheLimitTheOldestRowsAreDeleted() throws {
        let (store, container) = try makeStore()
        let limit = MDBListRatingsTable.rowLimit
        let context = ModelContext(container)
        for index in 1...limit {
            context.insert(CachedMDBListRating(
                tmdbID: index, mediaTypeRawValue: "movie", payload: Data("{}".utf8),
                payloadVersion: MDBListRatingsTable.payloadVersion,
                fetchedAt: Date(timeIntervalSince1970: 1_000 + TimeInterval(index))
            ))
        }
        try context.save()

        try store.store(sample, tmdbID: 99_999, mediaType: .movie, fetchedAt: Date(timeIntervalSince1970: 9_000_000))
        try store.store(sample, tmdbID: 99_998, mediaType: .tv, fetchedAt: Date(timeIntervalSince1970: 9_000_001))

        let remaining = try rows(container)
        #expect(remaining.count == limit)
        let ids = Set(remaining.map(\.tmdbID))
        #expect(!ids.contains(1) && !ids.contains(2), "die ältesten zwei sind weg")
        #expect(ids.contains(3))
        #expect(ids.contains(99_999) && ids.contains(99_998))
    }

    @Test func atTheLimitNothingIsDeleted() throws {
        let (store, container) = try makeStore()
        let limit = MDBListRatingsTable.rowLimit
        let context = ModelContext(container)
        for index in 1..<limit {
            context.insert(CachedMDBListRating(tmdbID: index, mediaTypeRawValue: "movie", payload: Data("{}".utf8), payloadVersion: 1))
        }
        try context.save()
        try store.store(sample, tmdbID: 50_000, mediaType: .movie)
        #expect(try rows(container).count == limit)
    }

    @Test func removeAllEmptiesTheTable() throws {
        let (store, container) = try makeStore()
        let context = ModelContext(container)
        for index in 1...(MDBListRatingsTable.trimBatchSize + 25) {
            context.insert(CachedMDBListRating(tmdbID: index, mediaTypeRawValue: "tv", payload: Data("{}".utf8), payloadVersion: 1))
        }
        try context.save()

        try store.removeAll()

        #expect(try rows(container).isEmpty)
        #expect(try store.cached(tmdbID: 1, mediaType: .tv) == nil)
        try store.removeAll()
    }

    // MARK: - Reset-Sperre

    private func engagedGate() -> ActivityQuiesce {
        let gate = ActivityQuiesce()
        gate.engage()
        return gate
    }

    @Test func writingDuringAResetIsRefusedAndLeavesNothingBehind() throws {
        let (store, container) = try makeStore()
        ActivityQuiesce.$current.withValue(engagedGate()) {
            #expect(throws: ActivityQuiesced.self) {
                try store.store(sample, tmdbID: 603, mediaType: .movie)
            }
            #expect(throws: ActivityQuiesced.self) {
                try store.storeUnknown(tmdbID: 604, mediaType: .movie)
            }
        }
        #expect(try rows(container).isEmpty)
        // Die abgewiesene Zeile liegt auch nicht im Kontext des Aktors und wird später nicht festgeschrieben.
        try store.store(sample, tmdbID: 700, mediaType: .movie)
        #expect(try rows(container).map(\.tmdbID) == [700])
    }

    @Test func removingAllDuringAResetIsRefused() throws {
        let (store, container) = try makeStore()
        try store.store(sample, tmdbID: 603, mediaType: .movie)
        ActivityQuiesce.$current.withValue(engagedGate()) {
            #expect(throws: ActivityQuiesced.self) { try store.removeAll() }
        }
        #expect(try rows(container).count == 1)
    }
}
