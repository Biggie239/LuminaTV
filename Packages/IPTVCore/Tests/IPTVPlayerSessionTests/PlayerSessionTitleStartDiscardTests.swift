import Foundation
import SwiftData
import Testing
import IPTVModels
import IPTVPlayback
import IPTVSync
@testable import IPTVPlayerSession

/// B-908 P4b: Der Auslauf eines **verworfenen** Erststarts (Titelzweig) rührt weder den Takt noch
/// den gespeicherten Fortschritt eines neueren Versuchs an — auch nicht mit dem Messwert der alten, nie gesprungenen
/// Engine (≥ 95 % würde die Zeile löschen). Das Verwerfen ist der Ausgang der Beobachtung selbst, kein Merker.
@MainActor
@Suite("PlayerSessionModel – Auslauf verworfener Erststarts")
struct PlayerSessionTitleStartDiscardTests {
    private let source = makeSessionSource()

    private func reading() async throws -> TitleStandReading {
        func snapshot(_ stream: String, position: Double) async throws -> WatchProgressSnapshot {
            let container = try makeSessionContainer()
            try seedSessionProgress(
                streamID: stream, sourceID: source.id, position: position, duration: 6000, in: container
            )
            return try #require(
                try await WatchProgressRepository.make(modelContainer: container)
                    .progress(streamID: stream, sourceID: source.id, kind: .vod)
            )
        }
        return TitleStandReading(title: .foreign(try await snapshot("b", position: 2400)), ownSnapshot: nil)
    }

    private func makeWorld() async throws -> (harness: SessionHarness, control: TitleStandControl) {
        let control = TitleStandControl(reading: try await reading())
        let harness = try SessionHarness(
            item: sessionItem(streamID: "a", kind: .vod, sourceID: source.id), source: source,
            resumePolicy: .automatic, titleResume: control.access
        )
        try seedSessionSource(source, in: harness.container)
        try seedSessionProgress(
            streamID: "a", sourceID: source.id, kind: .vod, position: 42, duration: 100, in: harness.container
        )
        await harness.sleeper.enableStepping()
        return (harness, control)
    }

    private func row(_ harness: SessionHarness) throws -> WatchProgress? {
        try ModelContext(harness.container).fetch(FetchDescriptor<WatchProgress>()).first { $0.streamID == "a" }
    }

    /// Ein alter Versuch: Engine mit Messwert oberhalb der Abschlussgrenze, `.playing` gesendet, Leser angehalten.
    private func startHeldAttempt(
        _ world: (harness: SessionHarness, control: TitleStandControl), index: Int, hold: SessionTestSignal
    ) async throws -> (run: Task<Void, Never>, engine: FakePlaybackEngine) {
        let harness = world.harness
        let run = Task { @MainActor in await harness.model.resolveAndLoad(isAutoplayEnabled: false) }
        await sessionWaitUntil("Engine \(index)") { harness.factory.engines.count == index && harness.model.engine != nil }
        let engine = try #require(harness.factory.engines.last)
        engine.playbackTime = PlaybackTime(position: 5900, duration: 6000)
        engine.emit(.playing)
        await sessionWaitUntil("Leser \(index) angehalten") { world.control.readCalls == index }
        return (run, engine)
    }

    struct Saved {
        let run: Task<Void, Never>
        let engine: FakePlaybackEngine
        let writtenAt: Date
    }

    /// Der neue Versuch springt, speichert zuerst (Takt) und behält seinen Takt.
    private func startSavingAttempt(
        _ world: (harness: SessionHarness, control: TitleStandControl), index: Int
    ) async throws -> Saved {
        let harness = world.harness
        let run = Task { @MainActor in await harness.model.resolveAndLoad(isAutoplayEnabled: false) }
        await sessionWaitUntil("Engine \(index)") { harness.factory.engines.count == index && harness.model.engine != nil }
        let engine = try #require(harness.factory.engines.last)
        engine.playbackTime = PlaybackTime(position: 0, duration: 6000)
        engine.emit(.playing)
        await sessionWaitUntil("Sprung") { engine.seekCalls == [2400] }
        engine.playbackTime = PlaybackTime(position: 2410, duration: 6000)
        await sessionWaitUntil("Takt wartet") { await harness.sleeper.pendingDurations.contains(.seconds(10)) }
        await harness.sleeper.advance()
        await sessionWaitUntil("neue Zeile") { (try? row(harness))?.positionSeconds == 2410 }
        let written = try #require(try row(harness)).updatedAt
        return Saved(run: run, engine: engine, writtenAt: written)
    }

    private func expectNewAttemptIntact(
        _ world: (harness: SessionHarness, control: TitleStandControl), writtenAt: Date
    ) async throws {
        await sessionDrain()
        let stored = try #require(try row(world.harness), "die Zeile des neuen Versuchs bleibt (kein Löschen ab 95 %)")
        #expect(stored.positionSeconds == 2410, "der Messwert des alten Versuchs überschreibt nichts")
        #expect(stored.updatedAt == writtenAt, "kein neuer Zeitstempel durch den alten Auslauf")
        #expect(world.harness.model.progressTask != nil, "der Takt des neuen Versuchs läuft")
        #expect(await world.harness.sleeper.pendingDurations.contains(.seconds(10)), "der neue Takt schläft weiter")
    }

    enum Replacement: CaseIterable, CustomTestStringConvertible {
        case newAttempt, retry, cancellation
        var testDescription: String { String(describing: self) }
    }

    @Test(
        "Ein ersetzter, verworfener Erststart lässt Zeile und Takt des neuen Versuchs unberührt",
        arguments: Replacement.allCases, [false, true]
    )
    func discardedStartLeavesTheNewAttemptsProgress(replacement: Replacement, readFails: Bool) async throws {
        let world = try await makeWorld()
        let hold = SessionTestSignal()
        world.control.plans = [.init(hold: hold, fails: readFails)]
        let old = try await startHeldAttempt(world, index: 1, hold: hold)
        switch replacement {
        case .newAttempt: break
        case .retry:
            world.harness.model.retryPlayback() // der reale Einstieg; die Seite startet danach `resolveAndLoad` neu
            await sessionWaitUntil("Retry gezählt") { world.harness.model.resolveAttempt == 1 }
        case .cancellation: old.run.cancel()
        }
        let fresh = try await startSavingAttempt(world, index: 2)
        await hold.open()
        await old.run.value
        try await expectNewAttemptIntact(world, writtenAt: fresh.writtenAt)
        fresh.engine.finishStateStream()
        await fresh.run.value
    }

    @Test("Zwei alte Versuche laufen in umgekehrter Reihenfolge aus: der neueste Stand bleibt")
    func twoOldAttemptsFinishingInReverseOrder() async throws {
        let world = try await makeWorld()
        let (holdOne, holdTwo) = (SessionTestSignal(), SessionTestSignal())
        world.control.plans = [.init(hold: holdOne), .init(hold: holdTwo)]
        let one = try await startHeldAttempt(world, index: 1, hold: holdOne)
        let two = try await startHeldAttempt(world, index: 2, hold: holdTwo)
        let fresh = try await startSavingAttempt(world, index: 3)
        await holdTwo.open()
        await two.run.value
        await holdOne.open()
        await one.run.value
        try await expectNewAttemptIntact(world, writtenAt: fresh.writtenAt)
        fresh.engine.finishStateStream()
        await fresh.run.value
    }

    @Test("Ein ersetzter Engine-Besitz: der alte Messwert (≥ 95 %) löscht den gespeicherten Stand nicht")
    func engineSwapDoesNotLetTheOldMeasurementDeleteTheRow() async throws {
        let world = try await makeWorld()
        let hold = SessionTestSignal()
        world.control.plans = [.init(hold: hold)]
        let old = try await startHeldAttempt(world, index: 1, hold: hold)
        let before = try #require(try row(world.harness)).updatedAt
        world.harness.model.engine = FakePlaybackEngine()
        await hold.open()
        await old.run.value
        await sessionDrain()
        let stored = try #require(try row(world.harness), "nicht gelöscht")
        #expect(stored.positionSeconds == 42 && stored.updatedAt == before, "weder Position noch Zeitstempel berührt")
    }
}
