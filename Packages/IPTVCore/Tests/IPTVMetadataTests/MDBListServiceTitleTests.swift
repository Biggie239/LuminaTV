import Foundation
import IPTVModels
import IPTVSync
import SwiftData
import Testing
@testable import IPTVMetadata

/// Die eine Funktion für alle Detailseiten (B-909): warm, kalt, schwache Zuordnung, Schlüsselzustände,
/// Offline, Merker „unbekannt“, geteilter Abruf, Abbruch, Reset.
@Suite struct MDBListServiceTitleTests {
    private final class Bed: @unchecked Sendable {
        let gateBed: MDBListServiceBed
        let service: MDBListService

        init(key: String? = mdblistTestKey, reply: @escaping MDBListScriptedTransport.Reply = MDBListServiceBed.defaultReply) throws {
            gateBed = try MDBListServiceBed(key: key, reply: reply)
            service = gateBed.service
        }

        var transport: MDBListScriptedTransport { gateBed.transport }
        var clock: MDBListTestClock { gateBed.clock }

        func seed(_ ratings: ExternalRatings = MDBListServiceTitleTests.sample, id: Int = 603, age: TimeInterval = 3_600) throws {
            try gateBed.seed(ratings, id: id, age: age)
        }

        func cached(id: Int = 603) throws -> MDBListStoredRatings? { try gateBed.cachedRow(id: id) }

        func refresh(id: Int = 603, year: Int? = 1999, quality: TMDBMatchQuality = .trusted) async throws -> ExternalRatings? {
            try await service.refreshed(tmdbID: id, mediaType: .movie, releaseYear: year, quality: quality)
        }
    }

    fileprivate static let sample = ExternalRatings(
        imdb: .init(value: 8.7, votes: 2_295_595), rottenTomatoes: 83, metacritic: 73, letterboxd: 4.2
    )

    private let fromServer = ExternalRatings(
        imdb: .init(value: 8.7, votes: 2_295_595), rottenTomatoes: 83, metacritic: 73, letterboxd: 4.2
    )

    // MARK: - Warm und kalt

    @Test func aWarmVisitCostsNoCallAndNoWaiting() async throws {
        let bed = try Bed()
        try bed.seed()

        #expect(try await bed.refresh() == Self.sample)
        #expect(bed.transport.titleCalls == 0)
        #expect(bed.clock.sleeps.isEmpty)
    }

    @Test func aColdVisitWaitsHalfASecondThenCallsOnceAndStores() async throws {
        let bed = try Bed()

        let result = try await bed.refresh()
        #expect(result == fromServer)
        #expect(bed.clock.sleeps == [0.5])
        #expect(bed.transport.titleCalls == 1)
        let stored = try bed.cached()
        #expect(stored?.ratings == fromServer)
        #expect(stored?.fetchedAt == bed.clock.now)

        // Der zweite Besuch ist warm.
        #expect(try await bed.refresh() == fromServer)
        #expect(bed.transport.titleCalls == 1)
    }

    /// Die geöffnete Detailseite wartet nicht (B-972): Die Verweildauer ist Sache des Aufrufers, nicht des Dienstes.
    @Test func aCallerWithoutDwellFetchesAtOnceAndStillOnlyOnce() async throws {
        let bed = try Bed()
        for _ in 0..<2 {
            let result = try await bed.service.refreshed(
                tmdbID: 603, mediaType: .movie, releaseYear: 1999, quality: .trusted, dwell: 0
            )
            #expect(result == fromServer)
        }
        #expect(bed.clock.sleeps == [0])
        #expect(bed.transport.titleCalls == 1, "Frischefrist und Zähler gelten unverändert")
    }

    @Test func aStaleEntryIsRefreshed() async throws {
        let bed = try Bed()
        try bed.seed(ExternalRatings(metacritic: 10), age: 8 * 86_400)

        #expect(try await bed.refresh() == fromServer)
        #expect(bed.transport.titleCalls == 1)
    }

    @Test func aTitleOfTheCurrentYearIsRefreshedAfterADay() async throws {
        let bed = try Bed()
        try bed.seed(age: 2 * 86_400)
        #expect(try await bed.refresh(year: 1999) == Self.sample)
        #expect(bed.transport.titleCalls == 0)

        let year = Calendar(identifier: .gregorian).component(.year, from: bed.clock.now)
        #expect(try await bed.refresh(year: year) == fromServer)
        #expect(bed.transport.titleCalls == 1)
    }

