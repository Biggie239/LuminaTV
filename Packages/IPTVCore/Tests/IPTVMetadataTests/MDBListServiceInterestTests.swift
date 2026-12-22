import Foundation
import IPTVModels
import Testing
@testable import IPTVMetadata

/// B-974 Teil 2: Ein geteilter Titelabruf, der noch auf seinen Platz wartet, geht nur hinaus, solange jemand auf ihn
/// wartet — Schlüssel und Titel verlassen das Gerät nur für einen noch gewollten Abruf.
@Suite(.timeLimit(.minutes(1))) struct MDBListServiceInterestTests {
    private func refresh(_ service: MDBListService, id: Int) async throws -> ExternalRatings? {
        try await service.refreshed(tmdbID: id, mediaType: .movie, releaseYear: 1999, quality: .trusted)
    }

    @Test func aQueuedCallNobodyWaitsForAnyMoreNeverLeaves() async throws {
        let bed = try MDBListServiceBed(key: mdblistTestKey)
        let service = bed.service
        let latch = MDBListTestLatch()
        bed.transport.setLatch(latch)
        // Beide Plätze belegen.
        let busy = [Task { try await refresh(service, id: 1) }, Task { try await refresh(service, id: 2) }]
        #expect(await mdblistEventually { bed.transport.titleCalls == 2 }, "zwei Plätze belegt")

        let queued = Task { try await refresh(service, id: 603) }
        #expect(await mdblistEventually { await service.waitingCount == 1 })
        // Kritische Reihenfolge: abbrechen und sofort den Platz freigeben, ohne auf eine
        // Buchung zu warten. Der Widerruf wirkt synchron im Abbruch.
        queued.cancel()
        #expect(await service.flights.values.contains { $0.interest == 0 }, "der Widerruf gilt sofort")
        await latch.open()

        await #expect(throws: CancellationError.self) { try await queued.value }
        for task in busy { _ = try await task.value }
        #expect(!bed.transport.urls.contains { $0.path.hasSuffix("/603") }, "der aufgegebene Abruf ging nie hinaus")
        #expect(bed.transport.titleCalls == 2)
        #expect(await service.flights.isEmpty)

        // Ein späterer Aufrufer startet einen neuen Abruf, statt dem aufgegebenen beizutreten.
        _ = try await refresh(service, id: 603)
        #expect(bed.transport.titleCalls == 3)
    }

    /// Wartet neben dem abgebrochenen noch ein zweiter Aufrufer, bleibt der eine geteilte Abruf erlaubt.
    @Test func aQueuedCallStillWantedByAnotherWaiterLeavesOnce() async throws {
        let bed = try MDBListServiceBed(key: mdblistTestKey)
        let service = bed.service
        let latch = MDBListTestLatch()
        bed.transport.setLatch(latch)
        let busy = [Task { try await refresh(service, id: 1) }, Task { try await refresh(service, id: 2) }]
        #expect(await mdblistEventually { bed.transport.titleCalls == 2 }, "zwei Plätze belegt")

        let first = Task { try await refresh(service, id: 603) }
        #expect(await mdblistEventually { await service.waitingCount == 1 })
        let second = Task { try await refresh(service, id: 603) }
        #expect(await mdblistEventually { await service.sharedJoins == 1 })
        first.cancel()
        #expect(await service.flights.values.contains { $0.interest == 1 })
        await latch.open()

        await #expect(throws: CancellationError.self) { try await first.value }
        #expect(try await second.value != nil)
        for task in busy { _ = try await task.value }
        #expect(bed.transport.titleCalls == 3)
    }
}
