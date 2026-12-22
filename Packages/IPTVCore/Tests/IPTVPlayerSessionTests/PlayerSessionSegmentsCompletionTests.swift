import Foundation
import Testing
import IPTVModels
import IPTVPlayback
import IPTVSync
@testable import IPTVPlayerSession

/// B-907 PR 3 (Plan 11, A1): Abspann, „Nächste Folge“ und der eine Abschlussweg.
@MainActor
@Suite("PlayerSessionModel – Abschnittsmarken: Abspann und Abschluss")
struct PlayerSessionSegmentsCompletionTests {
    private static let credits = PlaybackTime(position: 2_550, duration: 2_700)
    private static let theEnd = PlaybackTime(position: 2_700, duration: 2_700)
    private static let countdown = SkipOffer.nextEpisode(countdown: true, postCreditsScene: false)
    private static let buttonOnly = SkipOffer.nextEpisode(countdown: false, postCreditsScene: false)

    private func creditsSession() async throws -> SegmentSession {
        let session = try await SegmentSession.start(
            answer: SegmentSession.outro, autoplay: true, time: Self.credits
        )
        await session.waitForOffer(Self.countdown)
        return session
    }

    @Test("j) Tipp im Abspann wechselt zu B, markiert nur A und wechselt kein zweites Mal")
    func tapInCreditsSwitchesOnceAndMarksOnlyTheOldEpisode() async throws {
        let session = try await creditsSession()
        let attempt = session.model.resolveAttempt

        let ticket = try session.ticket()
        session.model.playNextEpisodeFromCredits(ticket)
        #expect(session.model.currentItem.streamID == "ep-b")
        #expect(session.model.resolveAttempt == attempt + 1)
        #expect(session.model.skipOffer == .none)
        await sessionWaitUntil("A ist als gesehen markiert") { (try? session.finishedStreamIDs()) == ["ep-a"] }

        session.model.playNextEpisodeFromCredits(ticket)
        await sessionDrain()
        #expect(session.model.currentItem.streamID == "ep-b")
        #expect(session.model.resolveAttempt == attempt + 1)
        #expect(try session.finishedStreamIDs() == ["ep-a"])
        #expect(session.harness.callbacks.count == 0)
        await session.finish()
    }

    @Test("k) spätes Ended der alten Folge markiert B nicht und setzt keinen Countdown")
    func lateEndedAfterTheSwitchTouchesNothing() async throws {
        let session = try await creditsSession()
        session.model.playNextEpisodeFromCredits(try session.ticket())
        await sessionWaitUntil("A ist als gesehen markiert") { (try? session.finishedStreamIDs()) == ["ep-a"] }

        session.engine.playbackTime = Self.theEnd
        session.engine.emit(.ended)
        await sessionDrain()
        #expect(session.model.autoplayPrompt == nil)
        #expect(session.model.skipOffer == .none)
        #expect(try session.finishedStreamIDs() == ["ep-a"])
        #expect(try session.rowCount("ep-a") == 1)
        await session.finish()
    }

    @Test("k) Ended einer abgelösten Engine nach dem Neuaufbau bleibt wirkungslos")
    func endedOfAReplacedEngineIsIgnored() async throws {
        let session = try await creditsSession()
        // Die Marke, die die Beobachtung von A bei ihrem Beginn festhielt.
        let tokenA = session.model.segmentRuntime.attempt?.token
        session.model.playNextEpisodeFromCredits(try session.ticket())
        await sessionWaitUntil("A ist als gesehen markiert") { (try? session.finishedStreamIDs()) == ["ep-a"] }

        // Die Oberfläche startet den Versuch für B (`.task(id:)`); die alte Engine wird abgebaut.
        let secondRun = Task { @MainActor in
            await session.model.resolveAndLoad(isAutoplayEnabled: true)
        }
        await sessionWaitUntil("zweite Engine") { session.harness.factory.engines.count == 2 }
        session.engine.playbackTime = Self.theEnd
        session.model.handlePlaybackEnded(tokenA, isAutoplayEnabled: true, endedEngine: session.engine)
        #expect(session.model.autoplayPrompt == nil)
        #expect(try session.finishedStreamIDs() == ["ep-a"])

        session.harness.factory.engines[1].finishStateStream()
        await secondRun.value
        await session.run.value
    }

    @Test("l) natürliches Ende ohne Angebot: Countdown, einmal markiert, einmal gesetzt")
    func naturalEndWithoutOfferKeepsTheOldBehaviour() async throws {
        let session = try await SegmentSession.start(answer: nil, autoplay: true, time: nil)
        await session.waitForRequests(1)
        session.engine.emit(.ended)
        await sessionWaitUntil("Autoplay-Countdown") { session.model.autoplayPrompt == session.entryB }
        #expect(session.model.skipOffer == .none)
        await session.model.segmentRuntime.progressChain.flush()
        #expect(try session.finishedStreamIDs() == ["ep-a"])

        // Zweites Ende derselben Engine: Der Nutzer hat den Countdown beendet, nichts setzt ihn neu.
        session.model.cancelAutoplayAndDismiss()
        session.model.handlePlaybackEnded(
            session.model.segmentRuntime.attempt?.token, isAutoplayEnabled: true, endedEngine: session.engine
        )
        #expect(session.model.autoplayPrompt == nil)
        #expect(session.harness.callbacks.count == 1)
        #expect(try session.rowCount("ep-a") == 1)
        #expect(try session.finishedStreamIDs() == ["ep-a"])
        await session.finish()
    }

    @Test("m) Abbrechen gilt für die Folge: am Ende nur der Knopf, Wechsel ohne Doppelmarke")
    func cancelAppliesToTheWholeEpisode() async throws {
        let session = try await creditsSession()
        session.model.cancelCreditsCountdown(try session.ticket())
        #expect(session.model.skipOffer == Self.buttonOnly)

        session.engine.playbackTime = Self.theEnd
        session.engine.emit(.ended)
        await sessionWaitUntil("Ende verarbeitet, nur der Knopf bleibt") {
            session.model.segmentRuntime.attempt?.work?.offerState == nil && session.model.skipOffer == Self.buttonOnly
        }
        #expect(session.model.autoplayPrompt == nil)
        #expect(session.harness.callbacks.count == 0)
        await sessionWaitUntil("A ist als gesehen markiert") { (try? session.finishedStreamIDs()) == ["ep-a"] }

        let attempt = session.model.resolveAttempt
        session.model.playNextEpisodeFromCredits(try session.ticket())
        #expect(session.model.currentItem.streamID == "ep-b")
        #expect(session.model.resolveAttempt == attempt + 1)
        #expect(session.model.skipOffer == .none)
        await sessionDrain()
        #expect(try session.finishedStreamIDs() == ["ep-a"])
        #expect(try session.rowCount("ep-a") == 1)
        #expect(try session.rowCount("ep-b") == 0)
        await session.finish()
    }
}
