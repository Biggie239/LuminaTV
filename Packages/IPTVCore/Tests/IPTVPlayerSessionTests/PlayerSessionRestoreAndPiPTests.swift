import Foundation
import SwiftData
import Testing
import IPTVDownloads
import IPTVModels
import IPTVPlayback
import IPTVSync
@testable import IPTVPlayerSession

@MainActor
@Suite("PlayerSessionModel – Restore und PiP")
struct PlayerSessionRestoreAndPiPTests {
    @Test("B-625: ein restaurierter laufender Titel übernimmt die Engine ohne Neu-Laden")
    func restorePlayingKeepsExistingEngine() async throws {
        let source = makeSessionSource()
        let item = sessionItem(
            streamID: "restore-playing", title: "Film – Restore", kind: .vod, sourceID: source.id
        )
        let restoredEngine = FakePlaybackEngine(
            kind: .vlc, allowsPiP: false, initialState: .playing, emitInitialState: true,
            playbackTime: PlaybackTime(position: 18, duration: 100)
        )
        let harness = try SessionHarness(
            item: item,
            source: source,
            resumeSession: .init(engine: restoredEngine, downloadLease: nil)
        )
        try seedSessionSource(source, in: harness.container)

        let run = Task { @MainActor in
            await harness.model.resolveAndLoad(isAutoplayEnabled: false)
        }
        await sessionWaitUntil("Restore-Engine bleibt aktiv") {
            harness.model.engine != nil && harness.model.progressTask != nil
        }

        #expect(harness.factory.makeCalls.isEmpty)
        #expect(restoredEngine.loadCalls.isEmpty)
        #expect(restoredEngine.playCount == 0)
        #expect(harness.model.phase.logToken == "playing")

        restoredEngine.finishStateStream()
        await run.value
    }

    @Test("B-625: ein restauriertes ended-Video behandelt das Ende genau einmal")
    func restoreEndedHandlesCompletionOnce() async throws {
        let source = makeSessionSource()
        let item = sessionItem(
            streamID: "restore-ended", title: "Serie – Restore", kind: .series, sourceID: source.id
        )
        let restoredEngine = FakePlaybackEngine(
            kind: .vlc, allowsPiP: false, initialState: .ended, playbackTime: nil
        )
        let queue = EpisodeAutoplayQueue(entries: [
            EpisodeAutoplayQueue.Entry(
                item: item, seasonNumber: 1, episodeNumber: 1, displayLabel: "S01 E01 · Restore"
            )
        ])
        let harness = try SessionHarness(
            item: item,
            source: source,
            resumeSession: .init(engine: restoredEngine, downloadLease: nil),
            autoplayQueue: queue
        )
        try seedSessionSource(source, in: harness.container)
        await harness.refusalProbe.setResult(.inconclusive)

        let run = Task { @MainActor in
            await harness.model.resolveAndLoad(isAutoplayEnabled: true)
        }
        restoredEngine.finishStateStream()
        await run.value

        #expect(restoredEngine.loadCalls.isEmpty)
        #expect(restoredEngine.teardownCount == 0)
        #expect(harness.callbacks.count == 1)
        #expect(harness.model.autoplayPrompt == nil)
        // B-931: Das Ende jeder Serienfolge läuft über das Buch; die Sitzung wartet nie auf die Kette.
        await harness.model.segmentRuntime.progressChain.flush()

        let context = ModelContext(harness.container)
        let rows = try context.fetch(FetchDescriptor<WatchProgress>())
        #expect(rows.count == 1)
        let marker = try #require(rows.first)
        #expect(marker.finished)
    }

    @Test("B-627: ein fehlgeschlagener Restore wird beim Retry verworfen")
    func retryAfterRestoreDropsHeldEngine() async throws {
        let source = makeSessionSource()
        let item = sessionItem(
            streamID: "restore-failed", title: "Serie – Fehler", kind: .series, sourceID: source.id
        )
        let restoredEngine = FakePlaybackEngine(
            kind: .vlc, allowsPiP: false, initialState: .loading, playbackTime: nil
        )
        let harness = try SessionHarness(
            item: item,
            source: source,
            resumeSession: .init(engine: restoredEngine, downloadLease: nil)
        )
        try seedSessionSource(source, in: harness.container)
        await harness.refusalProbe.setResult(.inconclusive)

        let run = Task { @MainActor in
            await harness.model.resolveAndLoad(isAutoplayEnabled: false)
        }
        restoredEngine.emit(.failed(.loadFailed("restore")))
        await run.value
        let attemptBeforeRetry = harness.model.resolveAttempt

        harness.model.retryPlayback()
        await sessionWaitUntil("Retry setzt eine frische Auflösung an") {
            harness.model.resolveAttempt > attemptBeforeRetry
        }

        #expect(harness.model.activeResumeSession == nil)
        #expect(restoredEngine.teardownCount == 1)
        #expect(isFailed(harness.model.phase))
    }

