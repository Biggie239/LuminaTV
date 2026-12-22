import Foundation
import SwiftData
import Testing
import IPTVModels
import IPTVSync
@testable import IPTVPlayback
@testable import IPTVPlayerSession

/// B-891 PR 3b: Anschluss im laufenden Versuch (K4b), Anschlussgeneration und Wiedergabeabsicht.
/// Aufbau wie `PlayerSessionArchiveEndTests`: Sendung seit 30 Minuten, erster Abschnitt 28 Minuten.
@MainActor
@Suite("PlayerSessionModel – Archiv: Anschluss auf derselben Engine")
struct PlayerSessionArchiveSeamlessTests {
    private let minute: TimeInterval = 60

    /// Archiv läuft mit erstem Bild; die Engine nimmt den Anschluss an, steht kurz vor dem Ende.
    private func playingArchive(
        accepts: Bool = true
    ) async throws -> (ArchiveFixture, FakePlaybackEngine) {
        let fixture = try ArchiveFixture()
        _ = try await fixture.startLive()
        let engine = try await fixture.startArchive()
        engine.acceptsSeamlessContinuation = accepts
        engine.mediaPositionFraction = 0.995
        fixture.clock.advance(by: 28 * minute)
        return (fixture, engine)
    }

    private var nextSegment: ArchiveTimeline.Segment {
        .init(start: ArchiveFixture.programmeStart.addingTimeInterval(28 * minute), minutes: 28)
    }

    private func window(_ fixture: ArchiveFixture) -> PlayerSessionModel.ArchiveSeamlessWindow? {
        fixture.model.archiveRuntime.seamless.window
    }

    /// Ende melden und warten, bis die Engine umgeschaltet hat.
    private func switchToNextSegment(_ fixture: ArchiveFixture, _ engine: FakePlaybackEngine) async {
        await fixture.deliver(.ended, to: engine)
        await sessionWaitUntil("Anschluss umgeschaltet") { window(fixture)?.stage == .switched }
    }

    // MARK: - Anschluss

    @Test("Natürliches Ende: dieselbe Engine bekommt die nächste Minute, kein neuer Versuch, kein Phasenwechsel")
    func naturalEndContinuesOnTheSameEngine() async throws {
        let (fixture, engine) = try await playingArchive()
        let attempt = fixture.model.resolveAttempt

        await switchToNextSegment(fixture, engine)

        let media = try #require(engine.continuationCalls.last)
        #expect(engine.continuationCalls.count == 1)
        #expect(media.archiveSegmentDuration == 28 * minute)
        #expect(media.kind == .live)
        #expect(await fixture.archiveResolver.calls.last == .init(start: nextSegment.start, minutes: 28))
        #expect(fixture.model.archivePlayback?.segment == nextSegment)
        #expect(fixture.model.resolveAttempt == attempt)
        #expect(fixture.harness.factory.engines.count == 2)
        #expect(engine.loadCalls.count == 1)
        #expect(engine.teardownCount == 0)
        #expect(isPlaying(fixture.model.phase))
        // Weder `.ended` noch das `.buffering` des Wechsels erreichen die Oberfläche.
        #expect(fixture.model.playbackState == .playing)
        await fixture.deliver(.buffering, to: engine)
        #expect(fixture.model.playbackState == .playing)
        // Die Anzeige steht am Anfang des neuen Abschnitts = Ende des alten.
        #expect(fixture.model.archivePosition?.offset == 28 * minute)

        engine.hasDisplayedPictureOfCurrentMedia = true
        await fixture.deliver(.playing, to: engine)
        #expect(window(fixture) == nil)
        #expect(fixture.model.playbackState == .playing)
        #expect(fixture.model.resolveAttempt == attempt)
        let progress = try ModelContext(fixture.harness.container).fetchCount(FetchDescriptor<WatchProgress>())
        #expect(progress == 0)
        await fixture.finish()
    }

    @Test("Bildnachweis nur vom neuen Medium: ein Bild des alten Abschnitts schließt das Fenster nicht")
    func pictureProofOnlyFromTheNewMedium() async throws {
        let (fixture, engine) = try await playingArchive()
        // Der alte Abschnitt hatte längst Bilder.
        engine.hasDisplayedPictureOfCurrentMedia = true

        await switchToNextSegment(fixture, engine)
        await fixture.deliver(.playing, to: engine)

        #expect(window(fixture)?.stage == .switched)
        engine.hasDisplayedPictureOfCurrentMedia = true
        await fixture.deliver(.playing, to: engine)
        #expect(window(fixture) == nil)
        await fixture.finish()
    }

