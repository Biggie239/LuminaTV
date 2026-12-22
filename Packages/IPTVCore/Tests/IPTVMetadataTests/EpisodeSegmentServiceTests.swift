import Foundation
import IPTVModels
import SwiftData
import Testing
@testable import IPTVMetadata

private let day: TimeInterval = 24 * 60 * 60

/// Abruf, Speicher, Gültigkeit, Schalter, Netzstatus (A7) und Fehler des Abschnittsdienstes (B-907).
@Suite struct EpisodeSegmentServiceTests {
    // MARK: - Abruf und Speicher

    @Test func aFirstRequestFetchesStoresAndReturnsTheSegments() async throws {
        let bed = try EpisodeSegmentBed()
        let segments = await bed.segments(bed.request())
        #expect(segments?.intro == SkipSegment(kind: .intro, start: 12, end: 58))
        #expect(segments?.outro == SkipSegment(kind: .outro, start: 2400, end: 2700))
        #expect(bed.transport.calls == 1)

        let rows = try bed.rows()
        #expect(rows.count == 1)
        #expect(rows.first?.reference == IntroDBTestRefs.a)
        #expect(rows.first?.resultKind == .found)
        #expect(rows.first?.fetchedAt == bed.clock.now)
        #expect(rows.first?.noIntro == false)
        #expect(bed.dayCounter?.count == 1)
    }

    @Test func aFreshRowAnswersWithoutTheNetwork() async throws {
        let bed = try EpisodeSegmentBed()
        _ = await bed.segments(bed.request())
        bed.clock.advance(29 * day)
        let again = await bed.segments(bed.request())
        #expect(again?.intro != nil)
        #expect(bed.transport.calls == 1)
    }

    @Test func aFoundRowExpiresAfterThirtyDays() async throws {
        let bed = try EpisodeSegmentBed()
        _ = await bed.segments(bed.request())
        bed.clock.advance(30 * day + 1)
        _ = await bed.segments(bed.request())
        #expect(bed.transport.calls == 2)
        #expect(try bed.rowCount() == 1, "eine Zeile je Folge, nicht eine je Abruf")
    }

    @Test func notFoundIsRememberedForSevenDaysAndKeepsTheNoFlags() async throws {
        let bed = try EpisodeSegmentBed { _ in IntroDBFixtures.ok(IntroDBFixtures.allNullWithFlags) }
        #expect(await bed.segments(bed.request()) == nil)
        let row = try #require(try bed.rows().first)
        #expect(row.resultKind == .notFound)
        #expect(row.noIntro == true && row.noRecap == true && row.noOutro == false)

        bed.clock.advance(6 * day)
        _ = await bed.segments(bed.request())
        #expect(bed.transport.calls == 1)
        bed.clock.advance(day + 1)
        _ = await bed.segments(bed.request())
        #expect(bed.transport.calls == 2)
    }

    @Test func aBadRequestAnswerIsRememberedForOneDay() async throws {
        let bed = try EpisodeSegmentBed { _ in IntroDBTransport.Response(statusCode: 400, data: Data(IntroDBFixtures.invalidQuery.utf8)) }
        #expect(await bed.segments(bed.request()) == nil)
        #expect(try bed.rows().first?.resultKind == .invalid)
        bed.clock.advance(day - 60)
        _ = await bed.segments(bed.request())
        #expect(bed.transport.calls == 1)
        bed.clock.advance(120)
        _ = await bed.segments(bed.request())
        #expect(bed.transport.calls == 2)
    }

    @Test func aNewAnswerReplacesOldMarksForTheSameReference() async throws {
        let bed = try EpisodeSegmentBed()
        _ = await bed.segments(bed.request())
        bed.transport.setReply { _ in IntroDBFixtures.ok(IntroDBFixtures.introOnly) }
        bed.clock.advance(31 * day)
        let updated = await bed.segments(bed.request())
        #expect(updated?.intro == SkipSegment(kind: .intro, start: 20, end: 80))
        #expect(updated?.outro == nil)
        #expect(try bed.rows().first?.outroStart == nil)
    }

    // MARK: - Schalter

    @Test func theSwitchOffSendsNothingAndShowsNothing() async throws {
        let bed = try EpisodeSegmentBed()
        _ = await bed.segments(bed.request())
        #expect(bed.transport.calls == 1)

        bed.enabled.value = false
        bed.clock.advance(60 * day)
        #expect(await bed.segments(bed.request("ep-2")) == nil)
        #expect(await bed.segments(bed.request()) == nil, "auch ein Treffer aus dem Speicher wird nicht gezeigt")
        #expect(await bed.stored(bed.request()) == nil)
        #expect(bed.transport.calls == 1)
        #expect(bed.dayCounter?.count == 1)
    }

    // MARK: - Netzstatus (A7)

    @Test func offlineDetectedMeansZeroTransportCalls() async throws {
        let bed = try EpisodeSegmentBed()
        bed.online.value = false
        #expect(await bed.segments(bed.request()) == nil)
        #expect(bed.transport.calls == 0)
        #expect(bed.dayCounter == nil, "nichts gebucht")
        #expect(try bed.rowCount() == 0)
    }

    @Test func offlineKeepsStaleMarksUsable() async throws {
        let bed = try EpisodeSegmentBed()
        try bed.seed(age: 90 * day)
        bed.online.value = false
        let segments = await bed.segments(bed.request())
        #expect(segments == IntroDBTestBed.seededSegments)
        #expect(bed.transport.calls == 0)
    }