    @Test("B-420: Hintergrund pausiert eine Engine ohne PiP")
    func backgroundPausesEngineWithoutPiP() async throws {
        let source = makeSessionSource()
        let harness = try SessionHarness(
            item: sessionItem(kind: .vod, sourceID: source.id),
            source: source
        )
        try seedSessionSource(source, in: harness.container)
        harness.factory.nextAllowsPiP = false

        let run = Task { @MainActor in
            await harness.model.resolveAndLoad(isAutoplayEnabled: false)
        }
        await sessionWaitUntil("Nicht-PiP-Engine wird gebaut") {
            harness.factory.engines.count == 1 && harness.model.engine != nil
        }
        let engine = try #require(harness.factory.engines.first)
        harness.model.scenePhaseChanged(.background)
        #expect(engine.pauseCount == 1)

        harness.model.handleDisappear(isPiPActive: false)
        await run.value
    }

    @Test("B-420: Hintergrund lässt eine PiP-fähige Engine laufen")
    func backgroundLeavesPiPEngineRunning() async throws {
        let source = makeSessionSource()
        let harness = try SessionHarness(
            item: sessionItem(kind: .vod, sourceID: source.id),
            source: source
        )
        try seedSessionSource(source, in: harness.container)
        harness.factory.nextAllowsPiP = true

        let run = Task { @MainActor in
            await harness.model.resolveAndLoad(isAutoplayEnabled: false)
        }
        await sessionWaitUntil("PiP-Engine wird gebaut") {
            harness.factory.engines.count == 1 && harness.model.engine != nil
        }
        let engine = try #require(harness.factory.engines.first)
        harness.model.scenePhaseChanged(.background)
        #expect(engine.pauseCount == 0)

        harness.model.handleDisappear(isPiPActive: false)
        await run.value
    }

    @Test("PiP-Abbau übernimmt den Engine-Besitz synchron")
    func disappearDetachesEngineForPiPWhenHolderAccepts() async throws {
        let source = makeSessionSource()
        let harness = try SessionHarness(
            item: sessionItem(kind: .vod, sourceID: source.id),
            source: source
        )
        try seedSessionSource(source, in: harness.container)
        harness.factory.nextAllowsPiP = true

        let run = Task { @MainActor in
            await harness.model.resolveAndLoad(isAutoplayEnabled: false)
        }
        await sessionWaitUntil("Engine für PiP wird gebaut") {
            harness.factory.engines.count == 1 && harness.model.engine != nil
        }
        let engine = try #require(harness.factory.engines.first)
        harness.model.handleDisappear(isPiPActive: true)

        #expect(harness.pipHolder.detachCalls == 1)
        #expect(harness.pipHolder.isHolding(engine))
        #expect(engine.teardownCount == 0)
        // B-777: Bei einer Übergabe an Bild-in-Bild bleibt die Anmeldung bestehen — der Holder
        // meldet sie ab, wenn das kleine Fenster endet.
        #expect(harness.callbacks.presenceEndedCount == 0)

        engine.finishStateStream()
        await run.value
    }

    @Test("B-658: ein bereits verbrauchter Lease beim Restore scheitert und baut die Engine ab")
    func restoreWithConsumedLeaseFailsAndTearsDownEngine() async throws {
        let source = makeSessionSource()
        let downloadID = UUID()
        let heldEngine = FakePlaybackEngine(kind: .vlc, allowsPiP: true)
        let releases = SessionLeaseReleaseCounter()
        let lease = DownloadLeaseHandle(downloadID: downloadID) { await releases.note() }
        // Der Handle ist beim Restore schon verbraucht — genau der Fall, in dem `transfer()`
        // laut eigener Doku `nil` liefert, weil eine gleichzeitige Freigabe gewonnen hat.
        await lease.release()

        let harness = try SessionHarness(
            item: sessionItem(kind: .vod, sourceID: source.id, localDownloadID: downloadID),
            source: source,
            resumeSession: .init(engine: heldEngine, downloadLease: lease)
        )
        try seedSessionSource(source, in: harness.container)

        await harness.model.resolveAndLoad(isAutoplayEnabled: false)

        #expect(isFailed(harness.model.phase))
        #expect(heldEngine.teardownCount == 1)
        #expect(harness.model.engine == nil)
        // Die Freigabe lief genau einmal — beim Verbrauchen des Handles, nicht ein zweites Mal
        // im Fehlerzweig.
        #expect(await releases.count == 1)
    }
}

/// Zählt Lease-Freigaben über die Aktor-Grenze hinweg.
actor SessionLeaseReleaseCounter {
    private(set) var count = 0

    func note() {
        count += 1
    }
}
