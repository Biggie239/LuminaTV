import Foundation
import Testing
import IPTVModels
import IPTVPlayback
import IPTVSync
@testable import IPTVPlayerSession

/// B-907 PR 3 (Plan 3.6, 11 A2): Anfrage, Angebot, Takt, Abdeckung und Abbau der Abschnittsmarken.
@MainActor
@Suite("PlayerSessionModel – Abschnittsmarken: Abruf und Angebot")
struct PlayerSessionSegmentsTests {
    // MARK: - a) bis c) Zugang, Art, Zeitpunkt

    /// B-931: Ohne Zugang ist die Folge gebunden, aber ohne Abschnittsarbeit.
    @Test("a) ohne Zugang: kein Angebot, kein Takt, Autoplay wie bisher")
    func withoutAccessNothingChangesAndAutoplayIsUnchanged() async throws {
        let session = try await SegmentSession.start(withAccess: false, autoplay: true, time: nil)
        await sessionDrain()
        #expect(session.model.skipOffer == .none)
        #expect(session.model.segmentRuntime.attempt?.work == nil)
        #expect(await session.provider.calls.isEmpty)
        #expect(!(await session.harness.sleeper.calls.contains(.seconds(1))))

        session.engine.emit(.ended)
        await sessionWaitUntil("Autoplay-Countdown wie bisher") { session.model.autoplayPrompt == session.entryB }
        #expect(session.model.skipOffer == .none)
        await session.finish()
    }

    @Test("b) nur Serienfolgen: Film und Live stellen keine Anfrage", arguments: [ChannelKind.vod, .live])
    func onlySeriesEpisodesRequestSegments(kind: ChannelKind) async throws {
        let session = try await SegmentSession.start(kind: kind, answer: SegmentSession.intro)
        await sessionWaitUntil("Wiedergabe begonnen") { session.model.didBeginPlayback }
        await sessionDrain()
        #expect(await session.provider.calls.isEmpty)
        #expect(session.model.skipOffer == .none)
        await session.finish()
    }

