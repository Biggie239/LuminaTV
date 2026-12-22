import Foundation
import SwiftData
import Testing
import IPTVModels
import IPTVSync
@testable import IPTVPlayer_iOS

#if DEBUG
/// B-908 P5d-3a (Plan §29.29.2 C): Die gemeinsamen Seitenteile des Folgenstands haben noch keinen Verbraucher; hier stehen
/// ihre eigenen Zusagen — Gleichheit je Feld, der echte Leser, die Prüfnaht (Tausch, Halter, Zähler, Bilder).
@Suite @MainActor struct EpisodeStandPartsHostedTests {
    private let source = UUID(uuidString: "00000000-0000-0000-0000-0000000000A1")!

    private func stamp(revision: Int = 0, listEpoch: Int = 0, loadRun: Int = 1) -> TitleEpisodeStamp {
        TitleEpisodeStamp(
            deck: TitleDeckStamp(entry: .series(sourceID: source, streamID: "s1"), revision: revision, catalogEpoch: 0),
            listEpoch: listEpoch, hiddenGroups: [], loadRun: loadRun
        )
    }

    // MARK: - Werte

    @Test func ep1TaskKeyDiffersInEveryField() {
        let base = EpisodeStandTaskKey(stamp: stamp(), gateOpen: true, listReady: true)
        #expect(base == EpisodeStandTaskKey(stamp: stamp(), gateOpen: true, listReady: true))
        #expect(base != EpisodeStandTaskKey(stamp: stamp(revision: 1), gateOpen: true, listReady: true))
        #expect(base != EpisodeStandTaskKey(stamp: stamp(), gateOpen: false, listReady: true))
        #expect(base != EpisodeStandTaskKey(stamp: stamp(), gateOpen: true, listReady: false))
    }

    @Test func ep2IdentityDiffersInEveryField() {
        let base = EpisodeStandIdentity(stamp: stamp(), standRun: 1, visit: 1)
        #expect(base == EpisodeStandIdentity(stamp: stamp(), standRun: 1, visit: 1))
        #expect(base != EpisodeStandIdentity(stamp: stamp(listEpoch: 1), standRun: 1, visit: 1))
        #expect(base != EpisodeStandIdentity(stamp: stamp(), standRun: 2, visit: 1))
        #expect(base != EpisodeStandIdentity(stamp: stamp(), standRun: 1, visit: 2))
    }

    @Test func ep3OrderDiffersInEveryField() {
        let base = EpisodeStandOrder(loadRun: 1, request: 1, fromTask: false)
        #expect(base != EpisodeStandOrder(loadRun: 2, request: 1, fromTask: false))
        #expect(base != EpisodeStandOrder(loadRun: 1, request: nil, fromTask: false))
        #expect(base != EpisodeStandOrder(loadRun: 1, request: 1, fromTask: true))
    }

    @Test func ep4StateStartsEmpty() {
        let state = EpisodeStandState()
        #expect(state.overlay == nil && state.pin == nil && state.slot.run == 0)
    }

    @Test func ep5OverlayEqualityCarriesIdentityAndValues() {
        let identity = EpisodeStandIdentity(stamp: stamp(), standRun: 1, visit: 1)
        let empty = SeriesEpisodeProgressResolver.Result(rows: [], cta: nil, initialSeasonLabel: nil)
        let base = EpisodeStandOverlay(identity: identity, snapshots: [:], result: empty)
        #expect(base == EpisodeStandOverlay(identity: identity, snapshots: [:], result: empty))
        let other = EpisodeStandIdentity(stamp: stamp(), standRun: 2, visit: 1)
        #expect(base != EpisodeStandOverlay(identity: other, snapshots: [:], result: empty))
    }

    // MARK: - Leser

    @Test func ep6LiveReaderAnswersOwnForAFilmEntryWithoutAnyQuery() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let reading = try await EpisodeStandReaders.live(
            container, .film(sourceID: source, streamID: "f1"), nil, ["e1"], .off, true
        )
        #expect(reading == .own)
    }

    @Test func ep7LiveReaderAnswersOwnWhenTheUserSwitchIsOff() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let reading = try await EpisodeStandReaders.live(
            container, .series(sourceID: source, streamID: "s1"), nil, ["e1"], .off, false
        )
        #expect(reading == .own)
    }

    // MARK: - Prüfnaht

    @Test func ep8RecorderSwapsTheReaderAndFallsBackToTheLiveOne() async throws {
        let recorder = EpisodeStandRecorder()
        let live: EpisodeStandReaders.Read = { _, _, _, _, _, _ in .own }
        let number = try #require(EpisodeNumbering(season: 1, episode: 1))
        let fixed = TitleEpisodeStandReading(
            foreign: [number: TitleEpisodeStand(
                streamID: "x", positionSeconds: 1, durationSeconds: 2, updatedAt: Date(timeIntervalSince1970: 1), finished: true
            )]
        )
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let entry = TitleEntryRef.series(sourceID: source, streamID: "s1")
        #expect(try await recorder.resolve(live)(container, entry, nil, [], .off, true) == .own)
        recorder.reader = { _, _, _, _, _, _ in fixed }
        #expect(try await recorder.resolve(live)(container, entry, nil, [], .off, true) == fixed)
    }

    @Test func ep9HoldersPassAtOnceWithoutHoldAndWaitWithOne() async {
        let recorder = EpisodeStandRecorder()
        for hold in EpisodeStandRecorder.Hold.allCases { await recorder.pass(hold) } // ohne Halter: kehrt sofort zurück
        recorder.gate(.afterReader).holds = true
        var passed = false
        let task = Task { @MainActor in
            await recorder.pass(.afterReader)
            passed = true
        }
        for _ in 0..<200 where recorder.gate(.afterReader).heldCount == 0 { try? await Task.sleep(for: .milliseconds(10)) }
        #expect(recorder.gate(.afterReader).heldCount == 1 && !passed, "der Lauf steht am Halter")
        #expect(recorder.gate(.beforeBegin).heldCount == 0 && recorder.gate(.beforeRetry).heldCount == 0, "andere Stellen frei")
        recorder.gate(.afterReader).release()
        await task.value
        #expect(passed)
    }

    @Test func ep10RecorderCountsEveryStep() {
        let recorder = EpisodeStandRecorder()
        recorder.noteRead(); recorder.noteRead()
        recorder.noteBegin()
        recorder.noteFinish(accepted: true); recorder.noteFinish(accepted: false)
        recorder.noteOverlayBuild()
        recorder.noteRunEnd()
        #expect(recorder.reads == 2 && recorder.begins == 1 && recorder.finishes == 2)
        #expect(recorder.finishOutcomes == [true, false] && recorder.overlayBuilds == 1 && recorder.runEnds == 1)
    }

    @Test func ep11RecorderKeepsOnlyChangingImages() {
        let recorder = EpisodeStandRecorder()
        let first = EpisodeStandRecorder.Shown(
            snapshots: [:], rowAnnouncements: ["e1": "Folge 1, Gesehen"], buttonTarget: "e1", buttonAnnouncement: "Abspielen"
        )
        let second = EpisodeStandRecorder.Shown(
            snapshots: [:], rowAnnouncements: ["e1": "Folge 1"], buttonTarget: "e1", buttonAnnouncement: "Abspielen"
        )
        recorder.observeShown(first); recorder.observeShown(first); recorder.observeShown(second)
        #expect(recorder.images == [first, second])
    }
}
#endif
