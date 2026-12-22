import Foundation
import Testing
import IPTVModels
import IPTVPlayback
import IPTVSync
@testable import IPTVPlayerSession

/// B-907 PR 5a (R1, R2, G1; Grenzliste 1 bis 5): Nur der erste tatsächlich gestartete Abruf eines Versuchs trägt eine
/// Referenz (die Netzberechtigung). Jede Wiederaufnahme liest nur den Speicher.
@MainActor
@Suite("PlayerSessionModel – Abschnittsmarken: eine Referenz je Versuch")
struct PlayerSessionSegmentsReferenceTests {
    private let reference = EpisodeSegmentReference(imdbID: SegmentSession.seriesIMDbID, season: 1, episode: 1)

    // MARK: - R1: nur der Erststart

    @Test("R1) nur der erste Start eines Versuchs trägt eine Referenz")
    func onlyTheFirstStartOfAnAttemptCarriesAReference() async throws {
        let session = try await SegmentSession.start(answer: SegmentSession.intro, gated: true)
        await session.waitForRequests(1)
        session.model.applyParentalCover(true)
        let gate = try #require(session.gate)
        await gate.open()
        await sessionWaitUntil("erste Antwort ist da") { await session.provider.permitValidAtResponse.count == 1 }
        await sessionDrain()

        session.model.applyParentalCover(false)
        await session.waitForRequests(2)
        let calls = await session.provider.calls
        #expect(calls[0].request.reference == reference)
        #expect(calls[1].request.reference == nil, "die Wiederaufnahme liest nur den Speicher")
        #expect(session.model.segmentRuntime.attempt?.referenceSpent == true)
        await session.waitForOffer(.skip(kind: .intro, target: 70))
        await session.finish()
    }

    @Test("R1) Wiederaufnahme nach der Abdeckung liest nur den Speicher, auch nach abgeschlossenem Abruf")
    func resumeAfterCoverReadsOnlyTheStore() async throws {
        let session = try await SegmentSession.start(answer: SegmentSession.intro)
        await session.waitForOffer(.skip(kind: .intro, target: 70))

        session.model.applyParentalCover(true)
        #expect(session.model.skipOffer == .none)
        session.model.applyParentalCover(false)
        await session.waitForRequests(2)
        let calls = await session.provider.calls
        #expect(calls[0].request.reference == reference)
        #expect(calls[1].request.reference == nil)
        await session.waitForOffer(.skip(kind: .intro, target: 70))
        await session.finish()
    }

    @Test("R1) ein unter Abdeckung aufgeschobener Erststart behält seine Referenz")
    func aStartDeferredUnderCoverKeepsItsReference() async throws {
        let session = try await SegmentSession.start(answer: SegmentSession.intro, play: false)
        session.model.applyParentalCover(true)
        session.engine.emit(.playing)
        await sessionWaitUntil("Wiedergabe begonnen") { session.model.didBeginPlayback }
        await sessionDrain()
        #expect(await session.provider.calls.isEmpty, "unter der Abdeckung geht nichts hinaus")
        #expect(session.model.segmentRuntime.attempt?.referenceSpent == false)

        session.model.applyParentalCover(false)
        await session.waitForRequests(1)
        #expect(await session.provider.calls.first?.request.reference == reference)
        #expect(session.model.segmentRuntime.attempt?.referenceSpent == true)
        await session.finish()
    }

    @Test("R1) erneutes Abspielen nach dem Ende liest nur den Speicher")
    func replayAfterTheEndReadsOnlyTheStore() async throws {
        let session = try await SegmentSession.start(answer: nil, autoplay: true, time: nil)
        await session.waitForRequests(1)
        session.engine.emit(.ended)
        await sessionWaitUntil("Countdown") { session.model.autoplayPrompt == session.entryB }

        session.engine.emit(.playing)
        await session.waitForRequests(2)
        let calls = await session.provider.calls
        #expect(calls[0].request.reference == reference)
        #expect(calls[1].request.reference == nil)
        await session.finish()
    }

