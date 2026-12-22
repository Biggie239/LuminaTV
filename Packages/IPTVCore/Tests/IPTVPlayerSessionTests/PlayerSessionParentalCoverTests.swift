import Foundation
import SwiftData
import Testing
import IPTVModels
import IPTVPlayback
import IPTVSync
@testable import IPTVPlayerSession

/// B-899: Die Jugendschutz-Abdeckung hält jede Engine an, die Ton ausgeben könnte — auch eine, die
/// noch lädt, puffert oder erst unter der Abdeckung entsteht. Die Freigabe spielt nur an, was die
/// Abdeckung selbst angehalten hat und was nicht zu Ende ist.
@MainActor
@Suite("PlayerSessionModel – Abdeckung pausiert Laden")
struct PlayerSessionParentalCoverTests {
    private func makeHarness() throws -> SessionHarness {
        let source = makeSessionSource()
        return try SessionHarness(item: sessionItem(kind: .vod, sourceID: source.id), source: source)
    }

    private func startAndAwaitEngine(
        _ harness: SessionHarness
    ) async throws -> (run: Task<Void, Never>, engine: FakePlaybackEngine) {
        let run = Task { @MainActor in
            await harness.model.resolveAndLoad(isAutoplayEnabled: false)
        }
        await sessionWaitUntil("Engine wird gebaut") {
            harness.factory.engines.count >= 1 && harness.model.engine != nil
        }
        return (run, try #require(harness.factory.engines.last))
    }

    @Test("Ein ladender Film wird unter der Abdeckung angehalten, die Freigabe spielt ihn an")
    func loadingFilmIsPausedAndReleasePlays() async throws {
        let harness = try makeHarness()
        let (run, engine) = try await startAndAwaitEngine(harness)
        engine.emit(.loading)

        harness.model.applyParentalCover(true)
        #expect(engine.pauseCount == 1)
        #expect(harness.model.playbackIntent == .paused)

        let plays = engine.playCount
        harness.model.applyParentalCover(false)
        #expect(engine.playCount == plays + 1)
        #expect(harness.model.playbackIntent == .playing)
        run.cancel()
        harness.model.handleDisappear(isPiPActive: false)
    }

    @Test(
        "Endet oder scheitert die Engine erst unter der Abdeckung, spielt die Freigabe nicht an",
        arguments: [PlaybackState.ended, .failed(.loadFailed("abgelehnt"))]
    )
    func terminalStateDuringTheCoverBlocksTheResume(terminal: PlaybackState) async throws {
        let harness = try makeHarness()
        let (run, engine) = try await startAndAwaitEngine(harness)
        engine.emit(.loading)

        harness.model.applyParentalCover(true)
        #expect(engine.pauseCount == 1)
        engine.emit(terminal)
        await sessionDrain(yields: 200)

        let plays = engine.playCount
        harness.model.applyParentalCover(false)
        #expect(engine.playCount == plays)
        run.cancel()
        harness.model.handleDisappear(isPiPActive: false)
    }

    @Test("Ein zu Ende gespielter Film bekommt unter der Abdeckung keine Pause und keinen Neustart")
    func endedFilmIsLeftAlone() async throws {
        let harness = try makeHarness()
        let (run, engine) = try await startAndAwaitEngine(harness)
        engine.emit(.ended)

        harness.model.applyParentalCover(true)
        #expect(engine.pauseCount == 0)
        let plays = engine.playCount
        harness.model.applyParentalCover(false)
        #expect(engine.playCount == plays)
        run.cancel()
        harness.model.handleDisappear(isPiPActive: false)
    }

    @Test("Eine Nutzerpause bleibt nach der Freigabe bestehen")
    func userPauseSurvivesTheCover() async throws {
        let harness = try makeHarness()
        let (run, engine) = try await startAndAwaitEngine(harness)
        engine.emit(.playing)
        await sessionWaitUntil("spielt") { harness.model.playbackState == .playing }
        harness.model.togglePlayback()
        #expect(harness.model.playbackIntent == .paused)

        harness.model.applyParentalCover(true)
        let plays = engine.playCount
        harness.model.applyParentalCover(false)
        #expect(engine.playCount == plays)
        #expect(harness.model.playbackIntent == .paused)
        run.cancel()
        harness.model.handleDisappear(isPiPActive: false)
    }

    @Test("Wechselt die App unter der Abdeckung in den Hintergrund, spielt die Freigabe nicht an")
    func backgroundDuringCoverBlocksTheRelease() async throws {
        let harness = try makeHarness()
        let (run, engine) = try await startAndAwaitEngine(harness)
        engine.emit(.loading)

        harness.model.applyParentalCover(true)
        harness.model.scenePhaseChanged(.background)
        let plays = engine.playCount
        harness.model.applyParentalCover(false)
        #expect(engine.playCount == plays)
        #expect(harness.model.playbackIntent == .paused)
        run.cancel()
        harness.model.handleDisappear(isPiPActive: false)
    }

    @Test("Eine Engine, die erst unter der Abdeckung entsteht, startet angehalten; die Freigabe spielt sie")
    func engineBuiltUnderTheCoverStartsPaused() async throws {
        let harness = try makeHarness()
        harness.model.applyParentalCover(true)
        let (run, engine) = try await startAndAwaitEngine(harness)

        #expect(engine.pauseCount >= 1)
        #expect(harness.model.playbackIntent == .paused)

        let plays = engine.playCount
        harness.model.applyParentalCover(false)
        #expect(engine.playCount == plays + 1)
        #expect(harness.model.playbackIntent == .playing)
        run.cancel()
        harness.model.handleDisappear(isPiPActive: false)
    }

    @Test("In-Place-Zap unter der Abdeckung: laden, anspielen, sofort halten; die Freigabe spielt")
    func inPlaceZapUnderTheCoverHolds() throws {
        let harness = try makeHarness()
        let engine = FakePlaybackEngine(kind: .vlc, allowsPiP: false)
        let target = sessionMedia(
            id: "next-live", url: URL(string: "https://example.invalid/next.ts")!,
            kind: .live, streamType: .ts
        )
        harness.model.applyParentalCover(true)

        _ = harness.model.beginInPlaceZap(with: engine, mediaItem: target)
        #expect(engine.callLog == ["load", "play", "pause"])
        #expect(harness.model.playbackIntent == .paused)
        #expect(harness.model.intentState.intentBeforeCover == .playing)

        harness.model.applyParentalCover(false)
        #expect(harness.model.playbackIntent == .playing)
        harness.model.handleDisappear(isPiPActive: false)
    }

    @Test("Unter der Abdeckung ändert die Play/Pause-Taste nichts")
    func toggleDoesNothingUnderTheCover() async throws {
        let harness = try makeHarness()
        let (run, engine) = try await startAndAwaitEngine(harness)
        engine.emit(.loading)
        harness.model.applyParentalCover(true)
        let calls = engine.callLog

        harness.model.togglePlayback()
        #expect(engine.callLog == calls)
        #expect(harness.model.playbackIntent == .paused)
        run.cancel()
        harness.model.handleDisappear(isPiPActive: false)
    }

    @Test("Nach der Sperr-Beendigung startet die nächste Engine ohne Pause")
    func terminateForParentalLockForgetsTheCover() async throws {
        let harness = try makeHarness()
        harness.model.applyParentalCover(true)
        harness.model.terminateForParentalLock()
        #expect(!harness.model.intentState.isCovered)

        let (run, engine) = try await startAndAwaitEngine(harness)
        #expect(engine.pauseCount == 0)
        run.cancel()
        harness.model.handleDisappear(isPiPActive: false)
    }
}
