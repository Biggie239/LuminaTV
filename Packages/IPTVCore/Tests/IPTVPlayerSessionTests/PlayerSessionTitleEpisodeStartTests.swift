import Foundation
import SwiftData
import Testing
import IPTVModels
import IPTVPlayback
import IPTVSync
@testable import IPTVPlayerSession

/// Steuerbare Gegenstelle für den titelweiten Folgenstand beim Folgenstart (B-908 P5e, PE1–PE8, A8).
@MainActor
private final class EpisodeResumeControl {
    struct Plan {
        var hold: SessionTestSignal?
        var fails = false
    }

    var gateOpen = true
    var revision = 0
    var catalogEpoch = 0
    var gateGeneration = 0
    var listEpoch = 0
    var reading: TitleEpisodeStandReading
    var ownSnapshot: WatchProgressSnapshot?
    var plans: [Plan] = []
    private(set) var readCalls = 0
    struct ReadFailure: Error {}

    init(reading: TitleEpisodeStandReading, ownSnapshot: WatchProgressSnapshot? = nil) {
        self.reading = reading
        self.ownSnapshot = ownSnapshot
    }

    private func nextRead() -> (Plan, TitleEpisodeStandReading) {
        readCalls += 1
        return (plans.isEmpty ? Plan() : plans.removeFirst(), reading)
    }

    var access: TitleEpisodeResumeAccess {
        TitleEpisodeResumeAccess(
            ticket: { [self] item in
                guard gateOpen, let sourceID = item.sourceID else { return nil }
                let parent = item.parentSeriesStreamID ?? "series-a"
                return TitleEpisodeResumeAccess.Ticket(
                    deck: TitleDeckStamp(
                        entry: .series(sourceID: sourceID, streamID: parent),
                        revision: revision, catalogEpoch: catalogEpoch, gateGeneration: gateGeneration
                    ),
                    listEpoch: listEpoch,
                    locks: .off
                )
            },
            read: { [self] _, _, _ in
                let (plan, result) = await nextRead()
                if let hold = plan.hold { await hold.wait() }
                if plan.fails { throw ReadFailure() }
                return result
            },
            readOwn: { [self] _, _ in
                await MainActor.run { ownSnapshot }
            }
        )
    }
}

/// B-908 P5e (Plan §29.7 PE1–PE8, D6, A8): Erststart einer Serienfolge über die echte Beobachtung mit angehaltenem Leser.
@MainActor
@Suite("PlayerSessionModel – Folgenstart über Fassungen (P5e)")
struct PlayerSessionTitleEpisodeStartTests {
    private let source = makeSessionSource()
    private let baseDate = Date(timeIntervalSince1970: 2_000_000_000)

    private func episodeItem(_ streamID: String = "ep-a-1", parent: String = "series-a") -> PlayableItem {
        PlayableItem(
            streamID: streamID, title: "Serie — S01E01", kind: .series,
            sourceID: source.id, seriesTitle: "Serie", parentSeriesStreamID: parent,
            episodeNumbering: EpisodeNumbering(season: 1, episode: 1)
        )
    }

