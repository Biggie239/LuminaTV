import Foundation
import IPTVModels
import IPTVSync
import SwiftData
import Testing
@testable import IPTVMetadata

private let day: TimeInterval = 24 * 60 * 60

/// Tagesdeckel, Pausen, Gleichzeitigkeit, Abbruch und Reset des Abschnittsdienstes (B-907, Plan 3.4 und 5).
@Suite struct EpisodeSegmentServiceAccessTests {
    private func seedCounter(_ bed: EpisodeSegmentBed, count: Int) {
        IntroDBDayCounter(day: IntroDBDayCounter.utcDay(of: bed.clock.now), count: count).write(defaults: bed.defaults)
    }

    // MARK: - Tagesdeckel

    @Test func theDailyLimitStopsTheHundredAndFirstCall() async throws {
        let bed = try EpisodeSegmentBed()
        seedCounter(bed, count: 99)
        #expect(await bed.segments(bed.request("one")) != nil)
        #expect(bed.dayCounter?.count == 100)
        #expect(await bed.segments(bed.request("two")) == nil)
        #expect(bed.transport.calls == 1)
        #expect(bed.dayCounter?.count == 100, "eine Verweigerung bucht nichts")
    }

    @Test func theLimitIsLiftedAtTheNextUTCDay() async throws {
        let bed = try EpisodeSegmentBed()
        seedCounter(bed, count: 100)
        #expect(await bed.segments(bed.request("one")) == nil)
        // 2027-01-15 08:00 UTC + 17 h = 2027-01-16 01:00 UTC.
        bed.clock.advance(17 * 3_600)
        #expect(await bed.segments(bed.request("one")) != nil)
        #expect(bed.dayCounter?.count == 1)
        #expect(bed.transport.calls == 1)
    }

    @Test func theLimitSurvivesARestartOfTheService() async throws {
        let bed = try EpisodeSegmentBed()
        seedCounter(bed, count: 100)
        let restarted = bed.restartedService()
        #expect(await bed.segments(bed.request(), service: restarted) == nil)
        #expect(bed.transport.calls == 0)
    }

    @Test func aCacheHitCostsNothingFromTheLimit() async throws {
        let bed = try EpisodeSegmentBed()
        try bed.seed()
        seedCounter(bed, count: 100)
        #expect(await bed.segments(bed.request()) == IntroDBTestBed.seededSegments)
        #expect(bed.transport.calls == 0)
    }

    // MARK: - Fehlerpausen

    @Test func aFailurePausesThatEpisodeForFifteenMinutes() async throws {
        let bed = try EpisodeSegmentBed { _ in IntroDBTransport.Response(statusCode: 500, data: Data()) }
        _ = await bed.segments(bed.request("one"))
        _ = await bed.segments(bed.request("one"))
        #expect(bed.transport.calls == 1)

        // Eine andere Folge ist nicht betroffen.
        _ = await bed.segments(bed.request("two", reference: IntroDBTestRefs.b))
        #expect(bed.transport.calls == 2)

        bed.clock.advance(15 * 60 - 1)
        _ = await bed.segments(bed.request("one"))
        #expect(bed.transport.calls == 2)
        bed.clock.advance(2)
        _ = await bed.segments(bed.request("one"))
        #expect(bed.transport.calls == 3)
    }

    @Test func threeFailuresInARowPauseEveryoneForTenMinutes() async throws {
        let bed = try EpisodeSegmentBed { _ in throw URLError(.cannotConnectToHost) }
        let references = [IntroDBTestRefs.a, IntroDBTestRefs.b, IntroDBTestRefs.c]
        for (index, reference) in references.enumerated() {
            _ = await bed.segments(bed.request("s\(index)", reference: reference))
        }
        #expect(bed.transport.calls == 3)

        let fourth = EpisodeSegmentReference(imdbID: "tt1111111", season: 1, episode: 1)
        _ = await bed.segments(bed.request("s3", reference: fourth))
        #expect(bed.transport.calls == 3, "global pausiert")

        bed.clock.advance(10 * 60 + 1)
        _ = await bed.segments(bed.request("s3", reference: fourth))
        #expect(bed.transport.calls == 4)
    }

