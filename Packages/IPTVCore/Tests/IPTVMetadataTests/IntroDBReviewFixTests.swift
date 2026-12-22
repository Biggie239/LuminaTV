import Foundation
import IPTVModels
import SwiftData
import Synchronization
import Testing
@testable import IPTVMetadata

private let day: TimeInterval = 24 * 60 * 60

/// PR #783 (B-907): atomarer Transportstart, Offline ohne Warten,
/// Formatfehler statt „nichts gefunden“, Einfügen und Deckel in einem Speichern.
@Suite struct IntroDBReviewFixTests {
    // MARK: Widerruf und Transportstart sind atomar

    @Test func afterRevokeReturnsNoStartCanRun() {
        let source = EpisodeSegmentPermitSource()
        let permit = source.permit()
        source.revoke()
        var ran = false
        #expect(!permit.performIfValid { ran = true })
        #expect(!ran)
    }

    @Test func revokeWaitsForAStartThatIsAlreadyRunning() async {
        let source = EpisodeSegmentPermitSource()
        let permit = source.permit()
        let events = Mutex<[String]>([])
        let entered = IntroDBTestFlag(false)
        let starter = Task.detached {
            permit.performIfValid {
                events.withLock { $0.append("start-begin") }
                entered.value = true
                Thread.sleep(forTimeInterval: 0.2)
                events.withLock { $0.append("start-end") }
            }
        }
        while !entered.value { await Task.yield() }
        source.revoke()
        events.withLock { $0.append("revoked") }
        _ = await starter.value
        #expect(events.withLock { $0 } == ["start-begin", "start-end", "revoked"])
    }

    @Test func aRevokeBetweenAdmissionAndStartSendsNothing() async throws {
        let bed = try EpisodeSegmentBed()
        let source = EpisodeSegmentPermitSource()
        // Die Schranke des Transports ist der letzte Punkt vor dem Netz: Widerruf genau davor.
        bed.transport.beforeGate = { source.revoke() }
        #expect(await bed.segments(bed.request(), permit: source.permit()) == nil)
        #expect(bed.transport.calls == 0, "kein Auftrag nach abgeschlossenem Widerruf")
        #expect(try bed.rowCount() == 0)
    }

    @Test func theStartGateAlsoChecksSwitchNetworkAndSource() async throws {
        for flip in ["enabled", "online", "source"] {
            let bed = try EpisodeSegmentBed()
            bed.transport.beforeGate = {
                switch flip {
                case "enabled": bed.enabled.value = false
                case "online": bed.online.value = false
                default: bed.sourceKnown.value = false
                }
            }
            _ = await bed.segments(bed.request())
            #expect(bed.transport.calls == 0, "\(flip) kippt kurz vor dem Start")
        }
    }

    // MARK: Offline wartet nicht auf einen fremden Abruf

    @Test func anOfflineStartReturnsStoredMarksWithoutWaitingForTheSlot() async throws {
        let bed = try EpisodeSegmentBed()
        try bed.seed(age: 90 * day)
        let latch = MDBListTestLatch()
        bed.transport.setLatch(latch)
        let other = Task { await bed.segments(bed.request("ep-2", reference: IntroDBTestRefs.c)) }
        await latch.waitForArrivals(1)

        bed.online.value = false
        let shown = await bed.segments(bed.request())
        #expect(shown == IntroDBTestBed.seededSegments, "kam, während der fremde Abruf noch hing")
        #expect(await bed.service.waitingCount == 0)
        await latch.open()
        _ = await other.value
        #expect(bed.transport.calls == 1)
    }

    // MARK: Formatfehler löschen keine Marken

    @Test(arguments: [
        #"{"error":"upstream unavailable"}"#,
        #"{"intro":"kaputt","recap":7,"outro":[]}"#,
        #"{"intro":null,"recap":null}"#,
        #"{"intro":null,"recap":"kaputt","outro":null}"#
    ])
    func anUnrecognisableAnswerIsABadResponse(json: String) {
        #expect(throws: IntroDBError.badResponse) { try IntroDBDTOs.outcome(from: Data(json.utf8)) }
    }

    @Test func explicitNullsStayNotFound() throws {
        let json = #"{"intro":null,"recap":null,"outro":null,"no_intro":true}"#
        #expect(try IntroDBDTOs.outcome(from: Data(json.utf8)) == .notFound(IntroDBNoFlags(intro: true)))
    }

    @Test func aMalformedAnswerKeepsTheStaleMarksAndTheirTimestamp() async throws {
        let bed = try EpisodeSegmentBed { _ in IntroDBFixtures.ok(#"{"error":"upstream unavailable"}"#) }
        try bed.seed(age: 90 * day)
        let before = try #require(try bed.rows().first?.fetchedAt)
        #expect(await bed.segments(bed.request()) == IntroDBTestBed.seededSegments)
        let row = try #require(try bed.rows().first)
        #expect(row.segments == IntroDBTestBed.seededSegments)
        #expect(row.fetchedAt == before, "kein neuer Zeitstempel, keine Sieben-Tage-Sperre")
        #expect(row.resultKind == .found)
    }

    // MARK: Einfügen und Deckel in einem Speichern

    @Test func aFailedSaveAtTheCapLeavesTheTableUnchanged() throws {
        let bed = try EpisodeSegmentBed()
        let context = ModelContext(bed.container)
        for index in 0..<IntroDBGateRules.rowLimit {
            context.insert(CachedEpisodeSegments(
                sourceID: bed.source, streamID: "s\(index)", imdbID: "tt0123456", season: 1, episode: 1,
                fetchedAt: bed.clock.now.addingTimeInterval(-TimeInterval(index + 1))
            ))
        }
        try context.save()
        let table = EpisodeSegmentsTable(context: ModelContext(bed.container))
        let quiesce = ActivityQuiesce()
        quiesce.engage()
        ActivityQuiesce.$current.withValue(quiesce) {
            #expect(throws: (any Error).self) {
                try table.store(
                    .found(IntroDBTestBed.seededSegments, IntroDBNoFlags()), sourceID: bed.source,
                    streamID: "fresh", reference: IntroDBTestRefs.a, fetchedAt: bed.clock.now
                )
            }
        }
        let rows = try bed.rows()
        #expect(rows.count == IntroDBGateRules.rowLimit)
        #expect(!rows.contains { $0.streamID == "fresh" })
        #expect(rows.contains { $0.streamID == "s\(IntroDBGateRules.rowLimit - 1)" }, "nichts geräumt")
    }

    @Test func transactRollsBackWhenTheBodyThrowsBeforeTheSave() throws {
        struct Boom: Error {}
        let bed = try EpisodeSegmentBed()
        let context = ModelContext(bed.container)
        let table = EpisodeSegmentsTable(context: context)
        #expect(throws: Boom.self) {
            try table.transact {
                context.insert(CachedEpisodeSegments(sourceID: bed.source, streamID: "half", imdbID: "tt0123456", season: 1, episode: 1))
                throw Boom()
            }
        }
        // Ein späteres Speichern desselben Kontexts darf die halbe Änderung nicht mitschreiben.
        try context.save()
        #expect(try bed.rowCount() == 0)
    }
}