    @Test("Engine kann nicht anschließen: Neuabruf (K4a) desselben nächsten Abschnitts")
    func refusedContinuationFallsBackToRefetch() async throws {
        let (fixture, engine) = try await playingArchive(accepts: false)
        let attempt = fixture.model.resolveAttempt

        await fixture.deliver(.ended, to: engine)
        await sessionWaitUntil("Neuabruf") { fixture.model.resolveAttempt == attempt + 1 }
        fixture.pump()
        _ = try await fixture.awaitEngine(3)

        #expect(engine.continuationCalls.count == 1)
        #expect(fixture.model.resolveAttempt == attempt + 1)
        #expect(fixture.model.archivePlayback?.segment == nextSegment)
        #expect(fixture.harness.factory.makeCalls.last?.archiveSegmentDuration == 28 * minute)
        #expect(window(fixture) == nil)
        await fixture.finish()
    }

    @Test("Fehler im Fenster: vorzeitiges Ende, Neuabruf am Anfang des neuen Abschnitts")
    func failureInTheWindowRefetches() async throws {
        let (fixture, engine) = try await playingArchive()
        await switchToNextSegment(fixture, engine)

        await fixture.deliver(.failed(.loadFailed("abgebrochen")), to: engine)
        _ = try await fixture.awaitEngine(3)

        #expect(fixture.model.archivePlayback?.segment == nextSegment)
        #expect(fixture.model.archivePlayback?.pendingStartOffset == nil)
        #expect(!isFailed(fixture.model.phase))
        #expect(window(fixture) == nil)
        await fixture.finish()
    }

    // MARK: - Wächter

    @Test("Wächter: nach 4 s ohne Bild der echte Zustand, nach 10 s Neuabruf")
    func watchRevealsAndThenRefetches() async throws {
        let (fixture, engine) = try await playingArchive()
        await switchToNextSegment(fixture, engine)
        let attempt = fixture.model.resolveAttempt

        await fixture.harness.sleeper.wake(.seconds(4))
        await sessionWaitUntil("echter Zustand sichtbar") { fixture.model.playbackState == .buffering }
        #expect(window(fixture)?.revealsRealState == true)
        #expect(fixture.model.resolveAttempt == attempt)

        await fixture.harness.sleeper.wake(.seconds(6))
        await sessionWaitUntil("Neuabruf") { fixture.model.resolveAttempt == attempt + 1 }
        fixture.pump()
        _ = try await fixture.awaitEngine(3)
        #expect(fixture.model.archivePlayback?.segment == nextSegment)
        #expect(window(fixture) == nil)
        await fixture.finish()
    }

    @Test("Wächter ruht bei Pause und beginnt beim Weiterspielen neu")
    func watchRestsWhilePaused() async throws {
        let (fixture, engine) = try await playingArchive()
        await switchToNextSegment(fixture, engine)
        await sessionWaitUntil("Wächter scharf") { await fixture.harness.sleeper.waitingCount(.seconds(4)) == 1 }

        fixture.model.togglePlayback()
        await sessionDrain(yields: 200)
        #expect(fixture.model.playbackIntent == .paused)
        #expect(engine.pauseCount == 1)
        #expect(fixture.model.archiveRuntime.seamless.watchTask == nil)
        await sessionWaitUntil("Wächter schläft nicht mehr") {
            await fixture.harness.sleeper.waitingCount(.seconds(4)) == 0
        }
        #expect(window(fixture)?.stage == .switched)

        fixture.model.togglePlayback()
        #expect(fixture.model.playbackIntent == .playing)
        #expect(engine.playCount >= 2)
        await sessionWaitUntil("Wächter neu scharf") { await fixture.harness.sleeper.waitingCount(.seconds(4)) == 1 }
        await fixture.finish()
    }

}

/// Entwertung durch die Anschlussgeneration (Plan 10.3) und Wiedergabeabsicht (Plan 10.2, 12.2).
extension PlayerSessionArchiveSeamlessTests {
    // MARK: - Entwertung (Anschlussgeneration)

