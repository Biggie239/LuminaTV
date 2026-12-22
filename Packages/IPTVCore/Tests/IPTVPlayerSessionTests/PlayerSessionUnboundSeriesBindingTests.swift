import Foundation
import Testing
import IPTVModels
import IPTVPlayback
import IPTVSync
@testable import IPTVPlayerSession

/// B-931 (Nutzerentscheid 2026-12-14): Die Folgenbindung gilt für jede Serienfolge, auch ohne Zugang zu den
/// Abschnittsmarken. Ohne Zugang führt der einzige Wechsel über den Countdown am Ende (`advanceToNextEpisode`);
/// danach lebt die Engine von Folge A bis zum Neuaufbau weiter (Zwischenfenster). Jeder Fall hier war auf dem Stand
/// vor B-931 rot (Wege W1–W7, S3).
@MainActor
@Suite("PlayerSessionModel – Folgenbindung ohne Zugang (B-931)")
struct PlayerSessionUnboundSeriesBindingTests {
    /// Folge A ohne Zugang endet, der Countdown zeigt B, der Nutzer tippt „Jetzt abspielen“: Zwischenfenster.
    private func switchedAfterTheEnd() async throws -> SegmentSession {
        let session = try await SegmentSession.start(withAccess: false, autoplay: true, time: nil)
        session.engine.emit(.ended)
        await sessionWaitUntil("Countdown für B") { session.model.autoplayPrompt == session.entryB }
        session.model.advanceToNextEpisode(session.entryB)
        #expect(session.model.currentItem.streamID == "ep-b")
        return session
    }

    @Test("Grundsatz: ohne Zugang gibt es eine Bindung, aber keinen Abruf, kein Angebot und keinen Abschnittstakt")
    func withoutAccessThereIsABindingButNoSegmentWork() async throws {
        let session = try await SegmentSession.start(withAccess: false, autoplay: true, time: nil)
        await sessionDrain()
        #expect(session.model.segmentRuntime.attempt != nil)
        #expect(session.model.segmentRuntime.attempt?.work == nil)
        #expect(await session.provider.calls.isEmpty)
        #expect(session.model.skipOffer == .none)
        #expect(await session.harness.sleeper.waitingCount(.seconds(1)) == 0)
        // Auch Abdeckung, Aufhebung und Wechsel über den Countdown starten ohne Zugang keine Arbeit (früher T24).
        session.engine.emit(.ended)
        await sessionWaitUntil("Countdown") { session.model.autoplayPrompt == session.entryB }
        session.model.applyParentalCover(true)
        session.model.applyParentalCover(false)
        session.model.advanceToNextEpisode(session.entryB)
        #expect(session.model.presentedSkipOffer == nil)
        #expect(await session.provider.calls.isEmpty)
        #expect(!(await session.harness.sleeper.calls.contains(.seconds(1))))
        await session.finish()
    }

    @Test("W1) Schließen direkt nach „Jetzt abspielen“ schreibt keinen Stand für die neue Folge")
    func closingInTheSwitchWindowWritesNothingForTheNewEpisode() async throws {
        let session = try await switchedAfterTheEnd()
        session.engine.playbackTime = PlaybackTime(position: 1_200, duration: 2_700)
        session.model.handleDisappear(isPiPActive: false)
        await session.finish()
        #expect(try session.rowCount("ep-b") == 0)
        #expect(try session.finishedStreamIDs() == ["ep-a"])
    }

    @Test("W2) die Jugendschutz-Sperre im Zwischenfenster schreibt keinen Stand für die neue Folge")
    func lockInTheSwitchWindowWritesNothingForTheNewEpisode() async throws {
        let session = try await switchedAfterTheEnd()
        session.engine.playbackTime = PlaybackTime(position: 1_200, duration: 2_700)
        session.model.terminateForParentalLock()
        await session.finish()
        #expect(try session.rowCount("ep-b") == 0)
        #expect(try session.finishedStreamIDs() == ["ep-a"])
    }

    @Test("W3) Schließen mit Bild-in-Bild im Zwischenfenster übergibt die alte Engine nicht")
    func closingWithPiPInTheSwitchWindowDoesNotHandOver() async throws {
        let session = try await switchedAfterTheEnd()
        session.model.handleDisappear(isPiPActive: true)
        #expect(session.harness.pipHolder.detachCalls == 0)
        #expect(session.engine.teardownCount == 1)
        await session.finish()
        #expect(try session.rowCount("ep-b") == 0)
    }

    @Test("W4) eine Verdrängung im Zwischenfenster friert nichts für die neue Folge ein")
    func displacementInTheSwitchWindowFreezesNothing() async throws {
        let session = try await switchedAfterTheEnd()
        await session.displace()
        #expect(session.model.displacedResume == nil)
        await session.finish()
        #expect(try session.rowCount("ep-b") == 0)
    }

