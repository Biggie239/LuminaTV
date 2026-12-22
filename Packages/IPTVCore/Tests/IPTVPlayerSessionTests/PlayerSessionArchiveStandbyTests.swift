import Foundation
import SwiftData
import Testing
import IPTVModels
import IPTVSync
@testable import IPTVPlayback
@testable import IPTVPlayerSession

/// B-891 PR 3c: Vorausladen des nächsten Abschnitts (Plan 11.4–11.8, 12.2, 12.7) mit einer Engine,
/// die den Vertrag `ArchiveStandbyCapable` nachbildet. Aufbau wie `PlayerSessionArchiveSeamlessTests`:
/// Sendung seit 30 Minuten, erster Abschnitt 28 Minuten; 27,5 Minuten später ist B 27 Minuten lang.
@MainActor
@Suite("PlayerSessionModel – Archiv: Vorausladen")
struct PlayerSessionArchiveStandbyTests {
    private let minute: TimeInterval = 60

    private func archiveWithStandby(
        programmeMinutes: Double = 120, minutesIn: Double = 30
    ) async throws -> (ArchiveFixture, FakeStandbyPlaybackEngine) {
        let fixture = try ArchiveFixture(programmeMinutes: programmeMinutes, minutesIn: minutesIn)
        _ = try await fixture.startLive()
        fixture.harness.factory.makesStandbyEngines = true
        let engine = try #require(try await fixture.startArchive() as? FakeStandbyPlaybackEngine)
        engine.acceptsSeamlessContinuation = true
        return (fixture, engine)
    }

    /// B des ersten Abschnitts: beginnt am Ende von A (Minute 28), reicht bis „jetzt minus Abstand".
    private var standbySegment: ArchiveTimeline.Segment {
        .init(start: ArchiveFixture.programmeStart.addingTimeInterval(28 * minute), minutes: 27)
    }

    private func window(_ fixture: ArchiveFixture) -> PlayerSessionModel.ArchiveSeamlessWindow? {
        fixture.model.archiveRuntime.seamless.window
    }

    private func standby(_ fixture: ArchiveFixture) -> PlayerSessionModel.ArchiveStandbyRuntime {
        fixture.model.archiveRuntime.seamless.standby
    }

    /// Ein Schritt der Vorauslade-Wache.
    private func tick(_ fixture: ArchiveFixture) async {
        await fixture.harness.sleeper.wake(PlayerSessionModel.standbyPollInterval)
        await sessionDrain(yields: 400)
    }

    /// Übertragung fertig, 27,5 Minuten später: B wird vorbereitet.
    private func openStandby(
        _ fixture: ArchiveFixture, _ engine: FakeStandbyPlaybackEngine, ready: Bool = true,
        sourceLocation: SourceLocation = #_sourceLocation
    ) async {
        let before = engine.prepareCalls.count
        engine.isArchiveTransferComplete = true
        fixture.clock.advance(by: 27.5 * minute)
        await fixture.harness.sleeper.wake(PlayerSessionModel.standbyPollInterval)
        await sessionWaitUntil("B vorbereitet", sourceLocation: sourceLocation) {
            engine.prepareCalls.count == before + 1 && standby(fixture).openEpoch != nil
        }
        if ready { engine.markStandbyReady() }
    }

    /// Natürliches Ende von A melden.
    private func endNaturally(_ fixture: ArchiveFixture, _ engine: FakeStandbyPlaybackEngine) async {
        engine.mediaPositionFraction = 0.995
        await fixture.deliver(.ended, to: engine)
    }

    // MARK: - Vorbereiten (Plan 11.4 Schritt 1–4, 12.2)

