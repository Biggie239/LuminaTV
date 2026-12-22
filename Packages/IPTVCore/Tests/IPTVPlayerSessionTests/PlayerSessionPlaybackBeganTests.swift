import Foundation
import SwiftData
import Testing
import IPTVModels
import IPTVPlayback
import IPTVSync
@testable import IPTVPlayerSession

/// B-908 P4e-1 (Plan §28.17 A2): `playbackBeganGeneration` meldet den Wiedergabebeginn nach Freigabe und Erststart —
/// genau dort, wo die Speicherfreigabe erteilt wird. Kein Bildnachweis; die Tests belegen Zeitpunkt und Zahl.
@MainActor
@Suite("PlayerSessionModel – gemeldeter Wiedergabebeginn (B-908 P4e-1)")
struct PlayerSessionPlaybackBeganTests {
    private let source = makeSessionSource()

    private func makeHarness(titleResume: TitleResumeAccess? = nil) throws -> SessionHarness {
        let harness = try SessionHarness(
            item: sessionItem(streamID: "a", kind: .vod, sourceID: source.id), source: source,
            resumePolicy: .automatic, titleResume: titleResume
        )
        try seedSessionSource(source, in: harness.container)
        try seedSessionProgress(
            streamID: "a", sourceID: source.id, kind: .vod, position: 42, duration: 100, in: harness.container
        )
        return harness
    }

    /// Hält den Basisleser an, bis der Test ihn öffnet; `entered` zählt die Besuche.
    private final class Hold: @unchecked Sendable {
        let signal = SessionTestSignal()
        nonisolated(unsafe) var entered = 0
    }

    private func start(_ harness: SessionHarness) async throws -> (Task<Void, Never>, FakePlaybackEngine) {
        let run = Task { @MainActor in await harness.model.resolveAndLoad(isAutoplayEnabled: false) }
        await sessionWaitUntil("Engine") { harness.factory.engines.count == 1 && harness.model.engine != nil }
        return (run, try #require(harness.factory.engines.first))
    }

    @Test("Basisweg: steigt genau einmal, erst nach der Entscheidung über den Sprung, und nicht bei einem zweiten .playing")
    func baseRiseOnceAfterTheJump() async throws {
        let harness = try makeHarness()
        let hold = Hold()
        harness.model.resumeLookupObserver = { hold.entered += 1; await hold.signal.wait() }
        let (run, engine) = try await start(harness)
        engine.playbackTime = PlaybackTime(position: 0, duration: 100)
        engine.emit(.playing)
        await sessionWaitUntil("Leser angehalten") { hold.entered == 1 }
        #expect(harness.model.playbackBeganGeneration == 0, "vor dem Sprung wird nichts gemeldet")
        #expect(engine.seekCalls.isEmpty)
        await hold.signal.open()
        await sessionWaitUntil("gemeldet") { harness.model.playbackBeganGeneration == 1 }
        #expect(engine.seekCalls == [42], "zum Zeitpunkt der Meldung ist der Sprung schon ausgegeben")
        engine.emit(.paused)
        engine.emit(.playing)
        await sessionDrain()
        #expect(harness.model.playbackBeganGeneration == 1, "ein zweites .playing meldet nichts")
        engine.finishStateStream()
        await run.value
    }

    @Test("Verworfener Start (Schließen, Sperre) meldet nichts", arguments: ["closing", "parentalLock"])
    func discardedStartDoesNotReport(how: String) async throws {
        let harness = try makeHarness()
        let hold = Hold()
        harness.model.resumeLookupObserver = { hold.entered += 1; await hold.signal.wait() }
        let (run, engine) = try await start(harness)
        engine.emit(.playing)
        await sessionWaitUntil("Leser angehalten") { hold.entered == 1 }
        if how == "closing" { harness.model.handleDisappear(isPiPActive: false) } else { harness.model.terminateForParentalLock() }
        await hold.signal.open()
        await sessionDrain()
        #expect(harness.model.playbackBeganGeneration == 0)
        engine.finishStateStream()
        await run.value
    }

    @Test("Gescheiterter Start meldet nichts")
    func failedStartDoesNotReport() async throws {
        let harness = try makeHarness()
        let (run, engine) = try await start(harness)
        engine.emit(.failed(.loadFailed("test")))
        await run.value
        await sessionDrain()
        #expect(harness.model.playbackBeganGeneration == 0)
    }

    @Test("Titelweg: steigt erst nach der Rückkehr des Lesers, genau einmal")
    func titleRiseAfterTheReader() async throws {
        let container = try makeSessionContainer()
        try seedSessionProgress(streamID: "b", sourceID: source.id, position: 2400, duration: 6000, in: container)
        let snapshot = try #require(
            try await WatchProgressRepository.make(modelContainer: container)
                .progress(streamID: "b", sourceID: source.id, kind: .vod)
        )
        let control = TitleStandControl(reading: TitleStandReading(title: .foreign(snapshot), ownSnapshot: nil))
        let hold = SessionTestSignal()
        control.plans = [.init(hold: hold)]
        let harness = try makeHarness(titleResume: control.access)
        let (run, engine) = try await start(harness)
        engine.playbackTime = PlaybackTime(position: 0, duration: 6000)
        engine.emit(.playing)
        await sessionWaitUntil("Leser angehalten") { control.readCalls == 1 }
        #expect(harness.model.playbackBeganGeneration == 0)
        await hold.open()
        await sessionWaitUntil("gemeldet") { harness.model.playbackBeganGeneration == 1 }
        #expect(engine.seekCalls == [2400])
        engine.finishStateStream()
        await run.value
    }