    private func ownSnap(
        _ stream: String = "ep-a-1", position: Double = 120, duration: Double = 1_800, offset: TimeInterval = 50
    ) async throws -> WatchProgressSnapshot {
        let container = try makeSessionContainer()
        let context = ModelContext(container)
        let progress = WatchProgress(
            streamID: stream, sourceID: source.id, kind: .series,
            positionSeconds: position, durationSeconds: duration, finished: false
        )
        progress.updatedAt = baseDate.addingTimeInterval(offset)
        context.insert(progress)
        try context.save()
        return try #require(
            try await WatchProgressRepository.make(modelContainer: container)
                .progress(streamID: stream, sourceID: source.id, kind: .series)
        )
    }

    private func foreignReading(
        position: Double = 600, duration: Double = 1_800, finished: Bool = false, offset: TimeInterval = 100
    ) -> TitleEpisodeStandReading {
        let numbering = EpisodeNumbering(season: 1, episode: 1)!
        return TitleEpisodeStandReading(foreign: [
            numbering: TitleEpisodeStand(
                streamID: "ep-b-1", positionSeconds: position, durationSeconds: duration,
                updatedAt: baseDate.addingTimeInterval(offset), finished: finished
            )
        ])
    }

    private func segmentAccess() -> EpisodeSegmentsAccess {
        EpisodeSegmentsAccess(provider: FakeEpisodeSegmentProvider(), seriesIMDbID: { nil })
    }

    private struct BoundWorld {
        let harness: SessionHarness
        let engine: FakePlaybackEngine
        let run: Task<Void, Never>
    }

    private func startBound(
        control: EpisodeResumeControl?, duration: Double? = 1_800, withSegments: Bool = true
    ) async throws -> BoundWorld {
        let item = episodeItem()
        let harness = try SessionHarness(
            item: item, source: source, resumePolicy: .automatic,
            episodeSegments: withSegments ? segmentAccess() : nil,
            titleEpisodeResume: control?.access
        )
        try seedSessionSource(source, in: harness.container)
        try seedSessionProgress(
            streamID: item.streamID, sourceID: source.id, kind: .series, position: 120, duration: 1_800, in: harness.container
        )
        let run = Task { @MainActor in await harness.model.resolveAndLoad(isAutoplayEnabled: false) }
        await sessionWaitUntil("Engine gebaut") { harness.factory.engines.count == 1 && harness.model.engine != nil }
        let engine = try #require(harness.factory.engines.first)
        engine.playbackTime = duration.map { PlaybackTime(position: 0, duration: $0) }
        return BoundWorld(harness: harness, engine: engine, run: run)
    }

    @Test func pe1GebundenerFolgenstartSpringtAufFremdenStandInnerhalbZehnProzent() async throws {
        let hold = SessionTestSignal()
        let control = EpisodeResumeControl(reading: foreignReading(position: 600, duration: 1_800), ownSnapshot: try await ownSnap())
        control.plans = [.init(hold: hold)]
        let world = try await startBound(control: control, duration: 1_850)
        world.engine.emit(.playing)
        await sessionWaitUntil("Leser angehalten") { control.readCalls == 1 }
        #expect(world.engine.seekCalls.isEmpty)
        await hold.open()
        await sessionWaitUntil("Sprung ausgeführt") { world.engine.seekCalls == [600] }
        #expect(world.harness.model.presentedTitleResumeOffer == nil, "D6: kein Angebot bei Serienfolgen")
        world.engine.finishStateStream(); await world.run.value
    }

    @Test func pe2VerdraengungWaehrendDesLesensKeinSprung() async throws {
        let hold = SessionTestSignal()
        let control = EpisodeResumeControl(reading: foreignReading(), ownSnapshot: try await ownSnap())
        control.plans = [.init(hold: hold)]
        let world = try await startBound(control: control)
        world.engine.emit(.playing)
        await sessionWaitUntil("Leser angehalten") { control.readCalls == 1 }
        world.harness.model.handleDisappear(isPiPActive: false)
        await hold.open()
        await Task.yield(); await Task.yield()
        #expect(world.engine.seekCalls.isEmpty)
        world.engine.finishStateStream(); await world.run.value
    }

    @Test func pe3RetryWaehrendDesLesensAlterLaufVerworfenNeuerSpringt() async throws {
        let hold = SessionTestSignal()
        let control = EpisodeResumeControl(reading: foreignReading(position: 600), ownSnapshot: try await ownSnap())
        control.plans = [.init(hold: hold), .init()]
        let world = try await startBound(control: control)
        world.engine.emit(.playing)
        await sessionWaitUntil("Erster Leser angehalten") { control.readCalls == 1 }
        let run2 = Task { @MainActor in await world.harness.model.resolveAndLoad(isAutoplayEnabled: false) }
        await sessionWaitUntil("Zweite Engine gebaut") { world.harness.factory.engines.count == 2 }
        let engine2 = world.harness.factory.engines[1]
        engine2.playbackTime = PlaybackTime(position: 0, duration: 1_800)
        engine2.emit(.playing)
        await sessionWaitUntil("Zweite Engine springt") { engine2.seekCalls == [600] }
        await hold.open()
        await Task.yield(); await Task.yield()
        #expect(world.engine.seekCalls.isEmpty, "alter Versuch springt nie")
        world.engine.finishStateStream(); engine2.finishStateStream()
        await world.run.value; await run2.value
    }

    @Test func pe4SperrzaehlerWechseltWaehrendDesLesensEigenerStand() async throws {
        let hold = SessionTestSignal()
        let control = EpisodeResumeControl(reading: foreignReading(position: 600), ownSnapshot: try await ownSnap(position: 120))
        control.plans = [.init(hold: hold)]
        let world = try await startBound(control: control)
        world.engine.emit(.playing)
        await sessionWaitUntil("Leser angehalten") { control.readCalls == 1 }
        control.revision += 1
        await hold.open()
        await sessionWaitUntil("Rückfall auf eigenen Stand") { world.engine.seekCalls == [120] }
        world.engine.finishStateStream(); await world.run.value
    }

    @Test func pe5KatalogUndListengenerationWechselnWaehrendDesLesensEigenerStand() async throws {
        // Katalogwechsel
        let hold1 = SessionTestSignal()
        let control1 = EpisodeResumeControl(reading: foreignReading(position: 600), ownSnapshot: try await ownSnap(position: 120))
        control1.plans = [.init(hold: hold1)]
        let w1 = try await startBound(control: control1)
        w1.engine.emit(.playing)
        await sessionWaitUntil("Leser 1 angehalten") { control1.readCalls == 1 }
        control1.catalogEpoch += 1
        await hold1.open()
        await sessionWaitUntil("Rückfall bei Katalogwechsel") { w1.engine.seekCalls == [120] }
        w1.engine.finishStateStream(); await w1.run.value

        // A8: Listengeneration wechselt ohne Katalogwechsel
        let hold2 = SessionTestSignal()
        let control2 = EpisodeResumeControl(reading: foreignReading(position: 600), ownSnapshot: try await ownSnap(position: 120))
        control2.plans = [.init(hold: hold2)]
        let w2 = try await startBound(control: control2)
        w2.engine.emit(.playing)
        await sessionWaitUntil("Leser 2 angehalten") { control2.readCalls == 1 }
        control2.listEpoch += 1
        await hold2.open()
        await sessionWaitUntil("Rückfall bei Listengeneration-Wechsel (A8)") { w2.engine.seekCalls == [120] }
        w2.engine.finishStateStream(); await w2.run.value
    }

    @Test func pe6AusstehenderEigenerStandDerSchreibketteGehtVor() async throws {
        let hold = SessionTestSignal()
        let control = EpisodeResumeControl(reading: foreignReading(position: 600), ownSnapshot: try await ownSnap(position: 120))
        control.plans = [.init(hold: hold)]
        let world = try await startBound(control: control)
        let writeHold = SessionTestSignal()
        world.engine.emit(.playing)
        await sessionWaitUntil("Leser angehalten") { control.readCalls == 1 }
        // Während des Lesens reiht die Schreibkette einen eigenen Stand ein (333 s): er gewinnt ohne Änderung an der Kette.
        world.harness.model.segmentRuntime.progressChain.enqueueWrite(
            for: EpisodeKey(episodeItem()), leaving: .position(333)
        ) {
            await writeHold.wait()
        }
        await hold.open()
        await sessionWaitUntil("Ketteneintrag gewinnt") { world.engine.seekCalls == [333] }
        await writeHold.open()
        world.engine.finishStateStream(); await world.run.value
    }

    @Test func pe7DauerUeberZehnProzentFaelltOhneAngebotAufEigenenStandZurueck() async throws {
        let control = EpisodeResumeControl(reading: foreignReading(position: 600, duration: 1_800), ownSnapshot: try await ownSnap(position: 120))
        let world = try await startBound(control: control, duration: 2_400)
        world.engine.emit(.playing)
        await sessionWaitUntil("Rückfall auf eigenen Stand") { world.engine.seekCalls == [120] }
        #expect(world.harness.model.presentedTitleResumeOffer == nil, "D6: Serienfolgen zeigen nie ein Angebot")
        world.engine.finishStateStream(); await world.run.value
    }

    @Test func pe8OhneZugangWoertlichDieBasis() async throws {
        let world = try await startBound(control: nil)
        world.engine.emit(.playing)
        await sessionWaitUntil("Basisweg springt auf eigenen Stand") { world.engine.seekCalls == [120] }
        world.engine.finishStateStream(); await world.run.value
    }

    /// B-931: Ohne Abschnittsmarken ist die Folge gebunden; der Start läuft über `readTitleEpisodeBoundResume`.
    @Test func pe9FolgeOhneAbschnittsmarkenIstGebundenUndSpringtEbenfallsAufFremdenStand() async throws {
        let hold = SessionTestSignal()
        let control = EpisodeResumeControl(reading: foreignReading(position: 600, duration: 1_800), ownSnapshot: try await ownSnap(position: 120))
        control.plans = [.init(hold: hold)]
        let world = try await startBound(control: control, duration: 1_800, withSegments: false)
        #expect(world.harness.model.segmentRuntime.attempt != nil)
        world.engine.emit(.playing)
        await sessionWaitUntil("Leser angehalten") { control.readCalls == 1 }
        await hold.open()
        await sessionWaitUntil("Sprung") { world.engine.seekCalls == [600] }
        #expect(world.harness.model.presentedTitleResumeOffer == nil)
        world.engine.finishStateStream(); await world.run.value
    }

    /// B-931: Ohne Abschnittsmarken, Leser angehalten, dann Schließen oder Sperre — nach dem Lesen gibt
    /// es weder Sprung noch Takt.
    @Test(arguments: [false, true])
    func pe10FolgeOhneAbschnittsmarkenSpringtNachEntwertungWaehrendDesLesensNicht(lock: Bool) async throws {
        let hold = SessionTestSignal()
        let control = EpisodeResumeControl(reading: foreignReading(position: 600, duration: 1_800), ownSnapshot: try await ownSnap(position: 120))
        control.plans = [.init(hold: hold)]
        let world = try await startBound(control: control, duration: 1_800, withSegments: false)
        world.engine.emit(.playing)
        await sessionWaitUntil("Leser angehalten") { control.readCalls == 1 }
        if lock {
            world.harness.model.terminateForParentalLock()
        } else {
            world.harness.model.handleDisappear(isPiPActive: false)
        }
        await hold.open()
        await sessionDrain()
        #expect(world.engine.seekCalls.isEmpty)
        #expect(world.harness.model.progressTask == nil)
        world.engine.finishStateStream(); await world.run.value
    }
}
