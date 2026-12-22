import Foundation
import IPTVModels
import IPTVSync
import Testing
@testable import IPTVMetadata

/// Eine Freigabe zum Senden oder Speichern gilt nur, solange der Netzpegel (online, Vordergrund)
/// **zum Schreibzeitpunkt** gilt. `online` steht hier für den Pegel der App („online und nicht im Hintergrund“).
@Suite struct EpisodeSegmentServiceNetworkLevelTests {
    @Test func aResponseArrivingInTheBackgroundIsNeitherStoredNorDelivered() async throws {
        let bed = try EpisodeSegmentBed()
        let latch = MDBListTestLatch()
        bed.transport.setLatch(latch)
        let task = Task { await bed.segments(bed.request()) }
        await latch.waitForArrivals(1)

        bed.online.value = false
        await latch.open()

        #expect(await task.value == nil, "nichts wird ausgegeben")
        #expect(try bed.rowCount() == 0, "und nichts wird gespeichert")
        #expect(bed.transport.calls == 1)
    }

    @Test func aReturnToTheForegroundBeforeTheResponseStoresIt() async throws {
        let bed = try EpisodeSegmentBed()
        let latch = MDBListTestLatch()
        bed.transport.setLatch(latch)
        let task = Task { await bed.segments(bed.request()) }
        await latch.waitForArrivals(1)

        bed.online.value = false
        bed.online.value = true
        await latch.open()

        #expect(await task.value != nil, "dokumentiert: Die Anfrage lief im Vordergrund, es wird nichts Neues gesendet")
        #expect(try bed.rowCount() == 1)
        #expect(bed.transport.calls == 1)
    }

    @Test func aBackgroundResponseNeverReplacesAStoredRowOfTheSameStream() async throws {
        let bed = try EpisodeSegmentBed()
        try bed.seed(reference: IntroDBTestRefs.a, age: 40 * 24 * 3_600)
        let before = try bed.rows().map(\.fetchedAt)
        let latch = MDBListTestLatch()
        bed.transport.setLatch(latch)
        let task = Task { await bed.segments(bed.request()) }
        await latch.waitForArrivals(1)

        bed.online.value = false
        await latch.open()

        // Nur das Lesen aus dem Speicher (ohne Netzpegel) bleibt erlaubt: die alte Zeile gleicher Referenz.
        #expect(await task.value == IntroDBTestBed.seededSegments)
        #expect(try bed.rows().map(\.fetchedAt) == before, "die frische Antwort wurde nicht gespeichert")
    }

    // A6 (Wechsel zwischen Vorbereitung und Commit) liegt seit dem Neuaufbau des Freigabefensters in
    // `EpisodeSegmentServiceClearanceTests`: Dort feuert der Schließer parametrisiert (Hintergrund, offline, Quelle
    // entfernt, Liste unbestätigt, Schalter aus) nach der Vorprüfung und vor dem Fenster — am echten Fenster. Ein
    // Haken im Save kann das nicht mehr nachstellen, weil der Save unter der Fenstersperre läuft.

    @Test func aRequestWaitingForTheSlotSendsNothingAfterTheBackgroundSwitch() async throws {
        let bed = try EpisodeSegmentBed()
        let latch = MDBListTestLatch()
        bed.transport.setLatch(latch)
        let first = Task { await bed.segments(bed.request("one")) }
        await latch.waitForArrivals(1)
        let second = Task { await bed.segments(bed.request("two")) }
        #expect(await mdblistEventually { await bed.service.waitingCount == 1 })

        bed.online.value = false
        await latch.open()

        #expect(await first.value == nil)
        #expect(await second.value == nil)
        #expect(bed.transport.calls == 1, "die wartende Anfrage ging nie ins Netz")
        #expect(try bed.rowCount() == 0)
    }

    @Test func aStartInTheBackgroundSendsNothing() async throws {
        let bed = try EpisodeSegmentBed()
        bed.online.value = false
        #expect(await bed.segments(bed.request()) == nil)
        #expect(bed.transport.calls == 0)
    }

    @Test func theSwitchTurnedOffDuringTheFlightStoresNothing() async throws {
        let bed = try EpisodeSegmentBed()
        let latch = MDBListTestLatch()
        bed.transport.setLatch(latch)
        let task = Task { await bed.segments(bed.request()) }
        await latch.waitForArrivals(1)

        bed.enabled.value = false
        await latch.open()

        #expect(await task.value == nil)
        #expect(try bed.rowCount() == 0)
    }

    @Test func readingTheStoreNeedsNoNetworkLevel() async throws {
        let bed = try EpisodeSegmentBed()
        try bed.seed()
        bed.online.value = false
        #expect(await bed.stored(bed.request(reference: nil)) == IntroDBTestBed.seededSegments, "Rückkehr aus Bild-in-Bild")
        #expect(bed.transport.calls == 0)
    }
}
