import Foundation
import IPTVModels
import Testing
@testable import IPTVMetadata

/// B-907 PR 6 (Nutzerentscheid E1): Vorab-Abruf beim Anlegen eines Serien-Downloads. Alle Tests fahren den echten
/// `EpisodeSegmentService` mit dem echten `EpisodeSegmentClearance` und einem skriptbaren Test-Transport (kein Netz).
@Suite struct EpisodeSegmentDownloadPrefetchTests {
    /// Hilft beim Warten auf asynchrone Arbeit ohne feste Schlafzeiten als Beweis.
    private func eventually(_ condition: @escaping () async -> Bool) async -> Bool {
        for _ in 0..<400 {
            if await condition() { return true }
            try? await Task.sleep(for: .milliseconds(5))
        }
        return false
    }

    @Test func aNewlyEnqueuedEpisodePrefetchesAndStoresForOfflineRead() async throws {
        let bed = try EpisodeSegmentBed(realClearance: true)
        let prefetch = EpisodeSegmentDownloadPrefetch(provider: bed.service, isEnabled: { bed.enabled.value })

        let accepted = prefetch.enqueue(downloadID: UUID(), request: bed.request("ep-dl-1"))
        #expect(accepted)
        #expect(await eventually { !prefetch.isActive && (try? bed.rowCount()) == 1 })
        #expect(bed.transport.calls == 1)
        #expect(await bed.service.dayCount() == 1)

        // Später im Flugmodus aus `DownloadsScreen` (ohne Kontext, ohne Netz): Marken kommen aus dem lokalen Speicher.
        bed.clearance?.noteOnline(false)
        let offline = await bed.segments(bed.request("ep-dl-1", reference: nil))
        #expect(offline != nil, "offline ohne Kontext aus dem lokalen Speicher lesbar")
        #expect(bed.transport.calls == 1, "null weiterer Netzverkehr beim Offline-Start")
    }

    @Test func withoutAReferenceOrWithSwitchOffNothingIsQueuedOrSent() async throws {
        let bed = try EpisodeSegmentBed(realClearance: true)
        let prefetch = EpisodeSegmentDownloadPrefetch(provider: bed.service, isEnabled: { bed.enabled.value })

        #expect(!prefetch.enqueue(downloadID: UUID(), request: bed.request("ep-1", reference: nil)))
        bed.enabled.value = false
        #expect(!prefetch.enqueue(downloadID: UUID(), request: bed.request("ep-1")))
        #expect(bed.transport.calls == 0)
        #expect(try bed.rowCount() == 0)
    }

    @Test func revokingBeforeEnqueuePreventsLateStart() async throws {
        let bed = try EpisodeSegmentBed(realClearance: true)
        let prefetch = EpisodeSegmentDownloadPrefetch(provider: bed.service, isEnabled: { bed.enabled.value })
        let downloadID = UUID()

        prefetch.revoke(downloadID: downloadID)
        #expect(!prefetch.enqueue(downloadID: downloadID, request: bed.request("ep-cancelled")))
        #expect(!prefetch.isActive && prefetch.pendingCount == 0)
        #expect(bed.transport.calls == 0)
        #expect(try bed.rowCount() == 0)
    }

    @Test func revokingAnInFlightDownloadDiscardsItsResponseAndAdvancesToNext() async throws {
        let bed = try EpisodeSegmentBed(realClearance: true)
        let prefetch = EpisodeSegmentDownloadPrefetch(provider: bed.service, isEnabled: { bed.enabled.value })
        let latch = MDBListTestLatch()
        bed.transport.setLatch(latch)

        let first = UUID()
        let second = UUID()
        #expect(prefetch.enqueue(downloadID: first, request: bed.request("ep-1", reference: IntroDBTestRefs.a)))
        #expect(prefetch.enqueue(downloadID: second, request: bed.request("ep-2", reference: IntroDBTestRefs.b)))
        await latch.waitForArrivals(1)
        #expect(prefetch.pendingCount == 1, "zweite Folge wartet in der eigenen Schlange (höchstens 1 im Dienst)")

        // Erste Folge wird während des Flugs abgebrochen → Freigabe widerrufen, zweite Folge rückt nach.
        prefetch.revoke(downloadID: first)
        bed.transport.setLatch(nil)
        await latch.open()

        #expect(await eventually { !prefetch.isActive && prefetch.pendingCount == 0 })
        let storedIDs = try bed.rows().map(\.streamID)
        #expect(storedIDs == ["ep-2"], "abgebrochene erste Folge schreibt keine Zeile; zweite Folge wird gespeichert")
    }

