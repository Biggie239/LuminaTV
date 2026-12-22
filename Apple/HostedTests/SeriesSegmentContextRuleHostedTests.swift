import Foundation
import Testing
import IPTVDownloads
import IPTVMetadata
import IPTVModels
import IPTVProviders
@testable import IPTVSync
@testable import IPTVPlayer_iOS

/// B-907 PR 5b (Grenzliste Zeile 15): Eine Detailseite gibt die IMDb-Nummer nur bei **verbindlichem** Ergebnis und
/// **vertrauenswürdiger** Zuordnung weiter. Vorläufig, schwach und ohne Nummer liefern nichts.
@Suite struct SeriesSegmentContextRuleHostedTests {
    private func state(quality: TMDBMatchQuality, imdbID: String?) -> SeriesTMDBState {
        SeriesTMDBState(
            match: TMDBMatch(details: TMDBTitleDetails(tmdbID: 7, mediaType: .tv, imdbID: imdbID), quality: quality),
            rich: nil
        )
    }

    @Test func aBindingTrustedMatchWithAnIMDbIDGivesTheID() {
        #expect(SeriesSegmentContextRule.imdbID(for: state(quality: .trusted, imdbID: "tt0903747"), isBinding: true) == "tt0903747")
    }

    @Test func aProvisionalMatchGivesNothing() {
        #expect(SeriesSegmentContextRule.imdbID(for: state(quality: .trusted, imdbID: "tt0903747"), isBinding: false) == nil)
    }

    @Test func aWeakMatchGivesNothing() {
        #expect(SeriesSegmentContextRule.imdbID(for: state(quality: .weak, imdbID: "tt0903747"), isBinding: true) == nil)
    }

    @Test func aTrustedMatchWithoutAnIMDbIDGivesNothing() {
        #expect(SeriesSegmentContextRule.imdbID(for: state(quality: .trusted, imdbID: nil), isBinding: true) == nil)
    }

    @Test func noMatchGivesNothing() {
        #expect(SeriesSegmentContextRule.imdbID(for: nil, isBinding: true) == nil)
        #expect(SeriesSegmentContextRule.imdbID(for: nil, isBinding: false) == nil)
    }

    /// Grenzliste Zeile 3: Die Rückkehr aus Bild-in-Bild übernimmt den Kontext nie, ein frischer Start schon.
    @MainActor
    @Test func aPiPReturnDropsTheContext() {
        let context = SeriesSegmentContext()
        context.imdbID = "tt0903747"
        #expect(SeriesSegmentContextRule.carried(context, isRestoringFromPiP: true) == nil)
        #expect(SeriesSegmentContextRule.carried(context, isRestoringFromPiP: false) === context)
        #expect(SeriesSegmentContextRule.carried(nil, isRestoringFromPiP: false) == nil)
    }
}