    @Test func aSuccessResetsTheFailureSeries() async throws {
        let bed = try EpisodeSegmentBed { _ in throw URLError(.timedOut) }
        _ = await bed.segments(bed.request("one", reference: IntroDBTestRefs.a))
        _ = await bed.segments(bed.request("two", reference: IntroDBTestRefs.b))
        bed.transport.setReply { _ in IntroDBFixtures.ok(IntroDBFixtures.introOnly) }
        _ = await bed.segments(bed.request("three", reference: IntroDBTestRefs.c))
        bed.transport.setReply { _ in throw URLError(.timedOut) }
        let others = [
            EpisodeSegmentReference(imdbID: "tt1111111", season: 1, episode: 1),
            EpisodeSegmentReference(imdbID: "tt2222222", season: 1, episode: 1)
        ]
        for (index, reference) in others.enumerated() {
            _ = await bed.segments(bed.request("o\(index)", reference: reference))
        }
        #expect(bed.transport.calls == 5, "zwei Fehler nach dem Erfolg lösen keine globale Pause aus")
    }

    @Test func aFiveHundredAndABadBodyBothCountAsFailures() async throws {
        let bed = try EpisodeSegmentBed { _ in IntroDBFixtures.ok("[]") }
        _ = await bed.segments(bed.request("one"))
        _ = await bed.segments(bed.request("one"))
        #expect(bed.transport.calls == 1, "ein kaputter Körper pausiert die Folge wie ein Netzfehler")
    }

    // MARK: - 429

    @Test func a429PausesEveryoneForRetryAfter() async throws {
        let bed = try EpisodeSegmentBed { _ in IntroDBTransport.Response(statusCode: 429, data: Data(), retryAfter: 120) }
        _ = await bed.segments(bed.request("one"))
        _ = await bed.segments(bed.request("two", reference: IntroDBTestRefs.b))
        #expect(bed.transport.calls == 1)

        bed.clock.advance(119)
        _ = await bed.segments(bed.request("two", reference: IntroDBTestRefs.b))
        #expect(bed.transport.calls == 1)
        bed.clock.advance(2)
        bed.transport.setReply { _ in IntroDBFixtures.ok(IntroDBFixtures.introOnly) }
        #expect(await bed.segments(bed.request("two", reference: IntroDBTestRefs.b)) != nil)
        #expect(bed.transport.calls == 2)
    }

    @Test func a429WithoutRetryAfterPausesFifteenMinutes() async throws {
        let bed = try EpisodeSegmentBed { _ in IntroDBTransport.Response(statusCode: 429, data: Data()) }
        _ = await bed.segments(bed.request())
        let pause = try #require(bed.serverPause)
        #expect(pause.until.timeIntervalSince(pause.setAt) == 15 * 60)
    }

    @Test func aHugeRetryAfterIsCappedAtADay() async throws {
        let bed = try EpisodeSegmentBed { _ in IntroDBTransport.Response(statusCode: 429, data: Data(), retryAfter: 7 * 86_400) }
        _ = await bed.segments(bed.request())
        let pause = try #require(bed.serverPause)
        #expect(pause.until.timeIntervalSince(pause.setAt) == 24 * 60 * 60)
    }

    @Test func theServerPauseIsWallClockAndSurvivesARestart() async throws {
        let bed = try EpisodeSegmentBed { _ in IntroDBTransport.Response(statusCode: 429, data: Data(), retryAfter: 600) }
        _ = await bed.segments(bed.request())
        let restarted = bed.restartedService()
        _ = await bed.segments(bed.request("other", reference: IntroDBTestRefs.b), service: restarted)
        #expect(bed.transport.calls == 1)
        bed.clock.advance(601)
        bed.transport.setReply { _ in IntroDBFixtures.ok(IntroDBFixtures.introOnly) }
        _ = await bed.segments(bed.request("other", reference: IntroDBTestRefs.b), service: restarted)
        #expect(bed.transport.calls == 2)
    }

    @Test func a429KeepsTheStoredMarks() async throws {
        let bed = try EpisodeSegmentBed { _ in IntroDBTransport.Response(statusCode: 429, data: Data(), retryAfter: 60) }
        try bed.seed(age: 90 * day)
        #expect(await bed.segments(bed.request()) == IntroDBTestBed.seededSegments)
        #expect(try bed.rows().first?.segments == IntroDBTestBed.seededSegments)
    }

    // MARK: - Gleichzeitigkeit