    @Test func revokingAQueuedDownloadNeverStartsIt() async throws {
        let bed = try EpisodeSegmentBed(realClearance: true)
        let prefetch = EpisodeSegmentDownloadPrefetch(provider: bed.service, isEnabled: { bed.enabled.value })
        let latch = MDBListTestLatch()
        bed.transport.setLatch(latch)

        let first = UUID()
        let second = UUID()
        #expect(prefetch.enqueue(downloadID: first, request: bed.request("ep-1", reference: IntroDBTestRefs.a)))
        #expect(prefetch.enqueue(downloadID: second, request: bed.request("ep-2", reference: IntroDBTestRefs.b)))
        await latch.waitForArrivals(1)

        // Zweite Folge wird noch in der Warteschlange abgebrochen.
        prefetch.revoke(downloadID: second)
        #expect(prefetch.pendingCount == 0)
        await latch.open()

        #expect(await eventually { !prefetch.isActive })
        #expect(bed.transport.calls == 1, "die wartende zweite Folge startete nie")
        #expect(try bed.rows().map(\.streamID) == ["ep-1"])
    }

    @Test func revokeAllStopsActiveAndQueuedAndRejectsStaleEpoch() async throws {
        let bed = try EpisodeSegmentBed(realClearance: true)
        let prefetch = EpisodeSegmentDownloadPrefetch(provider: bed.service, isEnabled: { bed.enabled.value })
        let latch = MDBListTestLatch()
        bed.transport.setLatch(latch)
        let epoch = prefetch.currentEpoch()

        #expect(prefetch.enqueue(downloadID: UUID(), request: bed.request("ep-1", reference: IntroDBTestRefs.a), ifEpoch: epoch))
        #expect(prefetch.enqueue(downloadID: UUID(), request: bed.request("ep-2", reference: IntroDBTestRefs.b), ifEpoch: epoch))
        await latch.waitForArrivals(1)

        // Hintergrund, Jugendschutz-Wechsel oder Reset: alles widerrufen.
        prefetch.revokeAll()
        #expect(!prefetch.isActive && prefetch.pendingCount == 0)
        // Nachzügler derselben Staffelschleife (alte Epoche) wird abgewiesen.
        #expect(!prefetch.enqueue(downloadID: UUID(), request: bed.request("ep-3", reference: IntroDBTestRefs.c), ifEpoch: epoch))

        await latch.open()
        // Kurz auf Auslauf des abgebrochenen Tasks warten.
        try? await Task.sleep(for: .milliseconds(30))
        #expect(bed.transport.calls == 1)
        #expect(try bed.rowCount() == 0, "widerrufene laufende Antwort speichert nichts")
    }

