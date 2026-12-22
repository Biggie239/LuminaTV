import Foundation
import Testing
import IPTVModels
import IPTVPlayback
import IPTVSync
@testable import IPTVPlayerSession

/// B-907 PR 3 (Plan-Nachtrag 2026-11-27): Die Folgenbindung widerruft den Abruf auf jedem Weg,
/// jeder Entwerter hinterlässt keine Bindung, und ohne Zugang gibt es nie eine.
@MainActor
@Suite("PlayerSessionModel – Versuchsbindung: Abruf, Entwerter, ohne Zugang")
struct PlayerSessionSegmentsBindingTests {
    /// Entwerter, die ein Sitzungsbefehl synchron aufruft (T5, T25).
    enum Invalidator: String, CaseIterable, CustomTestStringConvertible, Sendable {
        case close, lock, retry, switchEpisode, newAttempt, displacement

        var testDescription: String { rawValue }

        @MainActor
        func apply(to session: SegmentSession) {
            let model = session.model
            switch self {
            case .close: model.handleDisappear(isPiPActive: false)
            case .lock: model.terminateForParentalLock()
            case .retry: model.retryPlayback()
            case .switchEpisode: model.switchEpisode(to: session.episodeB)
            case .newAttempt: model.prepareForNewPlaybackAttempt()
            case .displacement:
                _ = model.commitDisplacement(PlaybackDisplacement(
                    deviceName: "iPad", foreignStartedAt: Date(timeIntervalSince1970: 2_000_000)
                ))
            }
        }
    }

    /// Wie der Versuch von selbst endet (T1 bis T3).
    enum SelfEnd: String, CaseIterable, CustomTestStringConvertible, Sendable {
        case failure, streamEnd, cancellation

        var testDescription: String { rawValue }

        @MainActor
        func apply(to session: SegmentSession) async {
            switch self {
            case .failure: session.engine.emit(.failed(.loadFailed("Test")))
            case .streamEnd: session.engine.finishStateStream()
            case .cancellation: session.run.cancel()
            }
            await session.run.value
        }
    }

    /// Die Freigabe der ersten Anfrage ist ungültig; die späte Antwort baut nichts ein.
    private func expectRevokedAndLateAnswerBuildsNothing(_ session: SegmentSession) async throws {
        #expect(!(await session.provider.calls[0].permit.isValid))
        #expect(session.model.segmentRuntime.attempt == nil)
        let gate = try #require(session.gate)
        await gate.open()
        await sessionWaitUntil("späte Antwort") { await session.provider.permitValidAtResponse.count == 1 }
        await sessionDrain()
        #expect(await session.provider.permitValidAtResponse == [false])
        #expect(session.model.skipOffer == .none)
        #expect(session.model.segmentRuntime.attempt?.work?.offerState == nil)
        await session.finish()
    }

    // MARK: - T1 bis T4: der Abruf wird widerrufen

    @Test("T1/T2/T3) Engine-Fehler, Streamende ohne .ended und Abbruch widerrufen den Abruf", arguments: SelfEnd.allCases)
    func theAttemptEndingByItselfRevokesTheFetch(end: SelfEnd) async throws {
        let session = try await SegmentSession.start(answer: SegmentSession.intro, gated: true)
        await session.waitForRequests(1)
        #expect(await session.provider.calls[0].permit.isValid)

        await end.apply(to: session)
        try await expectRevokedAndLateAnswerBuildsNothing(session)
    }

    @Test("T4) Retry räumt Angebot und Freigabe noch im selben Schritt")
    func retryClearsTheOfferAndRevokesSynchronously() async throws {
        let session = try await SegmentSession.start(answer: SegmentSession.intro)
        await session.waitForOffer(.skip(kind: .intro, target: 70))
        let permit = await session.provider.calls[0].permit

        session.model.retryPlayback()
        #expect(session.model.skipOffer == .none)
        #expect(session.model.segmentRuntime.attempt == nil)
        #expect(!permit.isValid)
        await session.finish()
    }

    // MARK: - T5: Entwertung während des ersten Bildes

    /// Das erste Bild allein sagt nicht, ob die Fortsetzposition schon gelesen ist.
    /// Die Lesesperre hält genau diesen Start bis zur Entwertung offen; `session.finish()`
    /// wartet danach deterministisch auf das Ende des gesamten Startpfads (`run.value`), ohne dass
    /// `endEpisodeAttempt(ifLive:)` die bereits abgelöste Bindung oder einen fehlerhaft angelegten Takt berührt.
    private func invalidateDuringFirstPlayback(_ invalidator: Invalidator) async throws -> SegmentSession {
        let session = try await SegmentSession.start(answer: SegmentSession.intro, play: false)
        let oldToken = try #require(session.model.segmentRuntime.attempt?.token)
        let probe = PlayerSessionBoundStartTests.ReadProbe(answer: nil)
        session.model.segmentRuntime.savedResumeReader = { _ in await probe.read() }
        session.engine.emit(.playing)
        await sessionWaitUntil("der erste Start liest die Fortsetzposition") { probe.entered == 1 }
        #expect(session.model.didBeginPlayback)
        invalidator.apply(to: session)
        #expect(session.model.segmentRuntime.attempt?.token != oldToken)
        await probe.gate.open()
        await session.finish()
        return session
    }

