import Foundation
import SwiftData
import Testing
import IPTVModels
import IPTVPlayback
import IPTVSync
@testable import IPTVPlayerSession

/// Test-Anbieter der Abschnittsmarken (B-907 PR 3). Zeichnet jede Anfrage samt Freigabe auf, antwortet mit
/// einstellbaren Marken, lässt sich über ein Tor anhalten und liefert die **übergebene** Freigabe zurück —
/// ein Widerruf wirkt damit über `EpisodeSegmentDelivery.apply` wie im Produktionsdienst.
actor FakeEpisodeSegmentProvider: EpisodeSegmentProviding {
    struct Call {
        let request: EpisodeSegmentRequest
        let permit: EpisodeSegmentFetchPermit
    }

    private(set) var calls: [Call] = []
    /// Je Antwort: War die Freigabe zum Antwortzeitpunkt (nach dem Tor) noch gültig?
    private(set) var permitValidAtResponse: [Bool] = []
    private var answer: EpisodeSegments?
    /// Antworten je Folge (R9-7): Sie gehen der allgemeinen Antwort vor, damit zwei Folgen unterscheidbar sind.
    private var answersByStream: [String: EpisodeSegments] = [:]
    private var gate: SessionTestSignal?

    func setAnswer(_ answer: EpisodeSegments?) { self.answer = answer }

    func setAnswer(_ answer: EpisodeSegments, forStream streamID: String) { answersByStream[streamID] = answer }

    func setGate(_ gate: SessionTestSignal?) { self.gate = gate }

    func segments(for request: EpisodeSegmentRequest, permit: EpisodeSegmentFetchPermit) async -> EpisodeSegmentDelivery {
        calls.append(Call(request: request, permit: permit))
        if let gate { await gate.wait() }
        permitValidAtResponse.append(permit.isValid)
        let quiesce = ActivityQuiesce.current
        return EpisodeSegmentDelivery(segments: answersByStream[request.streamID] ?? answer, permit: permit, quiesce: quiesce, epoch: quiesce.epoch)
    }
}

/// Eine laufende Serienfolge A (mit Folge B in der Autoplay-Queue) samt Test-Anbieter (B-907 PR 3).
@MainActor
struct SegmentSession {
    static let seriesIMDbID = "tt1234567"
    static let intro = EpisodeSegments(intro: SkipSegment(kind: .intro, start: 10, end: 70))
    static let outro = EpisodeSegments(outro: SkipSegment(kind: .outro, start: 2500, end: 2700))
    /// Im Abspann (Folge von 2700 s) und am Ende.
    static let creditsTime = PlaybackTime(position: 2_550, duration: 2_700)
    static let endTime = PlaybackTime(position: 2_700, duration: 2_700)
    static let countdownOffer = SkipOffer.nextEpisode(countdown: true, postCreditsScene: false)
    static let buttonOffer = SkipOffer.nextEpisode(countdown: false, postCreditsScene: false)

    let harness: SessionHarness
    let engine: FakePlaybackEngine
    let provider: FakeEpisodeSegmentProvider
    let gate: SessionTestSignal?
    let run: Task<Void, Never>
    let episodeA: PlayableItem
    let episodeB: PlayableItem
    let episodeC: PlayableItem
    let entryB: EpisodeAutoplayQueue.Entry
    let entryC: EpisodeAutoplayQueue.Entry

    var model: PlayerSessionModel { harness.model }

