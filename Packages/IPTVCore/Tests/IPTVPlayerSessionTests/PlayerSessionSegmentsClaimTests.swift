import Foundation
import Testing
import IPTVDownloads
import IPTVModels
import IPTVPlayback
import IPTVSync
@testable import IPTVPlayerSession

/// B-907 PR 3: Freigabe und Schreibbesitz sind getrennt. Ein Start wirkt nur unter seiner
/// Bindung, der Schreibbesitz der Engine überdauert die Bindung, der Fortsetzpunkt hängt nicht am Schreiber, und
/// eine abgeschlossene Folge startet nach der Abdeckung keine Arbeit mehr.
@MainActor
@Suite("PlayerSessionModel – Versuchsbindung: Start, Schreibbesitz, Fortsetzpunkt")
struct PlayerSessionSegmentsClaimTests {
    /// Entwerter, die einen wartenden Start treffen (R1).
    enum StartInvalidator: String, CaseIterable, CustomTestStringConvertible, Sendable {
        case lock, switchEpisode, retry

        var testDescription: String { rawValue }

        @MainActor
        func apply(to session: SegmentSession) {
            switch self {
            case .lock: session.model.terminateForParentalLock()
            case .switchEpisode: session.model.switchEpisode(to: session.episodeB)
            case .retry: session.model.retryPlayback()
            }
        }
    }

    /// Späte Schreiber nach dem natürlichen Ende, wenn die Bindung schon weg ist (R2).
    enum LateWriter: String, CaseIterable, CustomTestStringConvertible, Sendable {
        case closeAfterStreamEnd, lockAfterStreamEnd, displacementAfterRetry

        var testDescription: String { rawValue }
    }

    // MARK: - R1: ein entwerteter Start übernimmt nichts

    @Test("R1) ein Start, der beim Erwerb der Sperre wartet, lädt nach der Entwertung nichts und gibt die Sperre frei", arguments: StartInvalidator.allCases)
    func aStartWaitingForTheHoldLoadsNothingAfterInvalidation(invalidator: StartInvalidator) async throws {
        // A spielt ohne Sperre; der neue Versuch erwirbt eine und wartet dabei.
        let session = try await SegmentSession.start(answer: nil, holderGrants: false)
        await sessionWaitUntil("A spielt") { session.model.didBeginPlayback }
        let holder = session.harness.sourceHolder
        await holder.setGrants(true)
        let gate = SessionTestSignal()
        await holder.setNextBeginGate(gate)
        let model = session.model
        let second = Task { @MainActor in await model.resolveAndLoad(isAutoplayEnabled: false) }
        await sessionWaitUntil("neuer Start wartet an der Sperre") { await holder.beginCalls.count == 2 }

        invalidator.apply(to: session)
        await gate.open()
        await second.value
        await sessionDrain()

        #expect(session.harness.factory.engines.count == 1)
        #expect(model.engine == nil)
        if case .playing = model.phase { Issue.record("Der verworfene Start hat die Phase auf .playing gesetzt") }
        #expect(!isFailed(model.phase))
        #expect(model.progressTask == nil)
        #expect(await holder.endCalls.count == 1)
        #expect(await session.provider.calls.count == 1)
        await session.run.value
    }

    // MARK: - R2: der Schreibbesitz überdauert die Bindung

    @Test("R2) nach dem natürlichen Ende nimmt kein später Schreiber ohne Bindung ‚gesehen‘ zurück", arguments: LateWriter.allCases)
    func noLateWriterWithoutBindingTakesSeenBack(writer: LateWriter) async throws {
        let session = try await SegmentSession.start(answer: nil, time: nil)
        await sessionWaitUntil("A spielt") { session.model.didBeginPlayback }
        session.engine.emit(.ended)
        await sessionWaitUntil("A ist gesehen") { (try? session.finishedStreamIDs()) == ["ep-a"] }

        switch writer {
        case .closeAfterStreamEnd, .lockAfterStreamEnd:
            session.engine.finishStateStream()
            await session.run.value
            #expect(session.model.segmentRuntime.attempt == nil)
            session.engine.playbackTime = PlaybackTime(position: 600, duration: 2_700)
            if writer == .closeAfterStreamEnd {
                session.model.handleDisappear(isPiPActive: false)
            } else {
                session.model.terminateForParentalLock()
            }
        case .displacementAfterRetry:
            session.model.retryPlayback()
            #expect(session.model.segmentRuntime.attempt == nil)
            session.engine.playbackTime = PlaybackTime(position: 600, duration: 2_700)
            await session.displace()
            await session.finish()
        }
        await sessionDrain()
        #expect(try session.finishedStreamIDs() == ["ep-a"])
        #expect(try session.rowCount("ep-a") == 1)
        #expect(session.model.segmentRuntime.progressClaim == nil)
    }

