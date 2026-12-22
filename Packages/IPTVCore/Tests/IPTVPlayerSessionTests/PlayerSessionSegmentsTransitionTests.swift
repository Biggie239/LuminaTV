import Foundation
import Testing
import IPTVModels
import IPTVPlayback
import IPTVSync
@testable import IPTVPlayerSession

/// Der Folgenwechsel (Autoplay) derselben Sitzung und die Abdeckung beim gesperrten Wechsel. Je
/// Weg Null- bzw. Eins-Beleg beim Anbieter; der Netzpegel selbst gehört dem Dienst (`EpisodeSegmentServiceNetworkLevelTests`,
/// `EpisodeSegmentsWiringHostedTests`).
@MainActor
@Suite("PlayerSessionModel – Abschnittsmarken: Folgenwechsel und Sperre")
struct PlayerSessionSegmentsTransitionTests {
    private static let episodeTwo = EpisodeSegmentReference(imdbID: SegmentSession.seriesIMDbID, season: 1, episode: 2)

    /// Folge A läuft, ihr Ende ist erreicht und der Countdown steht; der Wechsel zu B ist noch nicht vollzogen.
    private func sessionAtTheEndOfTheFirstEpisode() async throws -> SegmentSession {
        let session = try await SegmentSession.start(answer: nil, autoplay: true, time: nil)
        await session.waitForRequests(1)
        session.engine.emit(.ended)
        await sessionWaitUntil("Autoplay-Countdown") { session.model.autoplayPrompt == session.entryB }
        return session
    }

    @Test("Autoplay im Vordergrund mit Kontext stellt für die nächste Folge genau eine Anfrage")
    func autoplayInTheForegroundSendsExactlyOneRequestForTheNextEpisode() async throws {
        let session = try await sessionAtTheEndOfTheFirstEpisode()
        session.model.advanceToNextEpisode(session.entryB)
        let next = await session.rebuildAfterSwitch(playing: PlaybackTime(position: 20, duration: 2_700))
        await session.waitForRequests(2)
        await sessionDrain()

        let calls = await session.provider.calls
        #expect(calls.count == 2, "eine Anfrage je Folge, keine weitere")
        #expect(calls[1].request.streamID == "ep-b")
        #expect(calls[1].request.reference == Self.episodeTwo)
        next.engine.finishStateStream()
        await next.run.value
        await session.finish()
    }

    @Test("Folgenwechsel auf eine gesperrte Folge: Abdeckung vor dem ersten Bild, null Anfragen")
    func aLockedNextEpisodeSendsNothingWhileCovered() async throws {
        let session = try await sessionAtTheEndOfTheFirstEpisode()
        session.model.advanceToNextEpisode(session.entryB)
        // Das Tor der Oberfläche deckt die neue Folge ab, sobald das Ziel wechselt (`PlayerScreen.onChange(isCovered)`).
        session.model.applyParentalCover(true)
        let next = await session.rebuildAfterSwitch(playing: PlaybackTime(position: 20, duration: 2_700))
        await sessionDrain()
        #expect(await session.provider.calls.count == 1, "nur die Anfrage der ersten Folge; für die gesperrte keine")
        #expect(session.model.segmentRuntime.attempt?.referenceSpent == false)

        // Nach der Freigabe gilt der Start wieder, mit der Referenz der neuen Folge.
        session.model.applyParentalCover(false)
        await session.waitForRequests(2)
        #expect(await session.provider.calls[1].request.reference == Self.episodeTwo)
        next.engine.finishStateStream()
        await next.run.value
        await session.finish()
    }
}