    @Test func theNetworkFailingDuringTheFetchKeepsTheCacheUsable() async throws {
        let bed = try EpisodeSegmentBed { _ in throw URLError(.networkConnectionLost) }
        try bed.seed(age: 90 * day)
        let segments = await bed.segments(bed.request())
        #expect(segments == IntroDBTestBed.seededSegments)
        #expect(bed.transport.calls == 1)
        let row = try #require(try bed.rows().first)
        #expect(row.segments == IntroDBTestBed.seededSegments, "ein Fehler löscht nie Marken")
        #expect(row.fetchedAt == bed.clock.now.addingTimeInterval(-90 * day), "und frischt die Zeile nicht auf")
    }

    @Test func everyFailureKindKeepsTheStaleMarks() async throws {
        let replies: [IntroDBScriptedTransport.Reply] = [
            { _ in IntroDBTransport.Response(statusCode: 500, data: Data()) },
            { _ in IntroDBTransport.Response(statusCode: 429, data: Data(), retryAfter: 30) },
            { _ in IntroDBFixtures.ok("[]") },
            { _ in IntroDBTransport.Response(statusCode: 302, data: Data()) }
        ]
        for reply in replies {
            let bed = try EpisodeSegmentBed(reply: reply)
            try bed.seed(age: 90 * day)
            #expect(await bed.segments(bed.request()) == IntroDBTestBed.seededSegments)
            #expect(try bed.rows().first?.segments == IntroDBTestBed.seededSegments)
        }
    }

    // MARK: - Ohne Kontext

    @Test func aStartWithoutContextNeverGoesToTheNetwork() async throws {
        let bed = try EpisodeSegmentBed()
        // Keine Zeile: nichts zu zeigen und nichts zu holen.
        #expect(await bed.segments(bed.request(reference: nil)) == nil)
        // Eine abgelaufene Zeile: gezeigt, aber nicht aufgefrischt.
        try bed.seed(age: 90 * day)
        #expect(await bed.segments(bed.request(reference: nil)) == IntroDBTestBed.seededSegments)
        #expect(bed.transport.calls == 0)
        #expect(bed.dayCounter == nil)
    }

    @Test func aBindingFromAnUntrustedContextIsNotShownWithoutContext() async throws {
        let bed = try EpisodeSegmentBed()
        try bed.seed(trusted: false)
        #expect(await bed.stored(bed.request(reference: nil)) == nil)
        #expect(await bed.stored(bed.request(reference: IntroDBTestRefs.a)) == IntroDBTestBed.seededSegments)
    }

    @Test func storedIsReadOnlyAndNeverCallsTheNetwork() async throws {
        let bed = try EpisodeSegmentBed()
        try bed.seed(age: 90 * day)
        #expect(await bed.stored(bed.request()) == IntroDBTestBed.seededSegments)
        #expect(bed.transport.calls == 0)
    }

    // MARK: - Quelle entfernt

    @Test func aRemovedSourceYieldsNoMarksAndNoRequest() async throws {
        let bed = try EpisodeSegmentBed()
        try bed.seed()
        bed.sourceKnown.value = false
        #expect(await bed.segments(bed.request()) == nil)
        #expect(await bed.segments(bed.request(reference: nil)) == nil)
        #expect(await bed.stored(bed.request()) == nil)
        #expect(bed.transport.calls == 0)
    }

    @Test func aSourceRemovedDuringTheFetchGetsNoRow() async throws {
        let bed = try EpisodeSegmentBed()
        let latch = MDBListTestLatch()
        bed.transport.setLatch(latch)
        let task = Task { await bed.segments(bed.request()) }
        await latch.waitForArrivals(1)
        bed.sourceKnown.value = false
        await latch.open()
        #expect(await task.value == nil)
        #expect(try bed.rowCount() == 0)
    }

    @Test func purgeRemovesTheRowsOfOneSourceOnly() async throws {
        let bed = try EpisodeSegmentBed()
        try bed.seed(stream: "a")
        try bed.seed(stream: "b")
        let other = UUID()
        let context = ModelContext(bed.container)
        context.insert(CachedEpisodeSegments(sourceID: other, streamID: "a", imdbID: "tt0123456", season: 1, episode: 1))
        try context.save()

        #expect(await bed.service.purge(sourceID: bed.source))
        let left = try bed.rows()
        #expect(left.map(\.sourceID) == [other])
    }

    // MARK: - Aufräumen und Deckel

    @Test func rowsOlderThanAYearAreRemovedAtTheFirstAccess() async throws {
        let bed = try EpisodeSegmentBed()
        try bed.seed(stream: "old", age: 366 * day)
        try bed.seed(stream: "new", age: 364 * day)
        _ = await bed.stored(bed.request("new"))
        #expect(try bed.rows().map(\.streamID) == ["new"])
    }

    @Test func theTableIsCappedAtFiveThousandRows() async throws {
        let bed = try EpisodeSegmentBed()
        let context = ModelContext(bed.container)
        for index in 0..<IntroDBGateRules.rowLimit {
            context.insert(CachedEpisodeSegments(
                sourceID: bed.source, streamID: "s\(index)", imdbID: "tt0123456", season: 1, episode: 1,
                fetchedAt: bed.clock.now.addingTimeInterval(-TimeInterval(index + 1))
            ))
        }
        try context.save()
        _ = await bed.segments(bed.request("fresh"))
        let rows = try bed.rows()
        #expect(rows.count == IntroDBGateRules.rowLimit)
        #expect(rows.contains { $0.streamID == "fresh" })
        #expect(!rows.contains { $0.streamID == "s\(IntroDBGateRules.rowLimit - 1)" }, "die älteste Zeile ging")
    }
}