    // MARK: - Nichts abzurufen

    @Test func aWeakMatchCostsNothingAndShowsNothing() async throws {
        let bed = try Bed()
        try bed.seed()

        #expect(try await bed.refresh(quality: .weak) == nil)
        #expect(await bed.service.stored(tmdbID: 603, mediaType: .movie, quality: .weak) == nil)
        #expect(bed.transport.titleCalls == 0)
    }

    @Test func notConnectedCostsNothing() async throws {
        let bed = try Bed(key: nil)
        try bed.seed()

        #expect(try await bed.refresh() == nil)
        #expect(await bed.service.stored(tmdbID: 603, mediaType: .movie, quality: .trusted) == nil)
        #expect(bed.transport.titleCalls == 0)
    }

    @Test func aRejectedKeyCostsNoCallAndShowsTheStoredStatus() async throws {
        let bed = try Bed()
        bed.gateBed.seedState { $0.isRejected = true }

        #expect(try await bed.refresh() == nil)
        try bed.seed(age: 30 * 86_400)
        #expect(try await bed.refresh() == Self.sample)
        #expect(bed.transport.titleCalls == 0)
    }

    @Test func anUnavailableKeychainShowsTheStoreWithoutACall() async throws {
        let bed = try Bed()
        bed.gateBed.keychain.failReads = true

        #expect(try await bed.refresh() == nil)
        try bed.seed(age: 30 * 86_400)
        #expect(try await bed.refresh() == Self.sample)
        #expect(await bed.service.stored(tmdbID: 603, mediaType: .movie, quality: .trusted) == Self.sample)
        #expect(bed.transport.titleCalls == 0)
    }

    @Test func storedNeverUsesTheNetwork() async throws {
        let bed = try Bed()
        #expect(await bed.service.stored(tmdbID: 603, mediaType: .movie, quality: .trusted) == nil)
        try bed.seed(age: 90 * 86_400)
        #expect(await bed.service.stored(tmdbID: 603, mediaType: .movie, quality: .trusted) == Self.sample)
        #expect(bed.transport.titleCalls == 0)
    }

    // MARK: - Offline und Verweigerung

    @Test func offlineWithAStoredEntryShowsTheStoredOne() async throws {
        let bed = try Bed(reply: { _ in throw URLError(.notConnectedToInternet) })
        try bed.seed(age: 30 * 86_400)

        #expect(try await bed.refresh() == Self.sample)
        #expect(bed.transport.titleCalls == 1)
    }

    @Test func offlineWithoutAnEntryShowsNothingAndDoesNotThrow() async throws {
        let bed = try Bed(reply: { _ in MDBListScriptedTransport.status(500) })
        #expect(try await bed.refresh() == nil)
    }

    @Test func aGateDenialShowsTheStoredEntryWithoutACall() async throws {
        let bed = try Bed()
        MDBListDayCounter(day: bed.gateBed.today, count: 300).write(defaults: bed.gateBed.defaults)
        try bed.seed(age: 30 * 86_400)

        #expect(try await bed.refresh() == Self.sample)
        #expect(bed.transport.titleCalls == 0)
    }

    // MARK: - Unbekannt

    @Test func notFoundIsRememberedAndNotAskedAgainFor3Days() async throws {
        let bed = try Bed(reply: { _ in MDBListScriptedTransport.title(json: "{}", status: 404) })

        #expect(try await bed.refresh() == nil)
        #expect(bed.transport.titleCalls == 1)
        #expect(try bed.cached()?.isUnknown == true)

        bed.clock.advance(3 * 86_400 - 1)
        #expect(try await bed.refresh() == nil)
        #expect(bed.transport.titleCalls == 1)

        bed.clock.advance(2)
        #expect(try await bed.refresh() == nil)
        #expect(bed.transport.titleCalls == 2)
        #expect(await bed.service.stored(tmdbID: 603, mediaType: .movie, quality: .trusted) == nil)
    }