    @Test("Doppelte Ende-Meldung: genau ein Anschluss, eine Auflösung")
    func duplicateEndIsIgnored() async throws {
        let (fixture, engine) = try await playingArchive()
        let gate = SessionTestSignal()
        await fixture.archiveResolver.hold(until: gate)
        let resolvesBefore = await fixture.archiveResolver.calls.count

        engine.emit(.ended)
        engine.emit(.ended)
        await sessionWaitUntil("Fenster löst auf") { window(fixture)?.stage == .resolving }
        await sessionDrain(yields: 200)
        await gate.open()
        await sessionWaitUntil("umgeschaltet") { window(fixture)?.stage == .switched }

        #expect(engine.continuationCalls.count == 1)
        #expect(await fixture.archiveResolver.calls.count == resolvesBefore + 1)
        #expect(fixture.harness.factory.engines.count == 2)
        await fixture.finish()
    }

    @Test("Sprung während der Auflösung entwertet sie: Neuabruf am Ziel, kein Anschluss")
    func seekDuringResolveInvalidatesIt() async throws {
        let (fixture, engine) = try await playingArchive()
        let gate = SessionTestSignal()
        await fixture.archiveResolver.hold(until: gate)

        engine.emit(.ended)
        await sessionWaitUntil("Fenster löst auf") { window(fixture)?.stage == .resolving }
        fixture.model.seekArchive(toOffset: 10 * minute)
        await gate.open()
        fixture.pump()
        _ = try await fixture.awaitEngine(3)
        await sessionDrain(yields: 200)

        #expect(engine.continuationCalls.isEmpty)
        #expect(fixture.model.archivePlayback?.segment.start == ArchiveFixture.programmeStart.addingTimeInterval(10 * minute))
        #expect(window(fixture) == nil)
        await fixture.finish()
    }

    @Test("Jugendschutz-Sperre während der Auflösung: kein Anschluss, kein Neuabruf")
    func parentalLockDuringResolvePreventsTheContinuation() async throws {
        let (fixture, engine) = try await playingArchive()
        let gate = SessionTestSignal()
        await fixture.archiveResolver.hold(until: gate)

        engine.emit(.ended)
        await sessionWaitUntil("Fenster löst auf") { window(fixture)?.stage == .resolving }
        fixture.model.terminateForParentalLock()
        await gate.open()
        await sessionDrain(yields: 300)

        #expect(engine.continuationCalls.isEmpty)
        #expect(fixture.model.archivePlayback == nil)
        #expect(fixture.harness.factory.engines.count == 2)
        #expect(engine.teardownCount >= 1)
        await fixture.finish()
    }

    @Test("Verdrängung während der Auflösung: kein Anschluss")
    func displacementDuringResolvePreventsTheContinuation() async throws {
        let (fixture, engine) = try await playingArchive()
        let gate = SessionTestSignal()
        await fixture.archiveResolver.hold(until: gate)

        engine.emit(.ended)
        await sessionWaitUntil("Fenster löst auf") { window(fixture)?.stage == .resolving }
        _ = fixture.model.commitDisplacement(PlaybackDisplacement(deviceName: "iPad", foreignStartedAt: .now))
        await gate.open()
        await sessionDrain(yields: 300)

        #expect(engine.continuationCalls.isEmpty)
        #expect(fixture.model.archivePlayback == nil)
        #expect(fixture.harness.factory.engines.count == 2)
        await fixture.finish()
    }

    @Test("Zap aus der Senderliste während der Auflösung gewinnt: Live geladen, Anschluss verworfen")
    func zapDuringResolveWins() async throws {
        let (fixture, engine) = try await playingArchive()
        let gate = SessionTestSignal()
        await fixture.archiveResolver.hold(until: gate)

        engine.emit(.ended)
        await sessionWaitUntil("Fenster löst auf") { window(fixture)?.stage == .resolving }
        #expect(applyNeighbourZap(fixture) == .loadedInPlace)
        await gate.open()
        await sessionDrain(yields: 300)

        #expect(engine.continuationCalls.isEmpty)
        #expect(fixture.model.archivePlayback == nil)
        #expect(engine.loadCalls.last?.id == "202")
        #expect(engine.loadCalls.last?.archiveSegmentDuration == nil)
        // Der Zaun läuft wie beim gewöhnlichen Zappen: das erste Live-Bild wird veröffentlicht.
        await fixture.deliver(.playing, to: engine)
        #expect(fixture.model.playbackState == .playing)
        #expect(window(fixture) == nil)
        await fixture.finish()
    }