    @Test("Vorbereiten nur mit fertiger Übertragung, Absicht „spielen“, aktiver Szene und ohne Abdeckung")
    func prepareNeedsTransferIntentSceneAndNoCover() async throws {
        let (fixture, engine) = try await archiveWithStandby()
        fixture.clock.advance(by: 27.5 * minute)

        await tick(fixture)
        #expect(engine.prepareCalls.isEmpty)

        engine.isArchiveTransferComplete = true
        fixture.model.scenePhaseChanged(.inactive)
        await tick(fixture)
        #expect(engine.prepareCalls.isEmpty)
        fixture.model.scenePhaseChanged(.active)

        fixture.model.applyParentalCover(true)
        await tick(fixture)
        #expect(engine.prepareCalls.isEmpty)
        fixture.model.applyParentalCover(false)
        await fixture.deliver(.playing, to: engine)

        fixture.model.togglePlayback()
        await sessionDrain(yields: 200)
        await tick(fixture)
        #expect(engine.prepareCalls.isEmpty)
        fixture.model.togglePlayback()
        await fixture.deliver(.playing, to: engine)

        await tick(fixture)
        await sessionWaitUntil("B vorbereitet") { engine.prepareCalls.count == 1 }
        let media = try #require(engine.prepareCalls.first?.media)
        #expect(media.archiveSegmentDuration == 27 * minute)
        #expect(media.kind == .live)
        #expect(await fixture.archiveResolver.calls.last == .init(start: standbySegment.start, minutes: 27))
        #expect(engine.prepareCalls.first?.generation == standby(fixture).openEpoch)
        await fixture.finish()
    }

    @Test("Leerer Folgeabschnitt: kein B; kurzer Folgeabschnitt: B mit einer Minute (Plan 12.7)")
    func emptyAndShortFollowingSegments() async throws {
        let (fixture, engine) = try await archiveWithStandby()
        engine.isArchiveTransferComplete = true

        // Bis „jetzt minus Abstand" ist hinter Minute 28 noch keine volle Minute aufgezeichnet.
        fixture.clock.advance(by: 0.5 * minute)
        await tick(fixture)
        #expect(engine.prepareCalls.isEmpty)
        #expect(await fixture.archiveResolver.calls.count == 1)

        fixture.clock.advance(by: 0.7 * minute)
        await tick(fixture)
        await sessionWaitUntil("kurzes B vorbereitet") { engine.prepareCalls.count == 1 }
        #expect(engine.prepareCalls.first?.media.archiveSegmentDuration == minute)
        await fixture.finish()
    }

    @Test("Verspätete Auflösung nach einer Pause: kein B (Generation, Plan 12.2)")
    func lateResolveAfterAPauseIsDiscarded() async throws {
        let (fixture, engine) = try await archiveWithStandby()
        let gate = SessionTestSignal()
        await fixture.archiveResolver.hold(until: gate)
        let resolvesBefore = await fixture.archiveResolver.calls.count
        engine.isArchiveTransferComplete = true
        fixture.clock.advance(by: 27.5 * minute)

        await tick(fixture)
        await sessionWaitUntil("Auflösung läuft") { await fixture.archiveResolver.calls.count == resolvesBefore + 1 }
        fixture.model.togglePlayback()
        await gate.open()
        await sessionDrain(yields: 400)

        #expect(engine.prepareCalls.isEmpty)
        #expect(standby(fixture).openEpoch == nil)
        await fixture.finish()
    }

    @Test("Deckel: höchstens zwei Vorauslade-Öffnungen je Grenze")
    func atMostTwoOpensPerBoundary() async throws {
        let (fixture, engine) = try await archiveWithStandby()
        await openStandby(fixture, engine, ready: false)

        for _ in 0..<2 {
            fixture.model.togglePlayback()
            await sessionDrain(yields: 200)
            fixture.model.togglePlayback()
            await fixture.deliver(.playing, to: engine)
            await tick(fixture)
        }
        await tick(fixture)

        #expect(engine.prepareCalls.count == 2)
        #expect(standby(fixture).opensAtBoundary == 2)
        await fixture.finish()
    }

    // MARK: - Übernahme (Plan 11.4 Schritt 6–7, 12.5)