    @Test func aTitleWithoutAnyUsableRatingShowsNothing() async throws {
        let bed = try Bed(reply: { _ in MDBListScriptedTransport.title(json: MDBListFixtures.title(ratings: "[]")) })

        #expect(try await bed.refresh() == nil)
        #expect(try await bed.refresh() == nil)
        #expect(bed.transport.titleCalls == 1)
    }

    // MARK: - Schlüsselwechsel und Reset

    @Test func aKeyChangedDuringTheCallStoresNothingAndReturnsNil() async throws {
        let bed = try Bed()
        let latch = MDBListTestLatch()
        bed.transport.setLatch(latch)

        let task = Task { try await bed.refresh() }
        await latch.waitForArrivals(1)
        bed.gateBed.keychain.put(mdblistOtherTestKey)
        await latch.open()

        #expect(try await task.value == nil)
        #expect(try bed.cached() == nil)
    }

    @Test func aKeyRemovedBeforeTheWriteLeavesTheStoreEmpty() async throws {
        let bed = try Bed()
        let latch = MDBListTestLatch()
        bed.transport.setLatch(latch)

        let task = Task { try await bed.refresh() }
        await latch.waitForArrivals(1)
        bed.gateBed.keychain.put(nil)
        await latch.open()

        #expect(try await task.value == nil)
        #expect(try bed.cached() == nil)
    }

    @Test func aWriteDuringAResetYieldsNilWithoutCrashing() async throws {
        let bed = try Bed()
        let engaged = ActivityQuiesce()
        engaged.engage()

        let result = try await ActivityQuiesce.$current.withValue(engaged) { try await bed.refresh() }
        #expect(result == nil)
        #expect(try bed.cached() == nil)
    }

    // MARK: - Gleichzeitigkeit und Abbruch

    @Test func cancellingDuringTheDwellTimeCostsNoCall() async throws {
        let bed = try Bed()
        let latch = MDBListTestLatch()
        bed.clock.onSleep { _ in try await latch.wait() }

        let task = Task { try await bed.refresh() }
        await latch.waitForArrivals(1)
        task.cancel()

        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(bed.transport.titleCalls == 0)
        #expect(bed.gateBed.dayCounter == nil)
    }

    @Test func twoPagesForTheSameTitleShareOneCall() async throws {
        let bed = try Bed()
        let latch = MDBListTestLatch()
        bed.transport.setLatch(latch)

        let first = Task { try await bed.refresh() }
        await latch.waitForArrivals(1)
        let second = Task { try await bed.refresh() }
        // Der zweite tritt dem laufenden Abruf bei oder findet danach den frischen Stand — nie ein zweiter Abruf.
        await latch.open()

        #expect(try await first.value == fromServer)
        #expect(try await second.value == fromServer)
        #expect(bed.transport.titleCalls == 1)
    }

    @Test func cancellingOneWaiterDoesNotCancelTheSharedCall() async throws {
        let bed = try Bed()
        let latch = MDBListTestLatch()
        bed.transport.setLatch(latch)

        let first = Task { try await bed.refresh() }
        await latch.waitForArrivals(1)
        let second = Task { try await bed.refresh() }
        #expect(await mdblistEventually { await bed.service.sharedJoins == 1 })

        first.cancel()
        await latch.open()

        await #expect(throws: CancellationError.self) { try await first.value }
        #expect(try await second.value == fromServer)
        #expect(bed.transport.titleCalls == 1)
        #expect(try bed.cached()?.ratings == fromServer)
    }

    @Test func differentTitlesAreNotShared() async throws {
        let bed = try Bed()
        _ = try await bed.refresh(id: 1)
        _ = try await bed.refresh(id: 2)
        #expect(bed.transport.titleCalls == 2)
    }

    @Test func theKeyNeverReachesTheStoreOrTheDefaults() async throws {
        let bed = try Bed()
        _ = try await bed.refresh()

        #expect(!bed.gateBed.storedText.contains(mdblistTestKey))
        let rows = try ModelContext(bed.gateBed.container).fetch(FetchDescriptor<CachedMDBListRating>())
        for row in rows {
            #expect(!(row.payload.flatMap { String(bytes: $0, encoding: .utf8) } ?? "").contains(mdblistTestKey))
        }
    }
}