    @Test("c) die Anfrage kommt erst beim ersten Playing und trägt die Referenz")
    func requestComesAtFirstPlayingWithReference() async throws {
        let session = try await SegmentSession.start(answer: SegmentSession.intro, play: false)
        await sessionDrain()
        #expect(await session.provider.calls.isEmpty)

        session.engine.emit(.playing)
        await session.waitForRequests(1)
        let call = try #require(await session.provider.calls.first)
        #expect(call.request.sourceID == session.harness.sourceID)
        #expect(call.request.streamID == "ep-a")
        #expect(call.request.reference == EpisodeSegmentReference(
            imdbID: SegmentSession.seriesIMDbID, season: 1, episode: 1
        ))
        #expect(call.permit.isValid)
        await session.finish()
    }

    @Test("c) ohne Serien-IMDb-Nummer oder ohne Zählung ist die Referenz nil")
    func referenceIsNilWithoutIMDbIDOrNumbering() async throws {
        let withoutID = try await SegmentSession.start(seriesIMDbID: nil)
        await withoutID.waitForRequests(1)
        #expect(await withoutID.provider.calls.first?.request.reference == nil)
        await withoutID.finish()

        let withoutNumbering = try await SegmentSession.start(numbered: false)
        await withoutNumbering.waitForRequests(1)
        #expect(await withoutNumbering.provider.calls.first?.request.reference == nil)
        await withoutNumbering.finish()
    }

    // MARK: - d) und e) Angebot, Sprung, Takt

    @Test("d) Angebot nach Einbau und Sprung ohne erneutes Angebot, solange die Landung aussteht")
    func offerAndSkipDoNotReofferWhileLandingIsPending() async throws {
        let session = try await SegmentSession.start(answer: SegmentSession.intro)
        await session.waitForOffer(.skip(kind: .intro, target: 70))

        let ticket = try session.ticket()
        session.engine.isAwaitingSeekLanding = true
        session.model.skipCurrentSegment(ticket)
        #expect(session.engine.seekCalls == [70])
        #expect(session.model.skipOffer == .none)

        // Die Engine meldet das Ziel, ist aber noch nicht dort: auch ein Takt bietet nichts neu an.
        session.engine.playbackTime = PlaybackTime(position: 70, duration: 2_700)
        await session.tick()
        #expect(session.model.skipOffer == .none)
        #expect(session.engine.seekCalls == [70])
        await session.finish()
    }

    @Test("e) der Takt folgt der Position: kein Angebot, Angebot, kein Angebot")
    func tickFollowsThePosition() async throws {
        let session = try await SegmentSession.start(
            answer: SegmentSession.intro, time: PlaybackTime(position: 5, duration: 2_700)
        )
        await session.waitForRequests(1)
        await sessionWaitUntil("Takt läuft") { await session.harness.sleeper.waitingCount(.seconds(1)) == 1 }
        #expect(session.model.skipOffer == .none)

        session.engine.playbackTime = PlaybackTime(position: 20, duration: 2_700)
        await session.tick()
        #expect(session.model.skipOffer == .skip(kind: .intro, target: 70))

        session.engine.playbackTime = PlaybackTime(position: 75, duration: 2_700)
        await session.tick()
        #expect(session.model.skipOffer == .none)
        await session.finish()
    }

    // MARK: - f) und g) Jugendschutz-Abdeckung (A2)

    @Test("f) Abdeckung während des Abrufs: Freigabe widerrufen, nichts eingebaut, danach neue Anfrage")
    func coverDuringFetchRevokesThePermitAndRestartsAfterwards() async throws {
        let session = try await SegmentSession.start(answer: SegmentSession.intro, gated: true)
        await session.waitForRequests(1)
        session.model.applyParentalCover(true)
        let gate = try #require(session.gate)
        await gate.open()
        await sessionWaitUntil("erste Antwort ist da") { await session.provider.permitValidAtResponse.count == 1 }
        await sessionDrain()
        #expect(await session.provider.permitValidAtResponse == [false])
        #expect(session.model.skipOffer == .none)
        #expect(session.model.segmentRuntime.attempt?.work?.offerState == nil)
        #expect(await session.provider.calls.count == 1)

        session.model.applyParentalCover(false)
        await session.waitForRequests(2)
        let calls = await session.provider.calls
        #expect(!calls[0].permit.isValid)
        #expect(calls[1].permit.isValid)
        await session.waitForOffer(.skip(kind: .intro, target: 70))
        #expect(await session.provider.permitValidAtResponse == [false, true])
        await session.finish()
    }

    @Test("g) Abdeckung bei sichtbarem Angebot räumt es, Überspringen springt nicht")
    func coverClearsAVisibleOfferAndSkipDoesNothing() async throws {
        let session = try await SegmentSession.start(answer: SegmentSession.intro)
        await session.waitForOffer(.skip(kind: .intro, target: 70))

        let ticket = try session.ticket()
        session.model.applyParentalCover(true)
        #expect(session.model.skipOffer == .none)
        session.model.skipCurrentSegment(ticket)
        #expect(session.engine.seekCalls.isEmpty)
        #expect(!(await session.provider.calls[0].permit.isValid))

        session.model.applyParentalCover(false)
        await session.waitForRequests(2)
        await session.waitForOffer(.skip(kind: .intro, target: 70))
        await session.finish()
    }

    // MARK: - h) bis i) Entwerter

    @Test("h) ein neuer Versuch widerruft den laufenden Abruf, die späte Antwort baut nichts ein")
    func newAttemptRevokesTheRunningFetch() async throws {
        let session = try await SegmentSession.start(answer: SegmentSession.intro, gated: true)
        await session.waitForRequests(1)

        let secondRun = Task { @MainActor in
            await session.model.resolveAndLoad(isAutoplayEnabled: false)
        }
        await sessionWaitUntil("zweite Engine") { session.harness.factory.engines.count == 2 }
        #expect(!(await session.provider.calls[0].permit.isValid))

        let gate = try #require(session.gate)
        await gate.open()
        await sessionWaitUntil("späte Antwort") { await session.provider.permitValidAtResponse.count == 1 }
        await sessionDrain()
        #expect(await session.provider.permitValidAtResponse == [false])
        #expect(session.model.skipOffer == .none)
        #expect(session.model.segmentRuntime.attempt?.work?.offerState == nil)

        session.harness.factory.engines[1].finishStateStream()
        await secondRun.value
        await session.run.value
    }

    @Test("i) die Sperre räumt das Angebot und widerruft")
    func parentalLockClearsTheOfferAndRevokes() async throws {
        let session = try await SegmentSession.start(answer: SegmentSession.intro)
        await session.waitForOffer(.skip(kind: .intro, target: 70))
        session.model.terminateForParentalLock()
        #expect(session.model.skipOffer == .none)
        #expect(session.model.segmentRuntime.attempt?.work?.offerState == nil)
        #expect(!(await session.provider.calls[0].permit.isValid))
        await session.finish()
    }

    @Test("i) das Verschwinden des Players räumt das Angebot und widerruft")
    func disappearClearsTheOfferAndRevokes() async throws {
        let session = try await SegmentSession.start(answer: SegmentSession.intro)
        await session.waitForOffer(.skip(kind: .intro, target: 70))
        session.model.handleDisappear(isPiPActive: false)
        #expect(session.model.skipOffer == .none)
        #expect(session.model.segmentRuntime.attempt?.work?.offerState == nil)
        #expect(!(await session.provider.calls[0].permit.isValid))
        await session.finish()
    }

    // MARK: - n) Verdrängung

    @Test("n) die Verdrängung räumt das Angebot und widerruft")
    func displacementClearsTheOfferAndRevokes() async throws {
        let session = try await SegmentSession.start(answer: SegmentSession.intro)
        await session.waitForOffer(.skip(kind: .intro, target: 70))
        let ticket = try session.ticket()
        await sessionWaitUntil("Verdrängung abonniert") {
            await session.harness.sourceHolder.displacementSubscriptions.count == 1
        }
        await session.harness.sourceHolder.sendDisplacement(PlaybackDisplacement(
            deviceName: "iPad", foreignStartedAt: Date(timeIntervalSince1970: 2_000_000)
        ))
        await sessionWaitUntil("Phase wechselt auf verdrängt") {
            if case .displaced = session.model.phase { return true }
            return false
        }
        #expect(session.model.skipOffer == .none)
        #expect(session.model.segmentRuntime.attempt?.work?.offerState == nil)
        #expect(!(await session.provider.calls[0].permit.isValid))
        session.model.skipCurrentSegment(ticket)
        #expect(session.engine.seekCalls.isEmpty)
        await session.run.value
    }
}
