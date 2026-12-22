import Foundation
import SwiftData
import Testing
import IPTVModels
@testable import IPTVMetadata

/// B-907 PR 5a (G5, Grenzliste 22): Entfernte Quellen verlieren ihre Zeitmarken. Waisen sind die Vereinigung aus
/// Tabelle, laufenden Bindungen und entwerteten Zeilen, abzüglich der bekannten Quellen.
@Suite("EpisodeSegmentService – entfernte Quellen räumen")
struct EpisodeSegmentServicePurgeRemovedTests {
    private func seedOtherSource(_ bed: EpisodeSegmentBed) throws -> UUID {
        let other = UUID()
        let context = ModelContext(bed.container)
        context.insert(CachedEpisodeSegments(sourceID: other, streamID: "a", imdbID: "tt0123456", season: 1, episode: 1))
        try context.save()
        return other
    }

    @Test func purgeRemovedSourcesDeletesOnlyOrphans() async throws {
        let bed = try EpisodeSegmentBed()
        try bed.seed(stream: "a")
        try bed.seed(stream: "b")
        let other = try seedOtherSource(bed)

        #expect(await bed.service.purgeRemovedSources(known: [bed.source, other]).purged == 0)
        #expect(try bed.rowCount() == 3, "alle Quellen bekannt: nichts wird gelöscht")

        #expect(await bed.service.purgeRemovedSources(known: [other]).purged == 1)
        #expect(try bed.rows().map(\.sourceID) == [other])

        #expect(await bed.service.purgeRemovedSources(known: [other]).purged == 0, "ein zweiter Lauf findet keine Waise")
    }

    @Test func purgeRemovedSourcesInvalidatesRunningOrders() async throws {
        let bed = try EpisodeSegmentBed()
        try bed.seed(stream: "other-episode", reference: IntroDBTestRefs.b)
        let latch = MDBListTestLatch()
        bed.transport.setLatch(latch)
        let task = Task { await bed.segments(bed.request()) }
        await latch.waitForArrivals(1)

        #expect(await bed.service.purgeRemovedSources(known: []).purged == 1)
        await latch.open()
        #expect(await task.value == nil, "die Antwort eines entwerteten Auftrags wird nie eingebaut")
        #expect(try bed.rowCount() == 0, "weder die alte Zeile noch die späte Antwort bleiben stehen")
    }

    @Test func aSourceWithARunningFirstFetchAndNoRowIsPurged() async throws {
        let bed = try EpisodeSegmentBed()
        #expect(try bed.rowCount() == 0)
        let latch = MDBListTestLatch()
        bed.transport.setLatch(latch)
        let task = Task { await bed.segments(bed.request()) }
        await latch.waitForArrivals(1)

        // Die Quelle steht nur in den Bindungen, nicht in der Tabelle.
        #expect(await bed.service.purgeRemovedSources(known: []).purged == 1)
        await latch.open()
        #expect(await task.value == nil)
        #expect(try bed.rowCount() == 0, "die späte Antwort einer entfernten Quelle schreibt keine Zeile")
    }

    @Test func aFailedDeleteLeavesRowsInvisible() async throws {
        let bed = try EpisodeSegmentBed()
        try bed.seed(reference: IntroDBTestRefs.a)
        bed.online.value = false
        bed.saveFails.value = true
        _ = await bed.segments(bed.request(reference: IntroDBTestRefs.b))
        bed.saveFails.value = false
        bed.sourceKnown.value = false

        let quiesce = ActivityQuiesce()
        let purged = await ActivityQuiesce.$current.withValue(quiesce) { () async -> EpisodeSegmentPurgeResult in
            quiesce.engage()
            defer { quiesce.release() }
            return await bed.service.purgeRemovedSources(known: [])
        }
        #expect(purged == EpisodeSegmentPurgeResult(purged: 0, isComplete: false), "das Löschen wurde abgewiesen: nichts gezählt, unvollständig")
        #expect(try bed.rowCount() == 1, "die Zeile bleibt physisch stehen")
        #expect(await bed.service.isRetired(bed.request(reference: IntroDBTestRefs.a)), "und bleibt entwertet")
        #expect(await bed.stored(bed.request(reference: nil)) == nil)
        #expect(await bed.segments(bed.request(reference: IntroDBTestRefs.a)) == nil)
        #expect(bed.transport.calls == 0)

        // Der nächste Lauf räumt sie, sobald das Löschen geht.
        #expect(await bed.service.purgeRemovedSources(known: []) == EpisodeSegmentPurgeResult(purged: 1, isComplete: true))
        #expect(try bed.rowCount() == 0)
    }

    // MARK: Fehler heißen „unvollständig“ und heilen ohne neuen Auslöser

    @Test func aCompleteRunReportsComplete() async throws {
        let bed = try EpisodeSegmentBed()
        try bed.seed(stream: "a")
        #expect(await bed.service.purgeRemovedSources(known: [bed.source]) == EpisodeSegmentPurgeResult(purged: 0, isComplete: true))
        #expect(await bed.service.purgeRemovedSources(known: []) == EpisodeSegmentPurgeResult(purged: 1, isComplete: true))
    }

    @Test func anUnreadableInventoryIsIncompleteAndHealsOnTheNextRunWithoutAChange() async throws {
        let bed = try EpisodeSegmentBed()
        try bed.seed(stream: "a")
        let other = try seedOtherSource(bed)
        bed.sourceKnown.value = false
        bed.inventoryFails.value = true

        let failed = await bed.service.purgeRemovedSources(known: [other])
        #expect(!failed.isComplete, "ein Lesefehler im Inventar ist unvollständig")
        #expect(try bed.rowCount() == 2, "nichts wurde geraten oder gelöscht")
        // Während des Fehlers: keine Anfrage und keine Speicherung für die entfernte Quelle.
        #expect(await bed.segments(bed.request(reference: IntroDBTestRefs.b)) == nil)
        #expect(bed.transport.calls == 0)
        #expect(try bed.rowCount() == 2)

        bed.inventoryFails.value = false
        #expect(await bed.service.purgeRemovedSources(known: [other]) == EpisodeSegmentPurgeResult(purged: 1, isComplete: true))
        #expect(try bed.rows().map(\.sourceID) == [other], "die Zeilen der lebenden Quelle bleiben erhalten")
    }

    @Test func aRunningOrderOfARemovedSourceIsStillInvalidatedWhenTheInventoryFails() async throws {
        let bed = try EpisodeSegmentBed()
        let latch = MDBListTestLatch()
        bed.transport.setLatch(latch)
        let task = Task { await bed.segments(bed.request()) }
        await latch.waitForArrivals(1)
        bed.inventoryFails.value = true

        #expect(await bed.service.purgeRemovedSources(known: []) == EpisodeSegmentPurgeResult(purged: 1, isComplete: false))
        await latch.open()
        #expect(await task.value == nil)
        #expect(try bed.rowCount() == 0, "die späte Antwort der entfernten Quelle wird nicht gespeichert")
    }
}