    @Test func onlyOneFetchRunsAtATime() async throws {
        let bed = try EpisodeSegmentBed()
        let latch = MDBListTestLatch()
        bed.transport.setLatch(latch)
        let references = [IntroDBTestRefs.a, IntroDBTestRefs.b, IntroDBTestRefs.c]
        let tasks = references.enumerated().map { index, reference in
            Task { await bed.segments(bed.request("s\(index)", reference: reference)) }
        }
        await latch.waitForArrivals(1)
        #expect(await mdblistEventually { await bed.service.waitingCount == 2 })
        #expect(bed.transport.calls == 1)
        await latch.open()
        for task in tasks { _ = await task.value }
        #expect(bed.transport.calls == 3)
        #expect(bed.transport.peakInFlight == 1)
        #expect(await bed.service.runningCount == 0)
    }

    @Test func aCancelledWaiterBooksNothingAndFreesItsPlace() async throws {
        let bed = try EpisodeSegmentBed()
        let latch = MDBListTestLatch()
        bed.transport.setLatch(latch)
        let first = Task { await bed.segments(bed.request("one")) }
        await latch.waitForArrivals(1)
        let waiting = Task { await bed.segments(bed.request("two", reference: IntroDBTestRefs.b)) }
        #expect(await mdblistEventually { await bed.service.waitingCount == 1 })
        waiting.cancel()
        #expect(await waiting.value == nil)
        #expect(await bed.service.waitingCount == 0)
        await latch.open()
        _ = await first.value
        #expect(bed.transport.calls == 1)
        #expect(bed.dayCounter?.count == 1)
    }

    @Test func aCancelledFetchIsNoFailureOfTheOtherEnd() async throws {
        let bed = try EpisodeSegmentBed()
        let latch = MDBListTestLatch()
        bed.transport.setLatch(latch)
        let task = Task { await bed.segments(bed.request()) }
        await latch.waitForArrivals(1)
        task.cancel()
        #expect(await task.value == nil)
        bed.transport.setLatch(nil)
        _ = await bed.segments(bed.request())
        #expect(bed.transport.calls == 2, "keine Fehlerpause nach einem Abbruch")
    }

    // MARK: - Reset

    @Test func anAnswerFromBeforeAResetDoesNotRefillTheClearedTable() async throws {
        let bed = try EpisodeSegmentBed()
        let quiesce = ActivityQuiesce()
        try await ActivityQuiesce.$current.withValue(quiesce) {
            let latch = MDBListTestLatch()
            bed.transport.setLatch(latch)
            let task = Task { await bed.segments(bed.request()) }
            await latch.waitForArrivals(1)

            // Der Reset: sperren, Tabelle leeren, Sperre vollständig freigeben.
            quiesce.engage()
            let context = ModelContext(bed.container)
            for row in try context.fetch(FetchDescriptor<CachedEpisodeSegments>()) { context.delete(row) }
            try context.save()
            quiesce.release()
            await latch.open()

            #expect(await task.value == nil)
            #expect(try bed.rowCount() == 0)
        }
    }

    @Test func startingDuringAResetSendsNothingAndBooksNothing() async throws {
        let bed = try EpisodeSegmentBed()
        let quiesce = ActivityQuiesce()
        quiesce.engage()
        let shown = await ActivityQuiesce.$current.withValue(quiesce) { await bed.segments(bed.request()) }
        #expect(shown == nil)
        #expect(bed.transport.calls == 0)
        #expect(bed.dayCounter == nil)
        #expect(try bed.rowCount() == 0)
    }

    @Test func aResetDuringTheFetchWritesNoServerPause() async throws {
        // Ein Reset schreibt keine Pause nach: Nach der Sperre bleibt auch der Defaults-Zustand unberührt.
        let bed = try EpisodeSegmentBed { _ in IntroDBTransport.Response(statusCode: 429, data: Data(), retryAfter: 60) }
        let quiesce = ActivityQuiesce()
        await ActivityQuiesce.$current.withValue(quiesce) {
            let latch = MDBListTestLatch()
            bed.transport.setLatch(latch)
            let task = Task { await bed.segments(bed.request()) }
            await latch.waitForArrivals(1)
            quiesce.engage()
            quiesce.release()
            await latch.open()
            _ = await task.value
        }
        #expect(bed.serverPause == nil)
    }
}
