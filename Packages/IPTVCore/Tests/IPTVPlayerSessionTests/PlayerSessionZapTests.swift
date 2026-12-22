import Foundation
import SwiftData
import Testing
import IPTVModels
import IPTVPlayback
import IPTVSync
@testable import IPTVPlayerSession

@MainActor
@Suite("PlayerSessionModel – Zappen")
struct PlayerSessionZapTests {
    @Test("B-562: ein In-Place-Zap lädt in die vorhandene Engine und startet sie")
    func inPlaceZapLoadsIntoExistingEngine() throws {
        let source = makeSessionSource()
        let harness = try SessionHarness(
            item: sessionItem(kind: .live, sourceID: source.id),
            source: source
        )
        let engine = FakePlaybackEngine(kind: .vlc, allowsPiP: false)
        let target = sessionMedia(
            id: "next-live",
            url: URL(string: "https://example.invalid/next.ts")!,
            kind: .live,
            streamType: .ts
        )

        let attempt = harness.model.beginInPlaceZap(with: engine, mediaItem: target)

        #expect(attempt == 1)
        #expect(engine.loadCalls == [target])
        #expect(engine.playCount == 1)
        #expect(harness.model.videoGravity == .fit)
        harness.model.handleDisappear(isPiPActive: false)
    }

    @Test("B-562: ein geplanter Neuaufbau merkt sich das Ziel und zählt den Resolve-Lauf hoch")
    func scheduledRebuildRemembersTargetAndBumpsResolveAttempt() throws {
        let source = makeSessionSource()
        let harness = try SessionHarness(
            item: sessionItem(kind: .live, sourceID: source.id),
            source: source
        )
        let target = sessionMedia(
            id: "native-next",
            url: URL(string: "https://example.invalid/next.mp4")!,
            kind: .live,
            streamType: .nativeFile
        )

        harness.model.scheduleZapRebuild(target)

        #expect(harness.model.resolveAttempt == 1)
        #expect(harness.model.pendingResolvedZapMediaItem == target)
    }

    @Test("B-562: ein verspätetes Playing nach Timeout bleibt am Versuchszaun hängen")
    func staleStateAfterStartupTimeoutIsIgnored() throws {
        let source = makeSessionSource()
        let harness = try SessionHarness(
            item: sessionItem(kind: .live, sourceID: source.id),
            source: source
        )
        harness.model.zap.bindInitialAttempt(playbackAttemptID: 1)
        #expect(harness.model.zap.applyIncomingPlaybackState(.loading) == .proceed)

        harness.model.zap.handleStartupTimedOut(attemptID: 1)
        #expect(harness.model.timedOutLiveStreamAttempt == 0)
        #expect(harness.model.phase.logToken == "failed")
        guard case .failed(.liveStreamUnavailable) = harness.model.phase else {
            Issue.record("Timeout muss die typisierte Live-Fehlerphase setzen")
            return
        }

        #expect(harness.model.zap.applyIncomingPlaybackState(.playing) == .skip)
        #expect(harness.model.playbackState == .loading)
        #expect(harness.model.didPlaySinceLastLoad == false)
    }