    @Test("Zap im umgeschalteten Fenster gewinnt: Live geladen, Wächter entwertet")
    func zapInTheSwitchedWindowWins() async throws {
        let (fixture, engine) = try await playingArchive()
        await switchToNextSegment(fixture, engine)
        let attempt = fixture.model.resolveAttempt

        #expect(applyNeighbourZap(fixture) == .loadedInPlace)
        await sessionDrain(yields: 200)
        #expect(window(fixture) == nil)
        #expect(fixture.model.archivePlayback == nil)
        #expect(engine.loadCalls.last?.id == "202")

        // Ein verspäteter Wächter findet kein Fenster mehr und lädt nichts neu.
        await fixture.harness.sleeper.wake(.seconds(4))
        await fixture.harness.sleeper.wake(.seconds(6))
        await sessionDrain(yields: 300)
        #expect(fixture.model.resolveAttempt == attempt)
        await fixture.deliver(.playing, to: engine)
        #expect(fixture.model.playbackState == .playing)
        await fixture.finish()
    }

    // MARK: - Wiedergabeabsicht (Plan 10.2, 12.2)

    @Test("Pause kurz vor dem eingereihten Ende: kein Anschluss mit Ton, Neuabruf startet pausiert")
    func pauseBeforeAQueuedEndStartsPaused() async throws {
        let (fixture, engine) = try await playingArchive()

        // Das Ende steht schon im Strom, die Pause kommt im selben Moment.
        engine.emit(.ended)
        fixture.model.togglePlayback()
        await sessionDrain(yields: 200)
        fixture.pump()
        let next = try await fixture.awaitEngine(3)

        #expect(engine.continuationCalls.isEmpty)
        #expect(next.pauseCount == 1)
        #expect(fixture.model.playbackIntent == .paused)
        await fixture.finish()
    }

    @Test("Abdeckung während der Auflösung: kein Anschluss, Neuabruf pausiert; Freigabe spielt weiter")
    func coverDuringResolveStartsPausedAndResumesOnRelease() async throws {
        let (fixture, engine) = try await playingArchive()
        let gate = SessionTestSignal()
        await fixture.archiveResolver.hold(until: gate)

        engine.emit(.ended)
        await sessionWaitUntil("Fenster löst auf") { window(fixture)?.stage == .resolving }
        fixture.model.applyParentalCover(true)
        await gate.open()
        fixture.pump()
        let next = try await fixture.awaitEngine(3)
        await sessionDrain(yields: 200)

        #expect(engine.continuationCalls.isEmpty)
        #expect(next.pauseCount == 1)
        let plays = next.playCount
        fixture.model.applyParentalCover(false)
        #expect(fixture.model.playbackIntent == .playing)
        #expect(next.playCount == plays + 1)
        await fixture.finish()
    }

    @Test("Hintergrund während der Auflösung: kein Anschluss, Neuabruf pausiert")
    func backgroundDuringResolveStartsPaused() async throws {
        let (fixture, engine) = try await playingArchive()
        let gate = SessionTestSignal()
        await fixture.archiveResolver.hold(until: gate)

        engine.emit(.ended)
        await sessionWaitUntil("Fenster löst auf") { window(fixture)?.stage == .resolving }
        fixture.model.scenePhaseChanged(.background)
        await gate.open()
        fixture.pump()
        let next = try await fixture.awaitEngine(3)
        await sessionDrain(yields: 200)

        #expect(engine.continuationCalls.isEmpty)
        #expect(next.pauseCount >= 1)
        #expect(fixture.model.playbackIntent == .paused)
        await fixture.finish()
    }

    @Test("Abdeckung im umgeschalteten Fenster pausiert die Engine, der Wächter ruht")
    func coverInTheSwitchedWindowPauses() async throws {
        let (fixture, engine) = try await playingArchive()
        await switchToNextSegment(fixture, engine)

        fixture.model.applyParentalCover(true)

        #expect(engine.pauseCount == 1)
        #expect(fixture.model.playbackIntent == .paused)
        #expect(fixture.model.archiveRuntime.seamless.watchTask == nil)
        #expect(engine.continuationCalls.count == 1)
        await fixture.finish()
    }

    @Test("B-899: Abdeckung über einer puffernden Live-Engine pausiert sie; die Freigabe spielt")
    func coverPausesABufferingLiveEngineAndReleasePlays() async throws {
        let fixture = try ArchiveFixture()
        let live = try await fixture.startLive()
        live.emit(.buffering)
        await sessionWaitUntil("Puffern") { fixture.model.playbackState == .buffering }

        fixture.model.applyParentalCover(true)
        #expect(fixture.model.playbackIntent == .paused)
        #expect(live.pauseCount == 1)

        let plays = live.playCount
        fixture.model.applyParentalCover(false)
        #expect(fixture.model.playbackIntent == .playing)
        #expect(live.playCount == plays + 1)
        await fixture.finish()
    }