    @Test("Übernahme am natürlichen Ende: kein neuer Versuch, kein Phasenwechsel, kein veröffentlichtes Ende oder Puffern")
    func takeoverStaysInTheAttempt() async throws {
        let (fixture, engine) = try await archiveWithStandby()
        await openStandby(fixture, engine)
        let attempt = fixture.model.resolveAttempt

        await endNaturally(fixture, engine)

        #expect(engine.takeoverCalls.count == 1)
        #expect(engine.continuationCalls.isEmpty)
        #expect(fixture.model.resolveAttempt == attempt)
        #expect(fixture.harness.factory.engines.count == 2)
        #expect(engine.loadCalls.count == 1)
        #expect(engine.teardownCount == 0)
        #expect(isPlaying(fixture.model.phase))
        #expect(fixture.model.playbackState == .playing)
        #expect(fixture.model.archivePlayback?.segment == standbySegment)
        #expect(fixture.model.archivePosition?.offset == 28 * minute)
        #expect(window(fixture)?.fromStandby == true)
        await fixture.deliver(.buffering, to: engine)
        #expect(fixture.model.playbackState == .playing)

        engine.showStandbyPicture()
        await sessionDrain(yields: 200)
        #expect(engine.unmuteDecisions == [true])
        #expect(window(fixture) == nil)
        #expect(fixture.model.playbackState == .playing)
        #expect(fixture.model.resolveAttempt == attempt)
        let progress = try ModelContext(fixture.harness.container).fetchCount(FetchDescriptor<WatchProgress>())
        #expect(progress == 0)
        await fixture.finish()
    }

    @Test("Doppelte Ende-Meldung: genau eine Übernahme, das zweite Ende gehört keinem Abschnitt")
    func duplicateEndTakesOverOnce() async throws {
        let (fixture, engine) = try await archiveWithStandby()
        await openStandby(fixture, engine)
        let attempt = fixture.model.resolveAttempt
        engine.mediaPositionFraction = 0.995

        engine.emit(.ended)
        engine.emit(.ended)
        await sessionDrain(yields: 400)

        #expect(engine.takeoverCalls.count == 1)
        #expect(engine.continuationCalls.isEmpty)
        #expect(window(fixture)?.stage == .switched)
        #expect(fixture.model.resolveAttempt == attempt)
        #expect(fixture.model.playbackState == .playing)
        await fixture.finish()
    }

    @Test("B am Ende nicht bereit: zuerst verwerfen, dann Anschluss auf derselben Instanz (K4b)")
    func notReadyAtTheEndDiscardsThenContinues() async throws {
        let (fixture, engine) = try await archiveWithStandby()
        await openStandby(fixture, engine, ready: false)
        engine.callLog.removeAll()

        await endNaturally(fixture, engine)
        await sessionWaitUntil("K4b umgeschaltet") { window(fixture)?.stage == .switched }

        #expect(engine.takeoverCalls.isEmpty)
        let discard = try #require(engine.callLog.firstIndex(of: "discard"))
        let continued = try #require(engine.callLog.firstIndex(of: "continue"))
        #expect(discard < continued)
        #expect(engine.continuationCalls.count == 1)
        await fixture.finish()
    }

    @Test("Fehler nach der Übernahme: Ende → K4b mit demselben Abschnitt, Fehler → Neuabruf (K4a)", arguments: [false, true])
    func failureAfterTheTakeover(fails: Bool) async throws {
        let (fixture, engine) = try await archiveWithStandby()
        await openStandby(fixture, engine)
        await endNaturally(fixture, engine)
        await sessionWaitUntil("übernommen und bestätigt") {
            window(fixture)?.fromStandby == true && window(fixture)?.awaitsSwitchAck == false
        }
        let attempt = fixture.model.resolveAttempt

        if fails {
            await fixture.deliver(.failed(.loadFailed("abgebrochen")), to: engine)
            _ = try await fixture.awaitEngine(3)
            #expect(fixture.model.resolveAttempt == attempt + 1)
            #expect(engine.continuationCalls.isEmpty)
        } else {
            await fixture.deliver(.ended, to: engine)
            await sessionWaitUntil("K4b umgeschaltet") { window(fixture)?.stage == .switched && engine.continuationCalls.count == 1 }
            #expect(engine.continuationCalls.first?.archiveSegmentDuration == standbySegment.duration)
            #expect(fixture.model.resolveAttempt == attempt)
            #expect(window(fixture)?.fromStandby == false)
        }
        #expect(fixture.model.archivePlayback?.segment == standbySegment)
        await fixture.finish()
    }

