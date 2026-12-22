import Foundation
import IPTVModels
import SwiftData
import Testing
@testable import IPTVMetadata

/// A5, Rennen **ohne vorhandene Zeile** (B-907): Laufen zwei Abrufe für denselben Stream mit verschiedenen
/// Referenzen, gilt nur der zuletzt gestartete. `bind` kann hier nichts entwerten, weil es noch keine Zeile
/// gibt; die jüngste angeforderte Referenz im Dienst trägt die Regel an Zulassung und Schreibstelle.
@Suite struct EpisodeSegmentLatestReferenceTests {
    private let refA = IntroDBTestRefs.a
    private let refB = IntroDBTestRefs.b

    @Test func withoutARowTheNewerReferenceWinsAndTheOlderAnswerIsNotWritten() async throws {
        let bed = try EpisodeSegmentBed { _ in IntroDBFixtures.ok(IntroDBFixtures.introOnly) }
        #expect(try bed.rowCount() == 0)
        let latch = MDBListTestLatch()
        bed.transport.setLatch(latch)
        let older = Task { await bed.segments(bed.request(reference: refA)) }
        await latch.waitForArrivals(1)

        let newer = Task { await bed.segments(bed.request(reference: refB)) }
        #expect(await mdblistEventually { await bed.service.waitingCount == 1 })
        await latch.open()

        #expect(await older.value == nil, "die Antwort für A gehört nicht mehr zur Folge")
        #expect(await newer.value?.intro == SkipSegment(kind: .intro, start: 20, end: 80))
        let row = try #require(try bed.rows().first)
        #expect(row.reference == refB)
        #expect(try bed.rowCount() == 1)
    }

    @Test func anOlderWaiterForTheSameStreamIsNeverSent() async throws {
        let bed = try EpisodeSegmentBed { _ in IntroDBFixtures.ok(IntroDBFixtures.introOnly) }
        let latch = MDBListTestLatch()
        bed.transport.setLatch(latch)
        // Eine andere Folge belegt den einen Platz.
        let blocker = Task { await bed.segments(bed.request("ep-2", reference: refA)) }
        await latch.waitForArrivals(1)

        let older = Task { await bed.segments(bed.request(reference: refA)) }
        #expect(await mdblistEventually { await bed.service.waitingCount == 1 })
        let newer = Task { await bed.segments(bed.request(reference: refB)) }
        #expect(await mdblistEventually { await bed.service.waitingCount == 2 })
        await latch.open()

        _ = await blocker.value
        #expect(await older.value == nil)
        #expect(await newer.value != nil)
        // Gesendet wurden nur die belegende Folge und B — die überholte Anfrage für A ging nie hinaus.
        #expect(bed.transport.calls == 2)
        let sentForStream = bed.transport.requests.dropFirst().compactMap(\.url).compactMap {
            URLComponents(url: $0, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "episode" }?.value
        }
        #expect(sentForStream == [String(refB.numbering.episode)])
    }
}