    @Test("T5) Entwertung während der ersten Lesung: keine Anfrage", arguments: Invalidator.allCases)
    func invalidationDuringFirstPlaybackStartsNoFetch(invalidator: Invalidator) async throws {
        let session = try await invalidateDuringFirstPlayback(invalidator)
        #expect(await session.provider.calls.isEmpty)
        #expect(session.model.skipOffer == .none)
    }

    @Test("T5b) Entwertung während der ersten Lesung: kein Fortschrittstakt für die alte Engine", arguments: Invalidator.allCases)
    func invalidationDuringFirstPlaybackStartsNoProgressTask(invalidator: Invalidator) async throws {
        let session = try await invalidateDuringFirstPlayback(invalidator)
        #expect(session.model.progressTask == nil)
        #expect(session.model.progressRelease == nil)
        #expect(!(await session.harness.sleeper.calls.contains(.seconds(10))))
    }

    // MARK: - T25 bis T27: Entwerter und Aufräumen

    @Test("T25) jeder Entwerter hinterlässt keine Bindung und widerruft die Freigabe", arguments: Invalidator.allCases)
    func everyInvalidatorLeavesNoBinding(invalidator: Invalidator) async throws {
        let session = try await SegmentSession.start(answer: SegmentSession.intro, gated: true)
        await session.waitForRequests(1)
        let before = try #require(session.model.segmentRuntime.attempt?.token)
        #expect(await session.provider.calls[0].permit.isValid)

        invalidator.apply(to: session)
        // „Neuer Versuch“ legt sofort eine neue Bindung an; die alte ist weg und nicht mehr lebendig.
        if invalidator == .newAttempt {
            #expect(session.model.segmentRuntime.attempt?.token != before)
            #expect(!session.model.isLive(before))
        } else {
            #expect(session.model.segmentRuntime.attempt == nil)
        }
        #expect(!(await session.provider.calls[0].permit.isValid))
        #expect(session.model.skipOffer == .none)

        let gate = try #require(session.gate)
        await gate.open()
        await session.finish()
    }

    @Test("T25) die selbst endenden Versuche hinterlassen keine Bindung", arguments: SelfEnd.allCases)
    func everySelfEndLeavesNoBinding(end: SelfEnd) async throws {
        let session = try await SegmentSession.start(answer: SegmentSession.intro, gated: true)
        await session.waitForRequests(1)
        await end.apply(to: session)
        #expect(session.model.segmentRuntime.attempt == nil)
        #expect(!(await session.provider.calls[0].permit.isValid))
        let gate = try #require(session.gate)
        await gate.open()
        await session.finish()
    }

    @Test("T26) die PiP-Übergabe widerruft die Freigabe und übergibt trotzdem einmal")
    func pipHandoffRevokesThePermitButStillHandsOver() async throws {
        let session = try await SegmentSession.start(answer: SegmentSession.intro, gated: true)
        await session.waitForRequests(1)

        session.model.handleDisappear(isPiPActive: true)
        #expect(!(await session.provider.calls[0].permit.isValid))
        #expect(session.model.segmentRuntime.attempt == nil)
        #expect(session.harness.pipHolder.detachCalls == 1)
        #expect(session.engine.teardownCount == 0)

        let gate = try #require(session.gate)
        await gate.open()
        await session.finish()
    }

    @Test("T27) das Ende von Lauf 1 widerruft die Freigabe von Lauf 2 nicht")
    func theEndOfRunOneKeepsThePermitOfRunTwo() async throws {
        let session = try await SegmentSession.start(answer: SegmentSession.intro)
        await session.waitForOffer(.skip(kind: .intro, target: 70))

        let (second, engineTwo) = await session.rebuildAfterSwitch(
            playing: PlaybackTime(position: 20, duration: 2_700)
        )
        await session.waitForRequests(2)
        // Lauf 1 endet jetzt (die alte Engine ist abgebaut) — nach der Anlage der neuen Bindung.
        await session.run.value
        await sessionDrain()
        let calls = await session.provider.calls
        #expect(!calls[0].permit.isValid)
        #expect(calls[1].permit.isValid)
        #expect(session.model.segmentRuntime.attempt != nil)
        await session.waitForOffer(.skip(kind: .intro, target: 70))

        engineTwo.finishStateStream()
        await second.value
    }

    // T23 und T24 (ohne Zugang wie die Basis) entfielen mit B-931; die umgekehrten Fälle stehen in
    // `PlayerSessionUnboundSeriesBindingTests`.
}