    @Test("Sendungsende: Nach dem letzten Abschnitt gibt es kein B, das Ende führt zu Live")
    func noStandbyAfterTheProgrammeEnds() async throws {
        // Sendung 29,5 Minuten, gestartet bei Minute 29: A = 0…27, B = 27…29 (bis Sendungsende).
        let (fixture, engine) = try await archiveWithStandby(programmeMinutes: 29.5, minutesIn: 29)
        engine.isArchiveTransferComplete = true
        fixture.clock.advance(by: 2.5 * minute)
        await tick(fixture)
        await sessionWaitUntil("B vorbereitet") { engine.prepareCalls.count == 1 }
        #expect(engine.prepareCalls.first?.media.archiveSegmentDuration == 2 * minute)
        engine.markStandbyReady()
        await endNaturally(fixture, engine)
        engine.showStandbyPicture()
        await sessionDrain(yields: 200)
        #expect(window(fixture) == nil)
        let attempt = fixture.model.resolveAttempt

        engine.isArchiveTransferComplete = true
        await tick(fixture)
        await tick(fixture)
        #expect(engine.prepareCalls.count == 1)

        await endNaturally(fixture, engine)
        await sessionWaitUntil("zurück zu Live") { fixture.model.resolveAttempt == attempt + 1 }
        #expect(fixture.model.archivePlayback == nil)
        #expect(engine.takeoverCalls.count == 1)
        await fixture.finish()
    }

}

/// Ablehnung, Ereignisse während B existiert, und kein Ton unter der Abdeckung.
extension PlayerSessionArchiveStandbyTests {
    // MARK: - Ablehnung (Plan 11.4 Schritt 5)

    @Test("B abgelehnt: verwerfen, an dieser Grenze nicht erneut, am Ende K4b")
    func refusedStandbyFallsBackToTheSameInstance() async throws {
        let (fixture, engine) = try await archiveWithStandby()
        await openStandby(fixture, engine, ready: false)
        engine.markStandbyFailed()

        await tick(fixture)
        #expect(engine.discardCount == 1)
        #expect(standby(fixture).boundaryRefused)
        await tick(fixture)
        #expect(engine.prepareCalls.count == 1)

        await endNaturally(fixture, engine)
        await sessionWaitUntil("K4b umgeschaltet") { window(fixture)?.stage == .switched }
        #expect(engine.takeoverCalls.isEmpty)
        #expect(engine.continuationCalls.count == 1)
        #expect(!standby(fixture).isDisabledForSession)
        await fixture.finish()
    }

    @Test("Zwei abgelehnte Grenzen in Folge schalten das Vorausladen für die Sitzung ab")
    func twoRefusedBoundariesDisableTheStandby() async throws {
        let (fixture, engine) = try await archiveWithStandby()
        await openStandby(fixture, engine, ready: false)
        engine.markStandbyFailed()
        await tick(fixture)
        await endNaturally(fixture, engine)
        await sessionWaitUntil("K4b umgeschaltet") { window(fixture)?.stage == .switched }
        engine.hasDisplayedPictureOfCurrentMedia = true
        await fixture.deliver(.playing, to: engine)
        #expect(window(fixture) == nil)

        // Zweite Grenze: wieder abgelehnt.
        fixture.clock.advance(by: 26 * minute)
        await tick(fixture)
        await sessionWaitUntil("zweites B vorbereitet") { engine.prepareCalls.count == 2 }
        engine.markStandbyFailed()
        await tick(fixture)

        #expect(standby(fixture).isDisabledForSession)
        #expect(standby(fixture).consecutiveRefusedBoundaries == 2)
        #expect(standby(fixture).watchTask == nil)
        await tick(fixture)
        await tick(fixture)
        #expect(engine.prepareCalls.count == 2)
        await fixture.finish()
    }