    /// Baut die Sitzung, wartet auf die Engine und lässt sie (Vorgabe) `.playing` melden.
    /// `time`: die Engine-Zeit, **bevor** `.playing` kommt (Folge von 2700 s).
    static func start(
        kind: ChannelKind = .series,
        seriesIMDbID: String? = SegmentSession.seriesIMDbID,
        numbered: Bool = true,
        withAccess: Bool = true,
        answer: EpisodeSegments? = nil,
        gated: Bool = false,
        autoplay: Bool = false,
        time: PlaybackTime? = PlaybackTime(position: 20, duration: 2_700),
        play: Bool = true,
        threeEpisodes: Bool = false,
        lastEpisodeOnly: Bool = false,
        holderGrants: Bool = true,
        contextSource: (@MainActor () -> String?)? = nil
    ) async throws -> SegmentSession {
        let source = makeSessionSource()
        let episodeA = sessionItem(
            streamID: "ep-a", title: "Serie – Folge 1", kind: kind, sourceID: source.id,
            episodeNumbering: numbered ? EpisodeNumbering(season: 1, episode: 1) : nil
        )
        let episodeB = sessionItem(
            streamID: "ep-b", title: "Serie – Folge 2", kind: kind, sourceID: source.id,
            episodeNumbering: numbered ? EpisodeNumbering(season: 1, episode: 2) : nil
        )
        let episodeC = sessionItem(
            streamID: "ep-c", title: "Serie – Folge 3", kind: kind, sourceID: source.id,
            episodeNumbering: numbered ? EpisodeNumbering(season: 1, episode: 3) : nil
        )
        let entryA = EpisodeAutoplayQueue.Entry(
            item: episodeA, seasonNumber: 1, episodeNumber: 1, displayLabel: "S01 E01 · Folge 1"
        )
        let entryB = EpisodeAutoplayQueue.Entry(
            item: episodeB, seasonNumber: 1, episodeNumber: 2, displayLabel: "S01 E02 · Folge 2"
        )
        let entryC = EpisodeAutoplayQueue.Entry(
            item: episodeC, seasonNumber: 1, episodeNumber: 3, displayLabel: "S01 E03 · Folge 3"
        )
        let provider = FakeEpisodeSegmentProvider()
        await provider.setAnswer(answer)
        let gate: SessionTestSignal? = gated ? SessionTestSignal() : nil
        await provider.setGate(gate)
        let harness = try SessionHarness(
            item: episodeA,
            source: source,
            autoplayQueue: EpisodeAutoplayQueue(
                entries: lastEpisodeOnly ? [entryA] : threeEpisodes ? [entryA, entryB, entryC] : [entryA, entryB]
            ),
            episodeSegments: withAccess ? access(provider, seriesIMDbID, contextSource) : nil
        )
        try seedSessionSource(source, in: harness.container)
        await harness.sourceHolder.setGrants(holderGrants)
        let run = Task { @MainActor in
            await harness.model.resolveAndLoad(isAutoplayEnabled: autoplay)
        }
        await sessionWaitUntil("Engine wird gebaut") {
            harness.factory.engines.count == 1 && harness.model.engine != nil
        }
        let engine = try #require(harness.factory.engines.first)
        engine.playbackTime = time
        if play { engine.emit(.playing) }
        return SegmentSession(
            harness: harness, engine: engine, provider: provider, gate: gate, run: run,
            episodeA: episodeA, episodeB: episodeB, episodeC: episodeC, entryB: entryB, entryC: entryC
        )
    }

    private static func access(
        _ provider: FakeEpisodeSegmentProvider, _ imdbID: String?, _ source: (@MainActor () -> String?)?
    ) -> EpisodeSegmentsAccess {
        EpisodeSegmentsAccess(provider: provider, seriesIMDbID: source ?? { imdbID })
    }

    func waitForRequests(_ count: Int) async {
        await sessionWaitUntil("\(count) Anfrage(n) beim Anbieter") { await provider.calls.count == count }
    }

    func waitForOffer(_ expected: SkipOffer) async {
        await sessionWaitUntil("Angebot \(expected)") { model.skipOffer == expected }
    }

    /// Ein Takt der Abschnittsmarken: wartet auf den 1-s-Schläfer, weckt ihn und lässt die Auswertung laufen.
    func tick() async {
        await sessionWaitUntil("Takt schläft") { await harness.sleeper.waitingCount(.seconds(1)) == 1 }
        let before = await harness.sleeper.resumedCalls.filter { $0 == .seconds(1) }.count
        await harness.sleeper.wake(.seconds(1))
        await sessionWaitUntil("Takt lief") {
            await harness.sleeper.resumedCalls.filter { $0 == .seconds(1) }.count == before + 1
        }
        await sessionDrain(yields: 300)
    }

    /// Folge A im Abspann bei 2550/2700 mit Autoplay; wartet auf die Zählung.
    static func startInCredits(threeEpisodes: Bool = false) async throws -> SegmentSession {
        let session = try await start(
            answer: outro, autoplay: true, time: creditsTime, threeEpisodes: threeEpisodes
        )
        await session.waitForOffer(countdownOffer)
        return session
    }

