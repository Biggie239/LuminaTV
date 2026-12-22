import Foundation
import SwiftData
import Testing
import IPTVModels
@testable import IPTVMetadata

/// Reiche Angaben im TMDB-Cache (B-902): eigene Haltbarkeit, Fassung, Bindung an die Quelle.
@Suite struct TMDBTitleStoreRichDetailTests {
    private let date = Date(timeIntervalSince1970: 1_800_000_000)
    private let day: TimeInterval = 24 * 60 * 60

    private var detail: TMDBRichDetail {
        TMDBRichDetail(
            cast: [.init(name: "A", character: "B", profileURL: "https://image.tmdb.org/t/p/w185/a.jpg")],
            director: "C", writers: ["D"], runtimeMinutes: 120, ageRating: "16", ageRatingRegion: "DE"
        )
    }

    @Test func aStoredPayloadComesBack() async throws {
        let (store, _) = try TMDBStoreFixture.makeStore()
        try await store.storeRichDetail(detail, tmdbID: 603, mediaType: .movie, sourceID: nil, fetchedAt: date)
        #expect(try await store.cachedRichDetail(tmdbID: 603, mediaType: .movie, sourceID: nil, now: date) == detail)
    }

    @Test func nothingStoredIsAMiss() async throws {
        let (store, _) = try TMDBStoreFixture.makeStore()
        #expect(try await store.cachedRichDetail(tmdbID: 603, mediaType: .movie, sourceID: nil, now: date) == nil)
    }