    // MARK: - Ereignisse verwerfen B vor allem anderen (Plan 11.5)

    enum Event: String, CaseIterable, Sendable {
        case pause, background, seek, zap, parentalLock, displacement
    }

    @Test("Pause, Hintergrund, Sprung, Zap, Sperre und Verdrängung verwerfen B vor allem anderen", arguments: Event.allCases)
    func eventsDiscardTheStandbyFirst(_ event: Event) async throws {
        let (fixture, engine) = try await archiveWithStandby()
        await openStandby(fixture, engine)
        engine.callLog.removeAll()

        let mutation: String
        switch event {
        case .pause:
            fixture.model.togglePlayback()
            mutation = "pause"
        case .background:
            fixture.model.scenePhaseChanged(.background)
            mutation = "pause"
        case .seek:
            fixture.model.seekArchive(toOffset: 10 * minute)
            mutation = "seek"
        case .zap:
            #expect(applyNeighbourZap(fixture) == .loadedInPlace)
            mutation = "load"
        case .parentalLock:
            fixture.model.terminateForParentalLock()
            mutation = "teardown"
        case .displacement:
            _ = fixture.model.commitDisplacement(PlaybackDisplacement(deviceName: "iPad", foreignStartedAt: .now))
            mutation = "teardown"
        }

        #expect(engine.callLog.first == "discard", "Aufrufe: \(engine.callLog)")
        let discard = try #require(engine.callLog.firstIndex(of: "discard"))
        let target = try #require(engine.callLog.firstIndex(of: mutation), "Aufrufe: \(engine.callLog)")
        #expect(discard < target)
        #expect(standby(fixture).openEpoch == nil)
        await fixture.finish()
    }

    // MARK: - Kein Ton unter der Abdeckung (Plan 12.2)

    @Test("Abdeckung zwischen Ende und Übernahme: keine Übernahme, kein Ton, Neuabruf pausiert")
    func coverBetweenTheEndAndTheTakeover() async throws {
        let (fixture, engine) = try await archiveWithStandby()
        await openStandby(fixture, engine)
        engine.mediaPositionFraction = 0.995
        engine.callLog.removeAll()

        // Das Ende steht schon im Strom, die Abdeckung kommt im selben Moment.
        engine.emit(.ended)
        fixture.model.applyParentalCover(true)
        await sessionDrain(yields: 300)
        fixture.pump()
        let next = try await fixture.awaitEngine(3)

        #expect(engine.takeoverCalls.isEmpty)
        #expect(engine.unmuteDecisions.isEmpty)
        #expect(engine.callLog.first == "discard")
        #expect(next.pauseCount == 1)
        await fixture.finish()
    }

    @Test("Abdeckung zwischen Übernahme und erstem Bild: die Prüfung direkt vor dem Entstummen verweigert den Ton")
    func coverBeforeTheFirstPictureKeepsItMuted() async throws {
        let (fixture, engine) = try await archiveWithStandby()
        await openStandby(fixture, engine)
        await endNaturally(fixture, engine)
        await sessionWaitUntil("übernommen") { window(fixture)?.fromStandby == true }

        fixture.model.applyParentalCover(true)
        engine.showStandbyPicture()
        await sessionDrain(yields: 200)

        #expect(engine.unmuteDecisions == [false])
        #expect(fixture.model.playbackIntent == .paused)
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