    // MARK: - R3: der Fortsetzpunkt hängt nicht am Schreiber

    @Test("R3) ‚Hier weiterschauen‘ setzt eine gebundene Folge an der eingefrorenen Position fort")
    func resumeHereContinuesABoundEpisodeAtTheFrozenPosition() async throws {
        let session = try await SegmentSession.start(answer: nil, time: PlaybackTime(position: 600, duration: 2_700))
        await sessionWaitUntil("A spielt") { session.model.didBeginPlayback }

        await session.displace()
        let frozen = try #require(session.model.displacedResume)
        #expect(frozen.streamID == "ep-a")
        #expect(frozen.position == 600)

        session.model.resumeHereAfterDisplacement()
        let (second, next) = await session.rebuildAfterSwitch(
            playing: PlaybackTime(position: 0, duration: 2_700), autoplay: false
        )
        await sessionWaitUntil("Sprung an die eingefrorene Position") { next.seekCalls == [600] }
        next.finishStateStream()
        await second.value
        await session.run.value
    }

    @Test("R3) eine schon gesehene gebundene Folge friert ausdrücklich keinen Fortsetzpunkt ein")
    func aSeenBoundEpisodeFreezesNoResumePoint() async throws {
        let session = try await SegmentSession.start(answer: nil, time: SegmentSession.endTime)
        await sessionWaitUntil("A spielt") { session.model.didBeginPlayback }
        session.engine.emit(.ended)
        await sessionWaitUntil("A ist gesehen") { (try? session.finishedStreamIDs()) == ["ep-a"] }

        await session.displace()
        let frozen = try #require(session.model.displacedResume)
        #expect(frozen.streamID == "ep-a")
        #expect(frozen.position == nil)
        await session.finish()
        #expect(try session.finishedStreamIDs() == ["ep-a"])
    }

    // MARK: - R4: abgeschlossen heißt keine neue Arbeit nach der Abdeckung

    @Test("R4) Abbrechen, Abdeckung, Ende unter der Abdeckung: nach der Freigabe bleibt der Knopf, kein neuer Abruf")
    func theEndUnderTheCoverKeepsTheButtonAndStartsNoFetch() async throws {
        let session = try await SegmentSession.startInCredits()
        session.model.cancelCreditsCountdown(try session.ticket())

        session.model.applyParentalCover(true)
        session.engine.playbackTime = SegmentSession.endTime
        session.engine.emit(.ended)
        await sessionWaitUntil("Ende verarbeitet") { session.model.segmentRuntime.attempt?.showsEndButton == true }
        #expect(session.model.skipOffer == .none)

        session.model.applyParentalCover(false)
        #expect(session.model.skipOffer == SegmentSession.buttonOffer)
        await sessionDrain()
        #expect(await session.provider.calls.count == 1)
        #expect(session.model.segmentRuntime.attempt?.work == nil)
        #expect(session.model.skipOffer == SegmentSession.buttonOffer)
        await session.finish()
    }

    // MARK: - R5 (R6 ersetzt T1 in `PlayerSessionBoundStartTests`)

    @Test("R5) ein verworfener Start bittet nach der Auskunft kein anderes Gerät zu weichen und sperrt nichts")
    func aDiscardedStartNeverAsksAnotherDeviceToYield() async throws {
        let session = try await SegmentSession.start(answer: nil, holderGrants: false)
        await sessionWaitUntil("A spielt") { session.model.didBeginPlayback }
        let holder = session.harness.sourceHolder
        await holder.setGrants(true)
        await holder.setAssessment(PlaybackStartAssessment(
            limit: .single(account: "konto"), ownHoldCount: 0, transfer: nil,
            foreign: .init(kind: .download, deviceName: "iPad")
        ))
        let gate = SessionTestSignal()
        await holder.holdNextAssessment(at: gate)
        let model = session.model
        let second = Task { @MainActor in await model.resolveAndLoad(isAutoplayEnabled: false) }
        await sessionWaitUntil("neuer Start wartet auf die Auskunft") { await holder.assessCalls == 2 }

        model.retryPlayback()
        await gate.open()
        await second.value
        await sessionDrain()

        #expect(await holder.yieldCalls.isEmpty)
        #expect(await holder.beginCalls.count == 1)
        #expect(model.foreignStartRequest == nil)
        #expect(session.harness.factory.engines.count == 1)
        await session.run.value
    }
}
