import Foundation
import Testing
import IPTVModels
import IPTVPlayback
import IPTVSync
@testable import IPTVPlayerSession

/// B-907 PR 3 (Plan-Nachtrag 2026-11-27): „Gesehen“ wird von keinem späteren Schreiber
/// zurückgenommen, und im Zwischenfenster nach dem Wechsel gehört die alte Engine nicht zur neuen Folge.
@MainActor
@Suite("PlayerSessionModel – Versuchsbindung: Schreibordnung und Zwischenfenster")
struct PlayerSessionSegmentsWriteOrderTests {
    /// Der letzte Schreiber, der nach dem Tipp im Abspann noch etwas zu sichern hätte.
    enum LastWriter: String, CaseIterable, CustomTestStringConvertible, Sendable {
        case streamEnd, cancellation, close, lock, displacement

        var testDescription: String { rawValue }

        @MainActor
        func apply(to session: SegmentSession) async {
            switch self {
            case .streamEnd: break
            case .cancellation: session.run.cancel()
            case .close: session.model.handleDisappear(isPiPActive: false)
            case .lock: session.model.terminateForParentalLock()
            case .displacement: await session.displace()
            }
            await session.finish()
        }
    }

    // MARK: - T7, T8, T10: späte Schreiber

    @Test("T7/T8) nach dem Tipp im Abspann nimmt kein letzter Schreiber ‚gesehen‘ zurück", arguments: LastWriter.allCases)
    func noLateWriterTakesSeenBack(writer: LastWriter) async throws {
        let session = try await SegmentSession.startInCredits()
        session.model.playNextEpisodeFromCredits(try session.ticket())

        await writer.apply(to: session)
        await sessionDrain()
        #expect(try session.finishedStreamIDs() == ["ep-a"])
        #expect(try session.rowCount("ep-a") == 1)
        #expect(try session.rowCount("ep-b") == 0)
    }

    @Test("T10) Replay nach dem Ende reaktiviert und markiert danach erneut")
    func replayAfterTheEndReactivatesAndMarksAgain() async throws {
        let session = try await SegmentSession.start(answer: nil, autoplay: true, time: nil)
        await session.waitForRequests(1)
        session.engine.emit(.ended)
        await sessionWaitUntil("erstes Ende: gesehen") { (try? session.finishedStreamIDs()) == ["ep-a"] }
        await sessionWaitUntil("Countdown") { session.model.autoplayPrompt == session.entryB }

        session.engine.emit(.playing)
        await sessionWaitUntil("Replay: reaktiviert") { (try? session.finishedStreamIDs()) == [] }
        #expect(session.model.autoplayPrompt == nil)
        #expect(session.model.segmentRuntime.attempt?.didComplete == false)

        session.engine.emit(.ended)
        await sessionWaitUntil("zweites Ende: erneut gesehen") { (try? session.finishedStreamIDs()) == ["ep-a"] }
        await sessionWaitUntil("Countdown erneut") { session.model.autoplayPrompt == session.entryB }
        #expect(try session.rowCount("ep-a") == 1)
        await session.finish()
    }

    // MARK: - T11 bis T14: Zwischenfenster

    @Test("T11) nach dem Wechsel übergibt das Schließen nicht an Bild-in-Bild")
    func closingInTheSwitchWindowDoesNotHandOverToPiP() async throws {
        let session = try await SegmentSession.startInCredits()
        session.model.playNextEpisodeFromCredits(try session.ticket())

        session.model.handleDisappear(isPiPActive: true)
        #expect(session.harness.pipHolder.detachCalls == 0)
        #expect(session.engine.teardownCount == 1)
        #expect(session.harness.callbacks.presenceEndedCount == 1)
        await session.finish()
        #expect(try session.rowCount("ep-b") == 0)
        #expect(try session.finishedStreamIDs() == ["ep-a"])
    }

    @Test("T12) nach dem Wechsel friert die Verdrängung nichts für B ein und schreibt keine Zeile für B")
    func displacementInTheSwitchWindowFreezesNothingForTheNewEpisode() async throws {
        let session = try await SegmentSession.startInCredits()
        session.model.playNextEpisodeFromCredits(try session.ticket())

        await session.displace()
        #expect(session.model.displacedResume == nil)
        await session.finish()
        #expect(try session.rowCount("ep-b") == 0)
        #expect(try session.finishedStreamIDs() == ["ep-a"])
    }

    @Test("T13) gepuffertes Buffering/Playing und Ended der alten Engine lassen B unberührt")
    func bufferedEventsOfTheOldEngineLeaveTheNewEpisodeAlone() async throws {
        let session = try await SegmentSession.startInCredits()
        session.model.playNextEpisodeFromCredits(try session.ticket())
        await sessionWaitUntil("A ist als gesehen markiert") { (try? session.finishedStreamIDs()) == ["ep-a"] }

        session.engine.emit(.buffering)
        session.engine.emit(.playing)
        session.engine.playbackTime = SegmentSession.endTime
        session.engine.emit(.ended)
        await sessionDrain()
        #expect(session.model.progressTask == nil)
        #expect(await session.harness.sleeper.waitingCount(.seconds(10)) == 0)
        #expect(await session.harness.sleeper.waitingCount(.seconds(1)) == 0)
        #expect(session.model.autoplayPrompt == nil)
        #expect(session.model.skipOffer == .none)
        #expect(session.harness.callbacks.count == 0)
        #expect(try session.finishedStreamIDs() == ["ep-a"])
        #expect(try session.rowCount("ep-b") == 0)
        await session.finish()
    }

    @Test("T14) ein spätes Failed der alten Engine setzt die Phase nicht auf Fehler")
    func lateFailureOfTheOldEngineDoesNotFailThePhase() async throws {
        let session = try await SegmentSession.startInCredits()
        session.model.playNextEpisodeFromCredits(try session.ticket())

        session.engine.emit(.failed(.loadFailed("spät")))
        await session.run.value
        #expect(!isFailed(session.model.phase))
        #expect(session.model.currentItem.streamID == "ep-b")
        #expect(try session.rowCount("ep-b") == 0)
    }
}