    @Test func revokingASourceStopsItsQueuedAndActivePrefetches() async throws {
        let bed = try EpisodeSegmentBed(realClearance: true)
        let otherSource = UUID()
        bed.clearance?.publishSources([bed.source, otherSource])
        let prefetch = EpisodeSegmentDownloadPrefetch(provider: bed.service, isEnabled: { bed.enabled.value })
        let latch = MDBListTestLatch()
        bed.transport.setLatch(latch)

        #expect(prefetch.enqueue(downloadID: UUID(), request: bed.request("ep-1", reference: IntroDBTestRefs.a)))
        #expect(prefetch.enqueue(downloadID: UUID(), request: bed.request("ep-2", reference: IntroDBTestRefs.b)))
        #expect(prefetch.enqueue(
            downloadID: UUID(),
            request: EpisodeSegmentRequest(sourceID: otherSource, streamID: "ep-other", reference: IntroDBTestRefs.c)
        ))
        await latch.waitForArrivals(1)

        prefetch.revoke(sourceID: bed.source)
        bed.transport.setLatch(nil)
        await latch.open()

        #expect(await eventually { !prefetch.isActive && prefetch.pendingCount == 0 })
        #expect(try bed.rows().map(\.streamID) == ["ep-other"], "nur die andere lebende Quelle wird gespeichert")
    }

    @Test func aSeasonDownloadOnlyHoldsOneSlotAndRespectsOfflineAndDayCap() async throws {
        let bed = try EpisodeSegmentBed(realClearance: true)
        let prefetch = EpisodeSegmentDownloadPrefetch(provider: bed.service, isEnabled: { bed.enabled.value })

        // Offline: nichts startet, keine Buchung.
        bed.clearance?.noteOnline(false)
        #expect(prefetch.enqueue(downloadID: UUID(), request: bed.request("ep-offline", reference: IntroDBTestRefs.a)))
        #expect(await eventually { !prefetch.isActive })
        #expect(bed.transport.calls == 0)
        #expect(await bed.service.dayCount() == 0)

        // Online: eine Staffel von 3 Folgen läuft seriell, höchste Gleichzeitigkeit im Transport bleibt 1.
        bed.clearance?.noteOnline(true)
        let refs = [IntroDBTestRefs.a, IntroDBTestRefs.b, IntroDBTestRefs.c]
        for (index, ref) in refs.enumerated() {
            #expect(prefetch.enqueue(downloadID: UUID(), request: bed.request("ep-\(index)", reference: ref)))
        }
        #expect(await eventually { !prefetch.isActive && prefetch.pendingCount == 0 && (try? bed.rowCount()) == 3 })
        #expect(bed.transport.peakInFlight == 1)
        #expect(bed.transport.calls == 3)
        #expect(await bed.service.dayCount() == 3)
    }

    @Test func duplicateDownloadIDIsIgnoredWhileActiveOrQueued() async throws {
        let bed = try EpisodeSegmentBed(realClearance: true)
        let prefetch = EpisodeSegmentDownloadPrefetch(provider: bed.service, isEnabled: { bed.enabled.value })
        let latch = MDBListTestLatch()
        bed.transport.setLatch(latch)
        let activeID = UUID()
        let queuedID = UUID()

        #expect(prefetch.enqueue(downloadID: activeID, request: bed.request("ep-1", reference: IntroDBTestRefs.a)))
        await latch.waitForArrivals(1)
        #expect(!prefetch.enqueue(downloadID: activeID, request: bed.request("ep-1", reference: IntroDBTestRefs.a)))
        #expect(prefetch.enqueue(downloadID: queuedID, request: bed.request("ep-2", reference: IntroDBTestRefs.b)))
        #expect(!prefetch.enqueue(downloadID: queuedID, request: bed.request("ep-2", reference: IntroDBTestRefs.b)))
        #expect(prefetch.pendingCount == 1)

        bed.transport.setLatch(nil)
        await latch.open()
        #expect(await eventually { !prefetch.isActive && prefetch.pendingCount == 0 })
        #expect(bed.transport.calls == 2)
    }

    @Test func queueAndRevokedRingRespectTheirBounds() async throws {
        let bed = try EpisodeSegmentBed(realClearance: true)
        let prefetch = EpisodeSegmentDownloadPrefetch(provider: bed.service, isEnabled: { bed.enabled.value })
        let latch = MDBListTestLatch()
        bed.transport.setLatch(latch)

        // Erster Eintrag belegt den aktiven Platz; danach passen genau `maxQueue` Einträge in die Warteschlange.
        #expect(prefetch.enqueue(downloadID: UUID(), request: bed.request("active", reference: IntroDBTestRefs.a)))
        await latch.waitForArrivals(1)
        for idx in 0..<EpisodeSegmentDownloadPrefetch.maxQueue {
            #expect(prefetch.enqueue(downloadID: UUID(), request: bed.request("q-\(idx)", reference: IntroDBTestRefs.b)))
        }
        #expect(!prefetch.enqueue(downloadID: UUID(), request: bed.request("overflow", reference: IntroDBTestRefs.c)))
        #expect(prefetch.pendingCount == EpisodeSegmentDownloadPrefetch.maxQueue)
        prefetch.revokeAll()
        await latch.open()
        #expect(await eventually { !prefetch.isActive && prefetch.pendingCount == 0 })

        // Widerrufsring (`maxRevoked`): nach `maxRevoked + 1` Widerrufen ist der älteste Eintrag verdrängt,
        // der neueste bleibt blockiert.
        let oldest = UUID()
        prefetch.revoke(downloadID: oldest)
        var newest = UUID()
        for _ in 0..<EpisodeSegmentDownloadPrefetch.maxRevoked {
            newest = UUID()
            prefetch.revoke(downloadID: newest)
        }
        bed.transport.setLatch(nil)
        #expect(!prefetch.enqueue(downloadID: newest, request: bed.request("blocked", reference: IntroDBTestRefs.a)))
        #expect(prefetch.enqueue(downloadID: oldest, request: bed.request("evicted", reference: IntroDBTestRefs.a)))
        #expect(await eventually { !prefetch.isActive })
    }

    @Test func turningSwitchOffMidSeasonDrainsRemainingQueue() async throws {
        let bed = try EpisodeSegmentBed(realClearance: true)
        let prefetch = EpisodeSegmentDownloadPrefetch(provider: bed.service, isEnabled: { bed.enabled.value })
        let latch = MDBListTestLatch()
        bed.transport.setLatch(latch)

        #expect(prefetch.enqueue(downloadID: UUID(), request: bed.request("ep-1", reference: IntroDBTestRefs.a)))
        #expect(prefetch.enqueue(downloadID: UUID(), request: bed.request("ep-2", reference: IntroDBTestRefs.b)))
        #expect(prefetch.enqueue(downloadID: UUID(), request: bed.request("ep-3", reference: IntroDBTestRefs.c)))
        await latch.waitForArrivals(1)

        bed.enabled.value = false
        bed.transport.setLatch(nil)
        await latch.open()

        #expect(await eventually { !prefetch.isActive && prefetch.pendingCount == 0 })
        #expect(bed.transport.calls == 1, "wartende Folgen 2 und 3 starten nicht nach Schalter-Aus")
        #expect(try bed.rowCount() == 0, "auch die laufende Folge 1 speichert nach Schalter-Aus nichts")
    }
}