    @Test func anotherStoreSeesTheRefreshedPayload() async throws {
        let (first, container) = try TMDBStoreFixture.makeStore()
        let second = TMDBTitleStore.make(modelContainer: container)
        try await first.storeRichDetail(detail, tmdbID: 603, mediaType: .movie, sourceID: nil, fetchedAt: date)
        let changed = TMDBRichDetail(
            cast: [], director: "Neu", writers: [], runtimeMinutes: 125, ageRating: nil, ageRatingRegion: nil
        )
        try await second.storeRichDetail(
            changed, tmdbID: 603, mediaType: .movie, sourceID: nil, fetchedAt: date.addingTimeInterval(1)
        )
        #expect(try await first.cachedRichDetail(
            tmdbID: 603, mediaType: .movie, sourceID: nil, now: date.addingTimeInterval(2)
        ) == changed)
    }

    @Test func movieAndSeriesAreSeparate() async throws {
        let (store, _) = try TMDBStoreFixture.makeStore()
        try await store.storeRichDetail(detail, tmdbID: 603, mediaType: .movie, sourceID: nil, fetchedAt: date)
        #expect(try await store.cachedRichDetail(tmdbID: 603, mediaType: .tv, sourceID: nil, now: date) == nil)
    }

    @Test func theRegionIsOnlyKeptWithARating() {
        let none = TMDBRichDetail(
            cast: [], director: nil, writers: [], runtimeMinutes: nil, ageRating: nil, ageRatingRegion: "US"
        )
        #expect(none.ageRatingRegion == nil)
    }

    @Test func theRichPayloadHasItsOwnThirtyDayClock() async throws {
        let (store, _) = try TMDBStoreFixture.makeStore()
        try await store.storeRichDetail(detail, tmdbID: 603, mediaType: .movie, sourceID: nil, fetchedAt: date)
        // Ein frischer Titel-Schreibvorgang verlängert die Haltbarkeit der reichen Angaben nicht.
        try await store.store(TMDBStoreFixture.details(), fetchedAt: date.addingTimeInterval(40 * day))

        let limit = date.addingTimeInterval(30 * day)
        #expect(try await store.cachedRichDetail(tmdbID: 603, mediaType: .movie, sourceID: nil, now: limit) == detail)
        #expect(try await store.cachedRichDetail(
            tmdbID: 603, mediaType: .movie, sourceID: nil, now: limit.addingTimeInterval(1)
        ) == nil)
    }

    @Test func aTitleWriteDoesNotWipeTheRichPayload() async throws {
        let (store, _) = try TMDBStoreFixture.makeStore()
        try await store.store(TMDBStoreFixture.details(), fetchedAt: date)
        try await store.storeRichDetail(detail, tmdbID: 603, mediaType: .movie, sourceID: nil, fetchedAt: date)
        try await store.store(TMDBStoreFixture.details(plotDeu: "Neu", full: true), fetchedAt: date.addingTimeInterval(1))

        #expect(try await store.cachedRichDetail(tmdbID: 603, mediaType: .movie, sourceID: nil, now: date) == detail)
    }

    @Test func storingTheRichPayloadLeavesTheTitleColumnsAlone() async throws {
        let (store, _) = try TMDBStoreFixture.makeStore()
        try await store.store(TMDBStoreFixture.details(plotDeu: "Titel-Text"), fetchedAt: date)
        try await store.storeRichDetail(detail, tmdbID: 603, mediaType: .movie, sourceID: nil, fetchedAt: date)

        let cached = try await store.cached(
            try TMDBStoreFixture.identity(id: 603), now: date, contentLanguage: .german
        )
        #expect(cached?.plotDeu == "Titel-Text")
    }

    @Test func aPayloadFromTheFutureIsAMiss() async throws {
        let (store, _) = try TMDBStoreFixture.makeStore()
        try await store.storeRichDetail(detail, tmdbID: 603, mediaType: .movie, sourceID: nil, fetchedAt: date)
        #expect(try await store.cachedRichDetail(
            tmdbID: 603, mediaType: .movie, sourceID: nil, now: date.addingTimeInterval(-1)
        ) == nil)
    }

    @Test(arguments: [false, true])
    @MainActor func anInvalidPayloadIsAMiss(_ oldVersion: Bool) async throws {
        let (store, container) = try TMDBStoreFixture.makeStore()
        let context = ModelContext(container)
        let row = CachedTMDBTitle(tmdbID: 603, mediaTypeRawValue: "movie")
        row.richPayload = oldVersion
            ? try JSONEncoder().encode(TMDBTitleStore.RichPayload(
                version: TMDBTitleStore.richPayloadVersion - 1, fetchedAt: date, detail: detail
            ))
            : Data("kaputt".utf8)
        context.insert(row)
        try context.save()
        #expect(try await store.cachedRichDetail(tmdbID: 603, mediaType: .movie, sourceID: nil, now: date) == nil)
    }

    @Test func theCurrentVersionRoundtripsThroughTheRowColumn() async throws {
        let (store, container) = try TMDBStoreFixture.makeStore()
        try await store.storeRichDetail(detail, tmdbID: 603, mediaType: .movie, sourceID: nil, fetchedAt: date)

        let row = try #require(try ModelContext(container).fetch(FetchDescriptor<CachedTMDBTitle>()).first)
        let payload = try JSONDecoder().decode(TMDBTitleStore.RichPayload.self, from: try #require(row.richPayload))
        #expect(payload.version == TMDBTitleStore.richPayloadVersion)
        #expect(payload.fetchedAt == date)
        #expect(payload.detail == detail)
    }

    @Test func anOlderFetchNeverReplacesANewerPayload() async throws {
        let (store, _) = try TMDBStoreFixture.makeStore()
        let newer = TMDBRichDetail(
            cast: [], director: "Neuer", writers: [], runtimeMinutes: nil, ageRating: nil, ageRatingRegion: nil
        )
        try await store.storeRichDetail(newer, tmdbID: 603, mediaType: .movie, sourceID: nil, fetchedAt: date.addingTimeInterval(10))
        let applied = try await store.storeRichDetail(
            detail, tmdbID: 603, mediaType: .movie, sourceID: nil, fetchedAt: date
        )

        #expect(applied, "Der überholte Abruf ist kein Quellenfehler; er wird nur nicht gespeichert.")
        #expect(try await store.cachedRichDetail(
            tmdbID: 603, mediaType: .movie, sourceID: nil, now: date.addingTimeInterval(20)
        ) == newer)
    }

    /// Bindung an `CachedSourceMeta.lastRefreshedAt`: Eine spätere Quellen-Aktualisierung macht den Stand
    /// ungültig; ein davor gestarteter Abruf darf ihn nicht wieder anlegen.
    @Test @MainActor func theSourceRefreshInvalidatesAndSharedTitlesDoNotPingPong() async throws {
        let (store, container) = try TMDBStoreFixture.makeStore()
        let sourceA = UUID(), sourceB = UUID()
        let context = ModelContext(container)
        let meta = CachedSourceMeta(sourceID: sourceA, lastRefreshedAt: date.addingTimeInterval(-10))
        context.insert(meta)
        try context.save()

        try await store.storeRichDetail(detail, tmdbID: 603, mediaType: .movie, sourceID: sourceA, fetchedAt: date)
        // Quelle B kennt keine Aktualisierung: Der nach A geholte Stand bedient auch B.
        #expect(try await store.cachedRichDetail(tmdbID: 603, mediaType: .movie, sourceID: sourceB, now: date) == detail)

        meta.lastRefreshedAt = date.addingTimeInterval(10)
        try context.save()
        let later = date.addingTimeInterval(20)
        #expect(try await store.cachedRichDetail(tmdbID: 603, mediaType: .movie, sourceID: sourceA, now: later) == nil)
        #expect(try await store.cachedRichDetail(tmdbID: 603, mediaType: .movie, sourceID: sourceB, now: later) == detail)

        // Ein vor der Aktualisierung gestarteter Abruf wird verworfen und meldet das.
        let applied = try await store.storeRichDetail(
            detail, tmdbID: 603, mediaType: .movie, sourceID: sourceA, fetchedAt: date
        )
        #expect(applied == false)
        #expect(try await store.cachedRichDetail(tmdbID: 603, mediaType: .movie, sourceID: sourceA, now: later) == nil)

        try await store.storeRichDetail(detail, tmdbID: 603, mediaType: .movie, sourceID: sourceA, fetchedAt: later)
        #expect(try await store.cachedRichDetail(tmdbID: 603, mediaType: .movie, sourceID: sourceA, now: later) == detail)
        #expect(try await store.cachedRichDetail(tmdbID: 603, mediaType: .movie, sourceID: sourceB, now: later) == detail)
    }

    @Test func aRefreshExactlyAtTheFetchTimeKeepsThePayload() async throws {
        let (store, container) = try TMDBStoreFixture.makeStore()
        let source = UUID()
        let context = ModelContext(container)
        context.insert(CachedSourceMeta(sourceID: source, lastRefreshedAt: date))
        try context.save()

        try await store.storeRichDetail(detail, tmdbID: 603, mediaType: .movie, sourceID: source, fetchedAt: date)
        #expect(try await store.cachedRichDetail(tmdbID: 603, mediaType: .movie, sourceID: source, now: date) == detail)
    }

    @Test func aCancelledWriteStoresNothing() async throws {
        let (store, container) = try TMDBStoreFixture.makeStore()
        let task = Task {
            try? await Task.sleep(for: .seconds(10))
            return try await store.storeRichDetail(detail, tmdbID: 603, mediaType: .movie, sourceID: nil, fetchedAt: date)
        }
        task.cancel()
        let result = await task.result

        #expect({ if case .failure = result { true } else { false } }())
        #expect(try ModelContext(container).fetchCount(FetchDescriptor<CachedTMDBTitle>()) == 0)
    }
}