    @Test("W5/W6) gepuffertes Playing und Ended der alten Engine lassen die neue Folge unberührt")
    func bufferedEventsOfTheOldEngineLeaveTheNewEpisodeAlone() async throws {
        let session = try await switchedAfterTheEnd()
        session.engine.emit(.playing)
        session.engine.playbackTime = SegmentSession.endTime
        session.engine.emit(.ended)
        await sessionDrain()
        #expect(session.model.progressTask == nil)
        #expect(await session.harness.sleeper.waitingCount(.seconds(10)) == 0)
        #expect(session.model.autoplayPrompt == nil)
        #expect(session.harness.callbacks.count == 0)
        await session.finish()
        #expect(try session.finishedStreamIDs() == ["ep-a"])
        #expect(try session.rowCount("ep-b") == 0)
    }

    @Test("W7) ein spätes Failed der alten Engine setzt die Phase der neuen Folge nicht auf Fehler")
    func lateFailureOfTheOldEngineDoesNotFailThePhase() async throws {
        let session = try await switchedAfterTheEnd()
        session.engine.emit(.failed(.loadFailed("spät")))
        await session.run.value
        #expect(!isFailed(session.model.phase))
        #expect(session.model.currentItem.streamID == "ep-b")
        await session.model.segmentRuntime.progressChain.flush()
        #expect(try session.rowCount("ep-b") == 0)
    }

    @Test("T23 neu) ohne Zugang wirkt ein zweites Ende derselben Abspielrunde nicht erneut")
    func aSecondEndOfTheSameRoundDoesNothing() async throws {
        let session = try await SegmentSession.start(withAccess: false, autoplay: true, time: nil)
        session.engine.emit(.ended)
        await sessionWaitUntil("Countdown") { session.model.autoplayPrompt == session.entryB }
        session.model.autoplayPrompt = nil
        session.engine.emit(.ended)
        await sessionDrain()
        #expect(session.model.autoplayPrompt == nil)
        await session.finish()
        #expect(try session.finishedStreamIDs() == ["ep-a"])
        #expect(try session.rowCount("ep-a") == 1)
    }

    @Test("T23 neu) ohne Zugang meldet die letzte Folge das Schließen nur einmal je Abspielrunde")
    func theLastEpisodeDismissesOncePerRound() async throws {
        let session = try await SegmentSession.start(
            withAccess: false, autoplay: true, time: nil, lastEpisodeOnly: true
        )
        session.engine.emit(.ended)
        await sessionWaitUntil("Schließen gemeldet") { session.harness.callbacks.count == 1 }
        session.engine.emit(.ended)
        await sessionDrain()
        #expect(session.harness.callbacks.count == 1)
        await session.finish()
    }

    @Test("S3) ein abgebrochener Start setzt mit einem späten Auflösungsfehler keine Fehlerphase", arguments: [false, true])
    func aCancelledStartDoesNotFailThePhase(withAccess: Bool) async throws {
        let source = makeSessionSource()
        let item = sessionItem(streamID: "s3-folge", kind: .series, sourceID: source.id)
        let provider = FakeEpisodeSegmentProvider()
        let harness = try SessionHarness(
            item: item, source: source,
            episodeSegments: withAccess ? EpisodeSegmentsAccess(provider: provider, seriesIMDbID: { "tt1" }) : nil
        )
        try seedSessionSource(source, in: harness.container)
        let gate = SessionTestSignal()
        await harness.resolver.setGate(gate)
        await harness.resolver.setResult(.failure(.invalidSource))
        let run = Task { @MainActor in await harness.model.resolveAndLoad(isAutoplayEnabled: false) }
        await sessionWaitUntil("Auflösung läuft") { await harness.resolver.calls.count == 1 }
        run.cancel()
        await gate.open()
        await run.value
        #expect(!isFailed(harness.model.phase), "ein abgebrochener Start setzte die Fehlerphase")
        #expect(harness.factory.engines.isEmpty)
    }

    /// Ein bloß abgebrochener Start, dessen Auflösung danach noch gelingt, übernimmt keine Engine.
    @Test("S2) ein abgebrochener Start übernimmt nach erfolgreicher Auflösung keine Engine", arguments: [false, true])
    func aCancelledStartAdoptsNoEngine(withAccess: Bool) async throws {
        let source = makeSessionSource()
        let item = sessionItem(streamID: "s2-folge", kind: .series, sourceID: source.id)
        let provider = FakeEpisodeSegmentProvider()
        let harness = try SessionHarness(
            item: item, source: source,
            episodeSegments: withAccess ? EpisodeSegmentsAccess(provider: provider, seriesIMDbID: { "tt1" }) : nil
        )
        try seedSessionSource(source, in: harness.container)
        let gate = SessionTestSignal()
        await harness.resolver.setGate(gate)
        let run = Task { @MainActor in await harness.model.resolveAndLoad(isAutoplayEnabled: false) }
        await sessionWaitUntil("Auflösung läuft") { await harness.resolver.calls.count == 1 }
        run.cancel()
        await gate.open()
        await run.value
        #expect(harness.model.engine == nil, "ein abgebrochener Start übernahm eine Engine")
        #expect(harness.factory.engines.allSatisfy { $0.teardownCount >= 1 })
        #expect(!isFailed(harness.model.phase))
    }
}