    @Test("Ein Retry ist ein neuer Erststart (neue Engine, neuer Sprung) und meldet deshalb erneut")
    func retryReportsAgain() async throws {
        let harness = try makeHarness()
        let (run, first) = try await start(harness)
        first.playbackTime = PlaybackTime(position: 0, duration: 100)
        first.emit(.playing)
        await sessionWaitUntil("erste Meldung") { harness.model.playbackBeganGeneration == 1 }
        first.finishStateStream()
        await run.value
        harness.model.retryPlayback()
        await sessionWaitUntil("neuer Versuch") { harness.model.resolveAttempt == 1 }
        let again = Task { @MainActor in await harness.model.resolveAndLoad(isAutoplayEnabled: false) }
        await sessionWaitUntil("zweite Engine") { harness.factory.engines.count == 2 && harness.model.engine != nil }
        let second = try #require(harness.factory.engines.last)
        second.playbackTime = PlaybackTime(position: 0, duration: 100)
        second.emit(.playing)
        await sessionWaitUntil("zweite Meldung") { harness.model.playbackBeganGeneration == 2 }
        second.finishStateStream()
        await again.value
    }

    @Test("Rückkehr aus Bild-in-Bild: die übernommene Engine meldet nichts")
    func restoredEngineDoesNotReport() async throws {
        let restored = FakePlaybackEngine(
            kind: .vlc, allowsPiP: false, initialState: .playing, emitInitialState: true,
            playbackTime: PlaybackTime(position: 18, duration: 100)
        )
        let harness = try SessionHarness(
            item: sessionItem(streamID: "a", kind: .vod, sourceID: source.id), source: source,
            resumeSession: .init(engine: restored, downloadLease: nil)
        )
        try seedSessionSource(source, in: harness.container)
        let run = Task { @MainActor in await harness.model.resolveAndLoad(isAutoplayEnabled: false) }
        await sessionWaitUntil("Restore aktiv") { harness.model.engine != nil && harness.model.progressTask != nil }
        restored.emit(.playing)
        await sessionDrain()
        #expect(harness.model.playbackBeganGeneration == 0)
        restored.finishStateStream()
        await run.value
    }

    @Test("Folgenwechsel (Autoplay): die neue Folge ist ein neuer Erststart und meldet erneut")
    func episodeSwitchReportsAgain() async throws {
        let session = try await SegmentSession.start(time: PlaybackTime(position: 20, duration: 2_700))
        await sessionWaitUntil("erste Meldung") { session.model.playbackBeganGeneration == 1 }
        session.model.switchEpisode(to: session.episodeB)
        let (run, next) = await session.rebuildAfterSwitch(playing: PlaybackTime(position: 10, duration: 2_700))
        await sessionWaitUntil("zweite Meldung") { session.model.playbackBeganGeneration == 2 }
        next.finishStateStream()
        await run.value
    }
}