    /// Die Oberfläche baut nach dem Wechsel den Versuch der neuen Folge (`.task(id:)`); die neue Engine spielt bei
    /// `time`. Die alte Engine wird dabei abgebaut.
    func rebuildAfterSwitch(
        playing time: PlaybackTime, autoplay: Bool = true
    ) async -> (run: Task<Void, Never>, engine: FakePlaybackEngine) {
        let expected = harness.factory.engines.count + 1
        let model = model
        let run = Task { @MainActor in await model.resolveAndLoad(isAutoplayEnabled: autoplay) }
        await sessionWaitUntil("neue Engine") { harness.factory.engines.count == expected && model.engine != nil }
        let next = harness.factory.engines[expected - 1]
        next.playbackTime = time
        next.emit(.playing)
        return (run, next)
    }

    /// Ein anderes Gerät verdrängt die Wiedergabe; wartet, bis die Phase `.displaced` ist.
    func displace() async {
        await sessionWaitUntil("Verdrängung abonniert") {
            await harness.sourceHolder.displacementSubscriptions.count == 1
        }
        await harness.sourceHolder.sendDisplacement(PlaybackDisplacement(
            deviceName: "iPad", foreignStartedAt: Date(timeIntervalSince1970: 2_000_000)
        ))
        await sessionWaitUntil("Phase wechselt auf verdrängt") {
            if case .displaced = model.phase { return true }
            return false
        }
    }

    /// Das Ticket des gerade sichtbaren Angebots (Aktionen der Oberfläche brauchen es).
    func ticket() throws -> SkipOfferTicket {
        try #require(model.presentedSkipOffer?.ticket)
    }

    func finishedStreamIDs() throws -> [String] {
        let rows = try ModelContext(harness.container).fetch(FetchDescriptor<WatchProgress>())
        return rows.filter(\.finished).map(\.streamID).sorted()
    }

    func rowCount(_ streamID: String) throws -> Int {
        try ModelContext(harness.container).fetch(FetchDescriptor<WatchProgress>())
            .filter { $0.streamID == streamID }.count
    }

    func finish() async {
        engine.finishStateStream()
        await run.value
        // Die Sitzung wartet nie auf das Buch: Wer danach die Datenbank prüft, wartet selbst.
        await model.segmentRuntime.progressChain.flush()
    }
}

/// Eine Serienfolge, die als Rückkehr aus Bild-in-Bild übernommen wird (B-907 PR 5a, G1): Die Engine läuft schon,
/// es gibt kein erstes `.playing` des Versuchs.
@MainActor
struct RestoredSegmentSession {
    let harness: SessionHarness
    let engine: FakePlaybackEngine
    let provider: FakeEpisodeSegmentProvider
    let run: Task<Void, Never>

    var model: PlayerSessionModel { harness.model }

    static func start(answer: EpisodeSegments?) async throws -> RestoredSegmentSession {
        let source = makeSessionSource()
        let item = sessionItem(
            streamID: "ep-a", title: "Serie – Folge 1", kind: .series, sourceID: source.id,
            episodeNumbering: EpisodeNumbering(season: 1, episode: 1)
        )
        let provider = FakeEpisodeSegmentProvider()
        await provider.setAnswer(answer)
        let engine = FakePlaybackEngine(
            kind: .vlc, allowsPiP: false, initialState: .playing, emitInitialState: true,
            playbackTime: PlaybackTime(position: 20, duration: 2_700)
        )
        let harness = try SessionHarness(
            item: item, source: source,
            resumeSession: .init(engine: engine, downloadLease: nil),
            episodeSegments: EpisodeSegmentsAccess(
                provider: provider, seriesIMDbID: { SegmentSession.seriesIMDbID }
            )
        )
        try seedSessionSource(source, in: harness.container)
        let run = Task { @MainActor in await harness.model.resolveAndLoad(isAutoplayEnabled: false) }
        return RestoredSegmentSession(harness: harness, engine: engine, provider: provider, run: run)
    }

    func waitForRequests(_ count: Int) async {
        await sessionWaitUntil("\(count) Anfrage(n) beim Anbieter") { await provider.calls.count == count }
    }

    func finish() async {
        engine.finishStateStream()
        await run.value
        await model.segmentRuntime.progressChain.flush()
    }
}
