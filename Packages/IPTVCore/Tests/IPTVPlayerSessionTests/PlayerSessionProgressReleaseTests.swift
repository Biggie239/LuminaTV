import Foundation
import SwiftData
import Testing
import IPTVModels
import IPTVPlayback
import IPTVSync
@testable import IPTVPlayerSession

/// B-908 P4b: Die **Speicherfreigabe für Fortschrittsmesswerte** fehlt, solange der
/// Erststart auf den Stand wartet. Schließen, Jugendschutz, Verdrängung und Bild-in-Bild-Übergabe in dieser
/// Lesepause schreiben den Messwert der noch nicht gesprungenen Engine (≈ Filmanfang) nicht — weder als Zeile noch
/// (≥ 95 %) als Löschen noch als eingefrorenen Wiederanlauf. Titelweg, Basisweg und Episodenweg.
@MainActor
@Suite("PlayerSessionModel – Speicherfreigabe für Fortschrittsmesswerte")
struct PlayerSessionProgressReleaseTests {
    private let source = makeSessionSource()

    enum Interference: CaseIterable, CustomTestStringConvertible {
        case closing, parentalLock, displacement, pipHandoff
        var testDescription: String { String(describing: self) }
    }

    private func foreignReading() async throws -> TitleStandReading {
        let container = try makeSessionContainer()
        try seedSessionProgress(streamID: "b", sourceID: source.id, position: 2400, duration: 6000, in: container)
        let snapshot = try #require(
            try await WatchProgressRepository.make(modelContainer: container)
                .progress(streamID: "b", sourceID: source.id, kind: .vod)
        )
        return TitleStandReading(title: .foreign(snapshot), ownSnapshot: nil)
    }

    private func makeHarness(control: TitleStandControl?) throws -> SessionHarness {
        let harness = try SessionHarness(
            item: sessionItem(streamID: "a", kind: .vod, sourceID: source.id), source: source,
            resumePolicy: .automatic, titleResume: control?.access
        )
        try seedSessionSource(source, in: harness.container)
        try seedSessionProgress(
            streamID: "a", sourceID: source.id, kind: .vod, position: 42, duration: 100, in: harness.container
        )
        return harness
    }

    private func row(_ harness: SessionHarness) throws -> WatchProgress? {
        try ModelContext(harness.container).fetch(FetchDescriptor<WatchProgress>()).first { $0.streamID == "a" }
    }

    /// Die Wirkung des Eingriffs; liefert, ob eine Verdrängung einen Messwert zur Sicherung mitgenommen hat.
    @discardableResult
    private func interfere(_ interference: Interference, _ model: PlayerSessionModel) -> Bool {
        switch interference {
        case .closing: model.handleDisappear(isPiPActive: false)
        case .parentalLock: model.terminateForParentalLock()
        case .pipHandoff: model.handleDisappear(isPiPActive: true)
        case .displacement:
            return model.commitDisplacement(PlaybackDisplacement(deviceName: "iPad", foreignStartedAt: .now))?
                .persistsProgress ?? false
        }
        return false
    }

    private func expectUntouched(_ harness: SessionHarness, before: Date, _ what: String) throws {
        let stored = try #require(try row(harness), "\(what): die Zeile bleibt (kein Löschen ab 95 %)")
        #expect(stored.positionSeconds == 42, "\(what): kein Messwert der ungesprungenen Engine")
        #expect(stored.updatedAt == before, "\(what): kein neuer Zeitstempel")
        #expect(harness.pipHolder.detachCalls == 0, "\(what): keine Übergabe ohne Freigabe")
        #expect(harness.model.displacedResume == nil, "\(what): kein eingefrorener Wiederanlauf aus dem vorläufigen Messwert")
    }

    // MARK: - Titelweg: der Leser des Titelstands wartet

    @Test("Titelweg: Schließen, Sperre, Verdrängung und PiP-Übergabe während der Lesepause lassen den Stand unberührt", arguments: Interference.allCases)
    func titleReaderWaiting(interference: Interference) async throws {
        let control = TitleStandControl(reading: try await foreignReading())
        let hold = SessionTestSignal()
        control.plans = [.init(hold: hold)]
        let harness = try makeHarness(control: control)
        let before = try #require(try row(harness)).updatedAt
        let run = Task { @MainActor in await harness.model.resolveAndLoad(isAutoplayEnabled: false) }
        await sessionWaitUntil("Engine") { harness.factory.engines.count == 1 && harness.model.engine != nil }
        let engine = try #require(harness.factory.engines.first)
        engine.playbackTime = PlaybackTime(position: 5900, duration: 6000) // ≥ 95 %: würde löschen
        engine.emit(.playing)
        await sessionWaitUntil("Leser angehalten") { control.readCalls == 1 }

        let captured = interfere(interference, harness.model)
        #expect(!captured, "die Verdrängung nimmt keinen Messwert zur Sicherung mit")
        await sessionDrain()
        try expectUntouched(harness, before: before, "vor der Rückkehr des Lesers")
        await hold.open()
        await run.value
        await sessionDrain()
        try expectUntouched(harness, before: before, "nach der Rückkehr des Lesers")
        #expect(engine.seekCalls.isEmpty && harness.model.progressTask == nil)
    }

    // MARK: - Basisweg: der Basisleser wartet (kein Titelzugang)

    @Test("Basisweg: Schließen, Sperre, Verdrängung und PiP-Übergabe während des Basislesers lassen den Stand unberührt", arguments: Interference.allCases)
    func baseReaderWaiting(interference: Interference) async throws {
        let harness = try makeHarness(control: nil)
        let before = try #require(try row(harness)).updatedAt
        let run = Task { @MainActor in await harness.model.resolveAndLoad(isAutoplayEnabled: false) }
        await sessionWaitUntil("Engine") { harness.factory.engines.count == 1 && harness.model.engine != nil }
        let engine = try #require(harness.factory.engines.first)
        engine.playbackTime = PlaybackTime(position: 5900, duration: 6000)
        engine.emit(.playing)
        // `didBeginPlayback` wird unmittelbar vor dem Warten auf den Basisleser gesetzt.
        await sessionWaitUntil("Basisleser betreten") { harness.model.didBeginPlayback }

        let captured = interfere(interference, harness.model)
        #expect(!captured)
        await sessionDrain()
        try expectUntouched(harness, before: before, "Basisweg")
        #expect(engine.seekCalls.isEmpty && harness.model.progressTask == nil, "kein Sprung, kein Takt nach dem Verwerfen")
        engine.finishStateStream()
        await run.value
        await sessionDrain()
        try expectUntouched(harness, before: before, "Basisweg nach dem Auslauf")
    }

    @Test("Verdrängung in der Lesepause: der Wiederanlauf liest den gespeicherten Stand, nicht den vorläufigen Messwert")
    func displacementRestartReadsTheStoredStand() async throws {
        let harness = try makeHarness(control: nil)
        let run = Task { @MainActor in await harness.model.resolveAndLoad(isAutoplayEnabled: false) }
        await sessionWaitUntil("Engine") { harness.factory.engines.count == 1 && harness.model.engine != nil }
        let first = try #require(harness.factory.engines.first)
        first.playbackTime = PlaybackTime(position: 3000, duration: 6000)
        first.emit(.playing)
        await sessionWaitUntil("Basisleser betreten") { harness.model.didBeginPlayback }
        interfere(.displacement, harness.model)
        await run.value
        harness.model.restartAfterDisplacement()
        let again = Task { @MainActor in await harness.model.resolveAndLoad(isAutoplayEnabled: false) }
        await sessionWaitUntil("zweite Engine") { harness.factory.engines.count == 2 && harness.model.engine != nil }
        let second = try #require(harness.factory.engines.last)
        second.playbackTime = PlaybackTime(position: 0, duration: 100)
        second.emit(.playing)
        await sessionWaitUntil("Sprung") { second.seekCalls.count == 1 }
        #expect(second.seekCalls == [42], "der gespeicherte Stand, nie 3000 s aus dem vorläufigen Messwert")
        second.finishStateStream()
        await again.value
    }

    // MARK: - Gegenprobe: nach erteilter Freigabe speichern alle Wege wie bisher

    @Test("Gegenprobe: nach der Landung schreiben Schließen, Sperre und Verdrängung, und die PiP-Übergabe geht durch", arguments: Interference.allCases)
    func afterTheReleaseEveryWaySaves(interference: Interference) async throws {
        let control = TitleStandControl(reading: try await foreignReading())
        let harness = try makeHarness(control: control)
        let run = Task { @MainActor in await harness.model.resolveAndLoad(isAutoplayEnabled: false) }
        await sessionWaitUntil("Engine") { harness.factory.engines.count == 1 && harness.model.engine != nil }
        let engine = try #require(harness.factory.engines.first)
        engine.playbackTime = PlaybackTime(position: 0, duration: 6000)
        engine.emit(.playing)
        await sessionWaitUntil("Sprung") { engine.seekCalls == [2400] }
        engine.playbackTime = PlaybackTime(position: 2410, duration: 6000)

        let captured = interfere(interference, harness.model)
        switch interference {
        case .pipHandoff:
            #expect(harness.pipHolder.detachCalls == 1, "die Übergabe geht durch")
            // Der Holder schreibt selbst; das Modell schreibt beim Schließen trotzdem zuerst.
            await sessionWaitUntil("Zeile") { (try? row(harness))?.positionSeconds == 2410 }
        case .displacement:
            #expect(captured, "die Verdrängung nimmt den Messwert zur Sicherung mit")
            #expect(harness.model.displacedResume?.position == 2410)
        default:
            await sessionWaitUntil("Zeile") { (try? row(harness))?.positionSeconds == 2410 }
        }
        engine.finishStateStream()
        await run.value
    }

    // MARK: - Episodenweg (gebunden): die Lese-Naht wartet

    @Test("Episodenweg: Schließen, Sperre, Verdrängung und PiP-Übergabe während der Lese-Naht schreiben nichts ins Buch", arguments: Interference.allCases)
    func boundReaderWaiting(interference: Interference) async throws {
        let session = try await SegmentSession.start(answer: nil, time: nil, play: false)
        let probe = PlayerSessionBoundStartTests.ReadProbe(answer: 500)
        session.model.segmentRuntime.savedResumeReader = { _ in await probe.read() }
        session.engine.playbackTime = PlayerSessionBoundStartTests.sixHundred
        session.engine.emit(.playing)
        await sessionWaitUntil("der Start liest") { probe.entered == 1 }

        let captured = interfere(interference, session.model)
        #expect(!captured)
        await probe.gate.open()
        await sessionDrain()
        await session.model.segmentRuntime.progressChain.flush()

        #expect(try session.rowCount("ep-a") == 0, "kein Messwert der ungesprungenen Engine im Buch")
        #expect(session.model.segmentRuntime.progressChain.unsavedResume(for: EpisodeKey(session.episodeA)) == nil)
        #expect(session.harness.pipHolder.detachCalls == 0)
        #expect(session.model.displacedResume == nil)
        #expect(session.engine.seekCalls.isEmpty && session.model.progressTask == nil)
        session.engine.finishStateStream()
        await session.run.value
    }
}
