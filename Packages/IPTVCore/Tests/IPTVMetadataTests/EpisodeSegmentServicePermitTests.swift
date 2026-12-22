import Foundation
import IPTVModels
import IPTVSync
import Testing
@testable import IPTVMetadata

private let day: TimeInterval = 24 * 60 * 60

/// A2: Die widerrufbare Sendefreigabe wird vor dem Senden und vor dem Schreiben geprüft (B-907, Plan 11).
@Suite struct EpisodeSegmentServicePermitTests {
    @Test func aRevokedPermitBeforeTheCallSendsNothing() async throws {
        let bed = try EpisodeSegmentBed()
        let permit = bed.permits.permit()
        bed.permits.revoke()
        #expect(await bed.segments(bed.request(), permit: permit) == nil)
        #expect(bed.transport.calls == 0)
        #expect(bed.dayCounter == nil)
        #expect(try bed.rowCount() == 0)
    }

    @Test func aRevokedPermitStillAnswersNilEvenWithFreshMarksStored() async throws {
        let bed = try EpisodeSegmentBed()
        try bed.seed()
        let permit = bed.permits.permit()
        bed.permits.revoke()
        #expect(await bed.segments(bed.request(), permit: permit) == nil)
    }

    @Test func aPermitIssuedAfterTheRevocationWorksAgain() async throws {
        let bed = try EpisodeSegmentBed()
        bed.permits.revoke()
        #expect(await bed.segments(bed.request()) != nil)
        #expect(bed.transport.calls == 1)
    }

    @Test func aPermitRevokedWhileWaitingForTheSlotSendsNothing() async throws {
        let bed = try EpisodeSegmentBed()
        let latch = MDBListTestLatch()
        bed.transport.setLatch(latch)
        let first = Task { await bed.segments(bed.request("one")) }
        await latch.waitForArrivals(1)

        // Die zweite Anfrage ist gültig gestartet und wartet auf den einzigen Platz.
        let permit = bed.permits.permit()
        let second = Task { await bed.segments(bed.request("two"), permit: permit) }
        #expect(await mdblistEventually { await bed.service.waitingCount == 1 })

        // Die Abdeckung (oder Sperre) legt sich auf: Die Freigabe fällt, bevor der Platz frei wird.
        // Die erste Anfrage trägt dieselbe Quelle der Freigaben und fällt mit.
        bed.permits.revoke()
        await latch.open()

        #expect(await first.value == nil)
        #expect(await second.value == nil)
        #expect(bed.transport.calls == 1, "die zweite Anfrage ging nie ins Netz")
        #expect(try bed.rowCount() == 0)
    }

    @Test func aPermitRevokedDuringTheFetchWritesNothingAndReturnsNil() async throws {
        let bed = try EpisodeSegmentBed()
        let latch = MDBListTestLatch()
        bed.transport.setLatch(latch)
        let task = Task { await bed.segments(bed.request()) }
        await latch.waitForArrivals(1)

        bed.permits.revoke()
        await latch.open()

        #expect(await task.value == nil)
        #expect(bed.transport.calls == 1)
        #expect(try bed.rowCount() == 0, "kein Schreiben nach dem Widerruf")
    }

    @Test func aRevokedLateAnswerDoesNotOverwriteStoredMarks() async throws {
        let bed = try EpisodeSegmentBed()
        try bed.seed(age: 90 * day)
        let latch = MDBListTestLatch()
        bed.transport.setLatch(latch)
        let task = Task { await bed.segments(bed.request()) }
        await latch.waitForArrivals(1)
        bed.permits.revoke()
        await latch.open()
        #expect(await task.value == nil)
        #expect(try bed.rows().first?.segments == IntroDBTestBed.seededSegments)
    }

    @Test func aRevokedAnswerStillBooksTheServerPause() async throws {
        let bed = try EpisodeSegmentBed { _ in IntroDBTransport.Response(statusCode: 429, data: Data(), retryAfter: 600) }
        let latch = MDBListTestLatch()
        bed.transport.setLatch(latch)
        let task = Task { await bed.segments(bed.request()) }
        await latch.waitForArrivals(1)
        bed.permits.revoke()
        await latch.open()
        #expect(await task.value == nil)
        #expect(bed.serverPause != nil, "Wissen über die Gegenstelle gilt unabhängig von der Freigabe")
        #expect(await bed.segments(bed.request("other")) == nil)
        #expect(bed.transport.calls == 1)
    }

    @Test func theClientAsksThePermitImmediatelyBeforeSending() async throws {
        let bed = try EpisodeSegmentBed()
        let calls = IntroDBTestFlag(false)
        // Eine Freigabe, die beim zweiten Fragen fällt: 1. Eingang (Bindung), 2. Commit des Sendeabschnitts.
        let asked = Asked()
        let permit = EpisodeSegmentFetchPermit {
            calls.value = true
            return asked.next() < 2
        }
        #expect(await bed.segments(bed.request(), permit: permit) == nil)
        #expect(calls.value)
        #expect(bed.transport.calls == 0, "der Widerruf kurz vor dem Senden hielt den Transport an")
    }

    @Test func thePermitSourceRevokesAllIssuedPermitsAtOnce() {
        let source = EpisodeSegmentPermitSource()
        let one = source.permit()
        let two = source.permit()
        #expect(one.isValid && two.isValid)
        source.revoke()
        #expect(!one.isValid && !two.isValid)
        #expect(source.permit().isValid)
    }
}

private final class Asked: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    func next() -> Int { lock.withLock { count += 1; return count } }
}
