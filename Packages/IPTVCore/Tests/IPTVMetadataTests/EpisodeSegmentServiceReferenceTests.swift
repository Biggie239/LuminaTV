import Foundation
import IPTVModels
import SwiftData
import Testing
@testable import IPTVMetadata

private let day: TimeInterval = 24 * 60 * 60

/// A5: Marken gelten nur bei identischer Referenz (B-907, Plan 11).
@Suite struct EpisodeSegmentServiceReferenceTests {
    private let refA = IntroDBTestRefs.a
    private let refB = IntroDBTestRefs.b

    @Test func marksOfAnotherReferenceAreNeverReturned() async throws {
        let bed = try EpisodeSegmentBed()
        try bed.seed(reference: refA)
        #expect(await bed.stored(bed.request(reference: refB)) == nil)
        #expect(await bed.stored(bed.request(reference: refA)) == IntroDBTestBed.seededSegments)
    }

    @Test func aDifferentReferenceInvalidatesTheOldMarksAtOnceEvenIfTheFetchFails() async throws {
        let bed = try EpisodeSegmentBed { _ in throw URLError(.timedOut) }
        try bed.seed(reference: refA)

        #expect(await bed.segments(bed.request(reference: refB)) == nil, "kein Treffer von A für B")
        #expect(bed.transport.calls == 1)

        // Auch alle späteren Lesewege: weder mit B noch mit A noch ohne Kontext erscheinen die Marken von A.
        #expect(await bed.stored(bed.request(reference: refB)) == nil)
        #expect(await bed.stored(bed.request(reference: refA)) == nil)
        #expect(await bed.stored(bed.request(reference: nil)) == nil)
        let row = try #require(try bed.rows().first)
        #expect(row.reference == refB)
        #expect(row.segments.isEmpty)
    }

    @Test func aDifferentReferenceReplacesReferenceAndMarksInOneSection() async throws {
        let bed = try EpisodeSegmentBed { _ in IntroDBFixtures.ok(IntroDBFixtures.introOnly) }
        try bed.seed(reference: refA)
        let segments = await bed.segments(bed.request(reference: refB))
        #expect(segments?.intro == SkipSegment(kind: .intro, start: 20, end: 80))
        let rows = try bed.rows()
        #expect(rows.count == 1, "eine Zeile je Folge")
        #expect(rows.first?.reference == refB)
        #expect(rows.first?.recapStart == nil && rows.first?.outroStart == nil)
    }

    @Test func theSameReferenceKeepsStaleMarksWhenTheFetchFails() async throws {
        let bed = try EpisodeSegmentBed { _ in throw URLError(.timedOut) }
        try bed.seed(reference: refA, age: 90 * day)
        #expect(await bed.segments(bed.request(reference: refA)) == IntroDBTestBed.seededSegments)
    }

    @Test func aLateAnswerForAAfterAChangeToBIsNotWritten() async throws {
        let bed = try EpisodeSegmentBed()
        try bed.seed(reference: refA, age: 90 * day)
        let latch = MDBListTestLatch()
        bed.transport.setLatch(latch)
        let late = Task { await bed.segments(bed.request(reference: refA)) }
        await latch.waitForArrivals(1)

        // Die Folge wird mit der Referenz B gestartet: Die Bindung wechselt sofort, noch während A unterwegs ist.
        bed.transport.setReply { _ in throw URLError(.timedOut) }
        let next = Task { await bed.segments(bed.request(reference: refB)) }
        #expect(await mdblistEventually { await bed.service.waitingCount == 1 })
        #expect(try bed.rows().first?.reference == refB)

        await latch.open()
        #expect(await late.value == nil, "A erfährt nichts von seinem eigenen Ergebnis, es gehört nicht mehr dazu")
        #expect(await next.value == nil, "B scheitert und bekommt keine Marken von A")
        let row = try #require(try bed.rows().first)
        #expect(row.reference == refB)
        #expect(row.segments.isEmpty)
        #expect(await bed.stored(bed.request(reference: nil)) == nil)
    }

    @Test func aLateAnswerForAAfterAChangeToBDoesNotOverwriteBsFreshAnswer() async throws {
        let bed = try EpisodeSegmentBed()
        try bed.seed(reference: refA, age: 90 * day)
        let latch = MDBListTestLatch()
        bed.transport.setLatch(latch)
        let late = Task { await bed.segments(bed.request(reference: refA)) }
        await latch.waitForArrivals(1)

        bed.transport.setReply { _ in IntroDBFixtures.ok(IntroDBFixtures.introOnly) }
        let next = Task { await bed.segments(bed.request(reference: refB)) }
        #expect(await mdblistEventually { await bed.service.waitingCount == 1 })
        await latch.open()

        #expect(await late.value == nil)
        #expect(await next.value?.intro == SkipSegment(kind: .intro, start: 20, end: 80))
        let row = try #require(try bed.rows().first)
        #expect(row.reference == refB)
        #expect(row.segments.intro?.start == 20)
    }

    @Test func aStartWithoutContextReadsTheBindingOfATrustedStart() async throws {
        let bed = try EpisodeSegmentBed()
        _ = await bed.segments(bed.request(reference: refA))
        #expect(await bed.segments(bed.request(reference: nil))?.intro != nil)
    }

    @Test func aRowWithACorruptReferenceIsReplacedNotTrusted() async throws {
        let bed = try EpisodeSegmentBed()
        let context = ModelContext(bed.container)
        context.insert(CachedEpisodeSegments(
            sourceID: bed.source, streamID: "ep-1", imdbID: "kaputt", season: 1, episode: 1, fetchedAt: bed.clock.now
        ))
        try context.save()
        #expect(await bed.stored(bed.request(reference: nil)) == nil)
        #expect(await bed.segments(bed.request(reference: refA)) != nil)
        #expect(try bed.rows().first?.reference == refA)
    }
}