/// B-907 PR 6 (Nutzerentscheid E1, Grenzliste Zeile 8 und 9): Vorab-Abruf beim Anlegen eines Serien-Downloads,
/// synchroner Widerruf über `DownloadUIController.attaching(_:)` und Offline-Abruf aus `DownloadsScreen`.
@Suite(.serialized)
@MainActor
struct DownloadSegmentPrefetchHostedTests {
    private static let introJSON = Data(
        (#"{"intro":{"start_sec":12,"end_sec":68,"submission_count":5},"#
            + #""recap":null,"outro":null,"post_credits":null,"no_intro":false,"no_recap":false,"no_outro":false}"#).utf8
    )

    nonisolated private static func snapshot(
        for request: DownloadRequest, id: UUID = UUID(), status: DownloadStatus = .queued
    ) -> DownloadSnapshot {
        DownloadSnapshot(
            id: id, streamID: request.streamID, sourceID: request.sourceID, kind: request.kind,
            displayTitle: request.displayTitle, episodeSeriesTitle: request.episodeSeriesTitle,
            containerExtension: request.containerExtension, normalizedStreamKey: request.normalizedStreamKey,
            currentAttemptID: nil, retainedAttemptIDs: [], relativeFilePath: nil, byteCount: 0,
            expectedByteCount: nil, allowsCellular: request.allowsCellular, cellularStalled: false,
            cellularSynthesized: false, status: status, failureReason: nil, createdAt: Date(),
            providerArtworkURL: request.providerArtworkURL, groupTitle: request.groupTitle,
            parentSeriesStreamID: request.parentSeriesStreamID
        )
    }

    private func makeController(
        prefetch: EpisodeSegmentDownloadPrefetch,
        acceptsEnqueue: Bool = true,
        enqueueStatus: DownloadStatus = .queued
    ) -> DownloadUIController {
        DownloadUIController(
            acquireLease: { _ in .unavailable },
            releaseLease: { _ in },
            enqueue: { request in acceptsEnqueue ? Self.snapshot(for: request, status: enqueueStatus) : nil },
            cancelDownload: { _ in .done },
            removeDownload: { _ in .done },
            removeIdleDownload: { _ in .done }
        ).attaching(prefetch)
    }

    private func episodeSeed(
        sourceID: UUID, streamID: String = "ep-101", season: Int = 1, episode: Int = 2
    ) throws -> DownloadRequestSeed {
        let playable = PlayableItem(
            streamID: streamID, title: "Serie — Folge \(episode)", kind: .series,
            sourceID: sourceID, seriesTitle: "Serie",
            episodeNumbering: EpisodeNumbering(season: season, episode: episode)
        )
        return try #require(DownloadRequestSeed(item: playable))
    }

    @Test func enqueuingAnEpisodeDownloadPrefetchesAndOfflineDownloadsPlaybackReadsItWithoutNetwork() async throws {
        let bed = try WiringBed()
        defer { bed.tearDown() }
        bed.counter.setResponseData(Self.introJSON)
        nonisolated(unsafe) let defaults = bed.defaults
        let prefetch = EpisodeSegmentDownloadPrefetch(
            provider: bed.service, isEnabled: { SkipOfferSetting.isEnabled(defaults) }
        )
        let controller = makeController(prefetch: prefetch)
        let seed = try episodeSeed(sourceID: bed.source)

        let created = await controller.start(seed, allowsCellular: false, seriesIMDbID: "tt0903747")
        let completed = try #require(created)
        #expect(await bed.eventually { (try? bed.rowCount()) == 1 })
        #expect(bed.counter.started == 1)

        // Flugmodus: Abspielen aus `DownloadsScreen` baut `PlayableItem(download:)` (ohne Nummern, ohne Kontext).
        bed.clearance.noteOnline(false)
        let offlineItem = PlayableItem(download: completed)
        #expect(offlineItem.episodeNumbering == nil && offlineItem.sourceID == bed.source)
        let delivery = await bed.service.segments(
            for: EpisodeSegmentRequest(sourceID: bed.source, streamID: offlineItem.streamID, reference: nil),
            permit: EpisodeSegmentPermitSource().permit()
        )
        var shown: EpisodeSegments?
        delivery.apply { shown = $0 }
        #expect(shown?.intro?.start == 12 && shown?.intro?.end == 68, "die vorab geladenen Zeitmarken erscheinen im Flugmodus ohne Netz")
        #expect(bed.counter.started == 1, "null weiterer Netzverkehr beim Offline-Start")
    }

    @Test func aMovieDownloadOrMissingIMDbOrRetryOrRejectionNeverPrefetches() async throws {
        let bed = try WiringBed()
        defer { bed.tearDown() }
        let prefetch = EpisodeSegmentDownloadPrefetch(provider: bed.service)
        let controller = makeController(prefetch: prefetch)

        let movieItem = PlayableItem(streamID: "m-1", title: "Film", kind: .vod, sourceID: bed.source)
        let movieSeed = try #require(DownloadRequestSeed(item: movieItem))
        _ = await controller.start(movieSeed, allowsCellular: false, seriesIMDbID: "tt0903747")

        let seriesSeed = try episodeSeed(sourceID: bed.source)
        _ = await controller.start(seriesSeed, allowsCellular: false, seriesIMDbID: nil)

        let existing = Self.snapshot(for: seriesSeed.request(allowsCellular: false), status: .failed)
        let retrySeed = try #require(DownloadRequestSeed(snapshot: existing))
        #expect(retrySeed.episodeNumbering == nil, "Wiederholungen tragen keine Nummern")
        _ = await controller.retry(retrySeed, id: existing.id, allowsCellular: true)

        let rejecting = makeController(prefetch: prefetch, acceptsEnqueue: false)
        _ = await rejecting.start(seriesSeed, allowsCellular: false, seriesIMDbID: "tt0903747")

        let alreadyDone = makeController(prefetch: prefetch, enqueueStatus: .completed)
        _ = await alreadyDone.start(seriesSeed, allowsCellular: false, seriesIMDbID: "tt0903747")

        try? await Task.sleep(for: .milliseconds(30))
        #expect(bed.counter.prepared == 0 && bed.counter.started == 0)
        #expect(try bed.rowCount() == 0)
    }

    @Test func cancellingAndRemovingViaControllerRevokeInFlightPrefetch() async throws {
        for action in ["cancel", "remove", "removeIdle"] {
            let bed = try WiringBed()
            defer { bed.tearDown() }
            let prefetch = EpisodeSegmentDownloadPrefetch(provider: bed.service)
            let controller = makeController(prefetch: prefetch)
            let gate = bed.counter.holdResponses()
            let seed = try episodeSeed(sourceID: bed.source, streamID: "ep-\(action)")

            let snap = try #require(await controller.enqueueForSeason(seed, allowsCellular: false, seriesIMDbID: "tt0903747"))
            #expect(await bed.waitForStarts(1))
            switch action {
            case "cancel": _ = await controller.cancelDownload(snap.id)
            case "remove": _ = await controller.removeDownload(snap.id)
            default: _ = await controller.removeIdleDownload(snap.id)
            }
            await gate.open()
            try? await Task.sleep(for: .milliseconds(30))
            #expect(try bed.rowCount() == 0, "\(action) verwirft die laufende Antwort")
        }
    }

    @Test func cancellingWhileArtworkLoadsRevokesPrefetchBeforeStoring() async throws {
        let bed = try WiringBed()
        defer { bed.tearDown() }
        let prefetch = EpisodeSegmentDownloadPrefetch(provider: bed.service)
        let controller = makeController(prefetch: prefetch)
        let responseGate = bed.counter.holdResponses()
        let artworkGate = WiringResponseGate()
        let createdID = WiringFlag(false)
        let idBox = DownloadIDBox()
        let seed = try episodeSeed(sourceID: bed.source)

        let startTask = Task { @MainActor in
            await controller.start(seed, allowsCellular: false, seriesIMDbID: "tt0903747") { _ in
                createdID.value = true
                await artworkGate.wait()
                return nil
            }
        }
        // Prefetch startet sofort nach `enqueue`, noch während `seriesPosterURL` hängt.
        #expect(await bed.waitForStarts(1) && createdID.value)
        // Abbruch über `revokeAll` oder `cancelDownload` vor Ende des Bildabrufs.
        prefetch.revokeAll()
        await artworkGate.open()
        if let snap = await startTask.value { idBox.set(snap.id) }
        await responseGate.open()
        try? await Task.sleep(for: .milliseconds(30))
        #expect(idBox.get() != nil)
        #expect(try bed.rowCount() == 0)
    }

    @Test func seasonDownloadStopsRemainingPrefetchesWhenEpochChangesMidLoop() async throws {
        let bed = try WiringBed()
        defer { bed.tearDown() }
        let prefetch = EpisodeSegmentDownloadPrefetch(provider: bed.service)
        let controller = makeController(prefetch: prefetch)
        let gate = bed.counter.holdResponses()
        let epoch = controller.currentSegmentPrefetchEpoch()

        let ep1 = try episodeSeed(sourceID: bed.source, streamID: "s-1", season: 1, episode: 1)
        let ep2 = try episodeSeed(sourceID: bed.source, streamID: "s-2", season: 1, episode: 2)
        _ = await controller.enqueueForSeason(ep1, allowsCellular: false, seriesIMDbID: "tt0903747", prefetchEpoch: epoch)
        #expect(await bed.waitForStarts(1))

        // Hintergrund, Jugendschutz-Wechsel oder Reset mitten in der Staffelschleife.
        prefetch.revokeAll()
        _ = await controller.enqueueForSeason(ep2, allowsCellular: false, seriesIMDbID: "tt0903747", prefetchEpoch: epoch)
        await gate.open()
        try? await Task.sleep(for: .milliseconds(30))

        #expect(bed.counter.started == 1, "Folge 2 mit veralteter Epoche startet nicht mehr")
        #expect(try bed.rowCount() == 0, "laufende Folge 1 speichert nichts")
    }

    @Test func turningSwitchOffBlocksDownloadPrefetch() async throws {
        let bed = try WiringBed()
        defer { bed.tearDown() }
        nonisolated(unsafe) let defaults = bed.defaults
        SkipOfferSetting.set(false, defaults: defaults, clearance: bed.clearance)
        let prefetch = EpisodeSegmentDownloadPrefetch(
            provider: bed.service, isEnabled: { SkipOfferSetting.isEnabled(defaults) }
        )
        let controller = makeController(prefetch: prefetch)
        let seed = try episodeSeed(sourceID: bed.source)

        _ = await controller.start(seed, allowsCellular: false, seriesIMDbID: "tt0903747")
        try? await Task.sleep(for: .milliseconds(30))
        #expect(bed.counter.prepared == 0 && bed.counter.started == 0)
        #expect(try bed.rowCount() == 0)
    }

    @Test func turningSwitchOffMidFlightRevokesActiveAndDrainsQueueEvenIfReEnabled() async throws {
        let bed = try WiringBed()
        defer { bed.tearDown() }
        nonisolated(unsafe) let defaults = bed.defaults
        let prefetch = EpisodeSegmentDownloadPrefetch(
            provider: bed.service, isEnabled: { SkipOfferSetting.isEnabled(defaults) }
        )
        let controller = makeController(prefetch: prefetch)
        let gate = bed.counter.holdResponses()
        let ep1 = try episodeSeed(sourceID: bed.source, streamID: "sw-1", season: 1, episode: 1)
        let ep2 = try episodeSeed(sourceID: bed.source, streamID: "sw-2", season: 1, episode: 2)

        _ = await controller.enqueueForSeason(ep1, allowsCellular: false, seriesIMDbID: "tt0903747")
        _ = await controller.enqueueForSeason(ep2, allowsCellular: false, seriesIMDbID: "tt0903747")
        #expect(await bed.waitForStarts(1))

        SkipOfferSetting.set(false, defaults: defaults, clearance: bed.clearance, prefetch: prefetch)
        SkipOfferSetting.set(true, defaults: defaults, clearance: bed.clearance, prefetch: prefetch)
        await gate.open()
        try? await Task.sleep(for: .milliseconds(30))

        #expect(bed.counter.started == 1, "wartende Folge 2 wurde beim Ausschalten geleert")
        #expect(try bed.rowCount() == 0, "laufende Folge 1 wurde widerrufen und speichert nichts")
    }

    @Test func localSourceDeletionRevokesQueuedAndActiveDownloadPrefetches() async throws {
        let bed = try WiringBed()
        defer { bed.tearDown() }
        let prefetch = EpisodeSegmentDownloadPrefetch(provider: bed.service)
        let observer = EpisodeSegmentSourceSync.deletionObserver(
            clearance: bed.clearance, container: bed.container, prefetch: prefetch
        )
        let (doomed, funnel) = try await bed.seededSourceAndFunnel(observer: observer)
        let controller = makeController(prefetch: prefetch)
        let gate = bed.counter.holdResponses()

        let ep1 = try episodeSeed(sourceID: doomed, streamID: "d-1", season: 1, episode: 1)
        let ep2 = try episodeSeed(sourceID: doomed, streamID: "d-2", season: 1, episode: 2)
        _ = await controller.enqueueForSeason(ep1, allowsCellular: false, seriesIMDbID: "tt0903747")
        _ = await controller.enqueueForSeason(ep2, allowsCellular: false, seriesIMDbID: "tt0903747")
        #expect(await bed.waitForStarts(1))

        #expect(await funnel.delete(sourceID: doomed, credentialHint: nil) == .removed)
        await gate.open()
        try? await Task.sleep(for: .milliseconds(30))
        #expect(bed.counter.started == 1, "wartende Folge 2 der gelöschten Quelle startete nie")
        #expect(try bed.rowCount() == 0, "laufende Folge 1 der gelöschten Quelle speichert nichts")
    }
}

extension DownloadSegmentPrefetchHostedTests {
    @Test func appResetQuiesceAndDownloadCancelRevokeActiveAndQueuedPrefetchesEvenWhenBootstrapStaysMounted() async throws {
        // Weg 1: `AppResetController.makeParticipants` (`SegmentDownloadPrefetchResetBarrier`) — auch wenn
        // der Reset später scheitert und `AppBootstrapView` gemountet bleibt.
        do {
            let bed = try WiringBed()
            defer { bed.tearDown() }
            let prefetch = EpisodeSegmentDownloadPrefetch(provider: bed.service)
            SegmentDownloadPrefetchResetBridge.registered = prefetch
            defer { SegmentDownloadPrefetchResetBridge.registered = nil }

            let controller = makeController(prefetch: prefetch)
            let gate = bed.counter.holdResponses()
            let epoch = controller.currentSegmentPrefetchEpoch()
            let ep1 = try episodeSeed(sourceID: bed.source, streamID: "r-1", season: 1, episode: 1)
            let ep2 = try episodeSeed(sourceID: bed.source, streamID: "r-2", season: 1, episode: 2)
            let ep3 = try episodeSeed(sourceID: bed.source, streamID: "r-3", season: 1, episode: 3)

            _ = await controller.enqueueForSeason(ep1, allowsCellular: false, seriesIMDbID: "tt0903747", prefetchEpoch: epoch)
            _ = await controller.enqueueForSeason(ep2, allowsCellular: false, seriesIMDbID: "tt0903747", prefetchEpoch: epoch)
            #expect(await bed.waitForStarts(1))

            let participants = AppResetController.makeParticipants(importFlowController: nil)
            let barrier = try #require(participants.first { $0 is SegmentDownloadPrefetchResetBarrier })
            await barrier.cancelInFlightWork()

            // Nachzügler aus einer laufenden Staffelschleife mit alter Epoche wird ebenfalls abgewiesen.
            _ = await controller.enqueueForSeason(ep3, allowsCellular: false, seriesIMDbID: "tt0903747", prefetchEpoch: epoch)
            await gate.open()
            try? await Task.sleep(for: .milliseconds(30))

            #expect(bed.counter.started == 1, "wartende Folge 2 und Nachzügler 3 starten nicht nach Reset-Ruhigstellung")
            #expect(try bed.rowCount() == 0, "laufende Folge 1 speichert nach Reset-Ruhigstellung nichts")
        }

        // Weg 2: `AppResetController.quiesceDownloadsIfPresent()` (normaler Reset und Notlöschen).
        do {
            let bed = try WiringBed()
            defer { bed.tearDown() }
            let prefetch = EpisodeSegmentDownloadPrefetch(provider: bed.service)
            SegmentDownloadPrefetchResetBridge.registered = prefetch
            defer { SegmentDownloadPrefetchResetBridge.registered = nil }

            let controller = makeController(prefetch: prefetch)
            let gate = bed.counter.holdResponses()
            let ep1 = try episodeSeed(sourceID: bed.source, streamID: "e-1", season: 1, episode: 1)
            let ep2 = try episodeSeed(sourceID: bed.source, streamID: "e-2", season: 1, episode: 2)

            _ = await controller.enqueueForSeason(ep1, allowsCellular: false, seriesIMDbID: "tt0903747")
            _ = await controller.enqueueForSeason(ep2, allowsCellular: false, seriesIMDbID: "tt0903747")
            #expect(await bed.waitForStarts(1))

            await AppResetController.quiesceDownloadsIfPresent()
            await gate.open()
            try? await Task.sleep(for: .milliseconds(30))

            #expect(bed.counter.started == 1, "quiesceDownloadsIfPresent leert wartende Folgen sofort")
            #expect(try bed.rowCount() == 0, "quiesceDownloadsIfPresent widerruft laufende Antworten sofort")
        }
    }
}

private final class DownloadIDBox: @unchecked Sendable {
    private let lock = NSLock()
    private var id: UUID?
    func set(_ value: UUID) { lock.withLock { id = value } }
    func get() -> UUID? { lock.withLock { id } }
}