    @Test("Abdeckung setzt die Absicht unabhängig vom Zustand; ein zu Ende gespielter Titel startet nie neu")
    func coverLeavesAnEndedTitleAlone() async throws {
        let fixture = try ArchiveFixture()
        let live = try await fixture.startLive()
        live.emit(.ended)
        await sessionWaitUntil("Ende") { fixture.model.playbackState == .ended }

        fixture.model.applyParentalCover(true)
        #expect(fixture.model.playbackIntent == .paused)
        #expect(live.pauseCount == 0)

        let plays = live.playCount
        fixture.model.applyParentalCover(false)
        #expect(fixture.model.playbackIntent == .playing)
        #expect(live.playCount == plays)
        await fixture.finish()
    }

    @Test("Abdeckung nach dem 4-s-Wächter pausiert die Engine trotz veröffentlichtem Puffern")
    func coverAfterTheRevealPausesTheEngine() async throws {
        let (fixture, engine) = try await playingArchive()
        await switchToNextSegment(fixture, engine)
        let attempt = fixture.model.resolveAttempt
        await fixture.harness.sleeper.wake(.seconds(4))
        await sessionWaitUntil("echter Zustand sichtbar") { fixture.model.playbackState == .buffering }

        fixture.model.applyParentalCover(true)

        #expect(engine.pauseCount == 1)
        #expect(fixture.model.playbackIntent == .paused)
        #expect(fixture.model.archiveRuntime.seamless.watchTask == nil)
        // Kein Rückfall unter der Abdeckung: der 10-s-Teil des Wächters ruht.
        await fixture.harness.sleeper.wake(.seconds(6))
        await sessionDrain(yields: 300)
        #expect(fixture.model.resolveAttempt == attempt)

        let plays = engine.playCount
        fixture.model.applyParentalCover(false)
        #expect(fixture.model.playbackIntent == .playing)
        #expect(engine.playCount == plays + 1)
        await fixture.finish()
    }

    @Test("Abdeckung bei vorher pausierter Archiv-Wiedergabe: die Freigabe spielt nicht an")
    func coverAfterAUserPauseDoesNotResume() async throws {
        let (fixture, engine) = try await playingArchive()
        await switchToNextSegment(fixture, engine)
        fixture.model.togglePlayback()
        await sessionWaitUntil("Pause angekommen") { fixture.model.playbackState == .paused }
        let plays = engine.playCount

        fixture.model.applyParentalCover(true)
        fixture.model.applyParentalCover(false)

        #expect(fixture.model.playbackIntent == .paused)
        #expect(engine.playCount == plays)
        await fixture.finish()
    }

    @Test("Hintergrund während der Abdeckung: die Freigabe spielt nicht an")
    func backgroundDuringTheCoverKeepsThePause() async throws {
        let (fixture, engine) = try await playingArchive()
        await switchToNextSegment(fixture, engine)

        fixture.model.applyParentalCover(true)
        fixture.model.scenePhaseChanged(.background)
        let plays = engine.playCount
        fixture.model.applyParentalCover(false)

        #expect(fixture.model.playbackIntent == .paused)
        #expect(engine.playCount == plays)
        await fixture.finish()
    }

    // MARK: - Hilfen

    private func applyNeighbourZap(_ fixture: ArchiveFixture) -> PlayerZapCoordinator.CommittedZapApplication {
        let target = CachedChannelSnapshot(
            streamID: "202", name: "Nachbar", tvgID: nil,
            streamURL: "https://example.invalid/live/202.ts", kind: .live,
            containerExtension: "ts", sourceID: fixture.harness.source?.id
        )
        let selection = LiveZapNavigationSession<CachedChannelSnapshot>.Selection(
            generation: 1, commandSerial: 1, requestID: nil, element: target, rawIndex: 0,
            window: LiveZapWindow(elements: [target], offset: 0, totalCount: 1, currentIndex: 0, cap: 5)
        )
        return fixture.model.zap.applyCommittedZap(
            selection: selection, stream: ResolvedStream(url: URL(string: "https://example.invalid/live/202.ts")!)
        )
    }

    private func isPlaying(_ phase: PlayerSessionModel.Phase) -> Bool {
        if case .playing = phase { return true }
        return false
    }
}