    @Test("R1) die nächste Folge ist ein neuer Versuch und trägt wieder eine Referenz")
    func theNextEpisodeIsANewAttemptWithItsOwnReference() async throws {
        let session = try await SegmentSession.startInCredits()
        session.model.playNextEpisodeFromCredits(try session.ticket())
        let next = await session.rebuildAfterSwitch(playing: PlaybackTime(position: 20, duration: 2_700))
        await session.waitForRequests(2)
        let calls = await session.provider.calls
        #expect(calls[1].request.streamID == "ep-b")
        #expect(calls[1].request.reference == EpisodeSegmentReference(
            imdbID: SegmentSession.seriesIMDbID, season: 1, episode: 2
        ))
        next.engine.finishStateStream()
        await next.run.value
        await session.finish()
    }

    // MARK: - R2: der Kontext wird beim Start gelesen

    @Test("R2) die IMDb-Nummer wird beim Start der Arbeit gelesen, nicht bei der Anlage des Zugangs")
    func theContextIsReadWhenTheWorkStarts() async throws {
        var current: String?
        let session = try await SegmentSession.start(play: false, contextSource: { current })
        current = SegmentSession.seriesIMDbID
        session.engine.emit(.playing)
        await session.waitForRequests(1)
        #expect(await session.provider.calls.first?.request.reference == reference)
        await session.finish()
    }

    // MARK: - G1: Rückkehr aus Bild-in-Bild

    @Test("R1+R2) ein Erststart ohne Kontext verbraucht die Referenz; die Wiederaufnahme mit Kontext liest nur den Speicher")
    func aFirstStartWithoutContextSpendsTheReference() async throws {
        var current: String?
        let session = try await SegmentSession.start(contextSource: { current })
        await session.waitForRequests(1)
        #expect(await session.provider.calls.first?.request.reference == nil)
        // Die Nummer trifft erst nach dem Erststart ein (TMDB-Zuordnung war noch unterwegs).
        current = SegmentSession.seriesIMDbID
        session.model.applyParentalCover(true)
        session.model.applyParentalCover(false)
        await session.waitForRequests(2)
        #expect(await session.provider.calls[1].request.reference == nil)
        await session.finish()
    }

    @Test("G1) eine Rückkehr aus Bild-in-Bild trägt nie eine Referenz")
    func aPiPRestoreNeverCarriesAReference() async throws {
        let restored = try await RestoredSegmentSession.start(answer: SegmentSession.intro)
        await restored.waitForRequests(1)
        let calls = await restored.provider.calls
        #expect(calls.count == 1)
        #expect(calls[0].request.reference == nil, "trotz gesetztem Kontext nur der Speicher")
        #expect(restored.model.segmentRuntime.attempt?.referenceSpent == true)
        await restored.finish()
    }

    @Test("G1) eine Rückkehr aus Bild-in-Bild liest den Speicher und zeigt gespeicherte Marken")
    func aPiPRestoreReadsTheStoreAndShowsStoredMarks() async throws {
        let restored = try await RestoredSegmentSession.start(answer: SegmentSession.intro)
        await sessionWaitUntil("Angebot aus dem Speicher") { restored.model.skipOffer == .skip(kind: .intro, target: 70) }
        #expect(await restored.provider.calls.count == 1)
        await restored.finish()
    }

    // MARK: - Grenzliste 1: nur Serienfolgen

    @Test("Radio: keine Anfrage")
    func aRadioStationRequestsNoSegments() async throws {
        let source = makeSessionSource()
        let item = PlayableItem(
            streamID: "radio", title: "Radio", kind: .live, sourceID: source.id, isRadio: true,
            episodeNumbering: EpisodeNumbering(season: 1, episode: 1)
        )
        let provider = FakeEpisodeSegmentProvider()
        await provider.setAnswer(SegmentSession.intro)
        let harness = try SessionHarness(
            item: item, source: source,
            episodeSegments: EpisodeSegmentsAccess(provider: provider, seriesIMDbID: { SegmentSession.seriesIMDbID })
        )
        try seedSessionSource(source, in: harness.container)
        await harness.sourceHolder.setGrants(true)
        let run = Task { @MainActor in await harness.model.resolveAndLoad(isAutoplayEnabled: false) }
        await sessionWaitUntil("Engine wird gebaut") { harness.factory.engines.count == 1 && harness.model.engine != nil }
        harness.factory.engines[0].emit(.playing)
        await sessionWaitUntil("Wiedergabe begonnen") { harness.model.didBeginPlayback }
        await sessionDrain()
        #expect(await provider.calls.isEmpty)
        #expect(harness.model.skipOffer == .none)
        harness.factory.engines[0].finishStateStream()
        await run.value
    }

    @Test("zeitversetzt: keine Anfrage")
    func aTimeShiftedPlaybackRequestsNoSegments() async throws {
        let provider = FakeEpisodeSegmentProvider()
        await provider.setAnswer(SegmentSession.intro)
        let fixture = try ArchiveFixture(
            episodeSegments: EpisodeSegmentsAccess(provider: provider, seriesIMDbID: { SegmentSession.seriesIMDbID })
        )
        _ = try await fixture.startLive()
        let archive = try await fixture.startArchive()
        await sessionDrain()
        #expect(fixture.model.archivePlayback != nil)
        #expect(archive.loadCalls.count == 1)
        #expect(await provider.calls.isEmpty)
        #expect(fixture.model.skipOffer == .none)
        await fixture.finish()
    }
}