    @Test("Zapp-Erlaubnis verweigert sich ohne fertige Session und bei ausgeschaltetem Schalter")
    func zapPermissionRequiresReadySessionAndEnabledSetting() throws {
        let source = makeSessionSource()
        let harness = try SessionHarness(
            item: sessionItem(kind: .live, sourceID: source.id),
            source: source
        )

        #expect(harness.model.zap.canZap == false)
        #expect(
            harness.model.zap.isZapCommandAllowed(settingEnabled: true, controlsVisible: false)
                == false
        )
        #expect(
            harness.model.zap.isZapCommandAllowed(settingEnabled: false, controlsVisible: false)
                == false
        )
    }

    @Test("Zapp-Erlaubnis bleibt bei sichtbaren Controls auf der Apple-TV-Kommandoschnittstelle stabil")
    func readyZapPermissionAllowsVisibleControls() async throws {
        let source = makeSessionSource()
        let liveContext = PlayerOverlayContext(liveZap: LiveZapContext(
            sourceID: source.id, groupTitle: "News", startIndex: 0, totalCount: 1, order: .playlist
        ))
        let harness = try SessionHarness(
            item: sessionItem(streamID: "live-1", title: "News One", kind: .live, sourceID: source.id),
            source: source,
            context: liveContext
        )
        try seedSessionSource(source, in: harness.container)
        let context = ModelContext(harness.container)
        context.insert(CachedChannel(
            streamID: "live-1", name: "News One", groupTitle: "News",
            streamURL: "https://example.invalid/live.ts", kind: .live, sourceID: source.id
        ))
        try context.save()

        await harness.model.zap.setUpZapControllerIfNeeded(isVLC: true)

        #expect(harness.model.zap.canZap)
        #expect(
            harness.model.zap.isZapCommandAllowed(settingEnabled: true, controlsVisible: true)
        )
        #expect(
            harness.model.zap.isZapCommandAllowed(settingEnabled: false, controlsVisible: true)
                == false
        )
        harness.model.handleDisappear(isPiPActive: false)
    }

    @Test("Zapp-Erlaubnis bleibt ohne VLC-Engine unberührt")
    func zapControllerDoesNotStartForNonVLCPath() async throws {
        let source = makeSessionSource()
        let liveContext = PlayerOverlayContext(liveZap: LiveZapContext(
            sourceID: source.id, groupTitle: "News", startIndex: 0, totalCount: 1, order: .playlist
        ))
        let harness = try SessionHarness(
            item: sessionItem(streamID: "live-2", title: "News Two", kind: .live, sourceID: source.id),
            source: source,
            context: liveContext
        )
        try seedSessionSource(source, in: harness.container)
        let context = ModelContext(harness.container)
        context.insert(CachedChannel(
            streamID: "live-2", name: "News Two", groupTitle: "News",
            streamURL: "https://example.invalid/live.ts", kind: .live, sourceID: source.id
        ))
        try context.save()

        await harness.model.zap.setUpZapControllerIfNeeded(isVLC: false)

        #expect(harness.model.zap.canZap == false)
    }

    @Test("B-562: ein über den Zaun durchgereichtes Playing setzt den Merker trotzdem")
    func publishedPlayingStillMarksPlayback() throws {
        let source = makeSessionSource()
        let harness = try SessionHarness(
            item: sessionItem(kind: .live, sourceID: source.id),
            source: source
        )
        // Offene Zapp-Anfrage ohne gebundenen Ladeversuch: In dieser Lage liefert der Zaun für
        // `.playing` den Ausgang `.publish` statt `.markPlaying`. Vor dem Fix blieb der Merker
        // dabei auf `false`, und ein späterer Fehlschlag hätte über
        // `refineFailureMessageIfProviderRefusesTitle` „Anbieter stellt diesen Titel nicht
        // bereit" gemeldet, obwohl der Stream nachweislich lief.
        harness.model.zap.attemptFence.notePendingRequest()

        let decision = harness.model.zap.applyIncomingPlaybackState(.playing)

        #expect(decision == .proceed)
        #expect(harness.model.didPlaySinceLastLoad)
        #expect(harness.model.playbackState == .playing)
    }

    @Test("B-604: ein Nicht-Live-Titel geht am Zapp-Zaun vorbei")
    func nonLiveStatesBypassTheZapFence() throws {
        let source = makeSessionSource()
        let harness = try SessionHarness(
            item: sessionItem(kind: .series, sourceID: source.id),
            source: source
        )
        // Derselbe Zaunzustand wie im Fall darüber. Für einen Serientitel darf er keine Rolle
        // spielen — gezappt wird nur live, und `.ended` trägt hier Autoplay und Fortschritt.
        harness.model.zap.attemptFence.notePendingRequest()

        #expect(harness.model.zap.applyIncomingPlaybackState(.loading) == .proceed)
        #expect(harness.model.didPlaySinceLastLoad == false)
        #expect(harness.model.zap.applyIncomingPlaybackState(.playing) == .proceed)
        #expect(harness.model.didPlaySinceLastLoad)
        #expect(harness.model.zap.applyIncomingPlaybackState(.ended) == .proceed)
        #expect(harness.model.playbackState == .ended)
    }
}
