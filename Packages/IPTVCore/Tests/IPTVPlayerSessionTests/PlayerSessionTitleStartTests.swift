import Foundation
import SwiftData
import Testing
import IPTVModels
import IPTVPlayback
import IPTVSync
@testable import IPTVPlayerSession

/// Die steuerbare Gegenstelle des Titelstand-Zugangs: Stempel, Tor und ein Leser, der angehalten werden kann.
@MainActor
final class TitleStandControl {
    struct Plan {
        var hold: SessionTestSignal?
        var fails = false
    }

    var gateOpen = true
    var revision = 0
    var catalogEpoch = 0
    var gateGeneration = 0
    var reading: TitleStandReading
    var plans: [Plan] = []
    private(set) var readCalls = 0
    struct ReadFailure: Error {}

    init(reading: TitleStandReading) { self.reading = reading }

    private func nextRead() -> (Plan, TitleStandReading) {
        readCalls += 1
        return (plans.isEmpty ? Plan() : plans.removeFirst(), reading)
    }

    var access: TitleResumeAccess {
        TitleResumeAccess(
            ticket: { [self] entry in
                guard gateOpen else { return nil }
                return TitleResumeAccess.Ticket(
                    stamp: TitleDeckStamp(
                        entry: entry, revision: revision, catalogEpoch: catalogEpoch, gateGeneration: gateGeneration
                    ),
                    locks: .off
                )
            },
            read: { [self] _, _, _ in
                let (plan, result) = await nextRead()
                if let hold = plan.hold { await hold.wait() }
                if plan.fails { throw ReadFailure() }
                return result
            }
        )
    }
}

/// B-908 P4b (Plan §25.6, §25.11 T1 bis T5): der Erststart eines Films mit Titelstand — über die echte Beobachtung,
/// mit angehaltenem Leser. Die Fassung „a“ spielt (eigener Stand 42 s), die Fassung „b“ steht im Titelstand bei 2400 s.
@MainActor
@Suite("PlayerSessionModel – Titelstand beim Erststart")
struct PlayerSessionTitleStartTests {
    private let source = makeSessionSource()

    /// Ein Schnappschuss wird nur vom Repository gebaut (der Initialisierer ist modulintern): über einen Hilfsspeicher.
    private func snapshot(_ stream: String, position: Double, duration: Double = 6000) async throws -> WatchProgressSnapshot {
        let container = try makeSessionContainer()
        try seedSessionProgress(
            streamID: stream, sourceID: source.id, position: position, duration: duration, in: container
        )
        return try #require(
            try await WatchProgressRepository.make(modelContainer: container)
                .progress(streamID: stream, sourceID: source.id, kind: .vod)
        )
    }

    private func foreignReading() async throws -> TitleStandReading {
        TitleStandReading(
            title: .foreign(try await snapshot("b", position: 2400)), ownSnapshot: try await snapshot("a", position: 300)
        )
    }

    private struct World {
        let harness: SessionHarness
        let control: TitleStandControl
        let source: SourceSnapshot
    }

    private func makeWorld(
        _ reading: TitleStandReading, kind: ChannelKind = .vod, policy: PlaybackResumePolicy = .automatic,
        ownPosition: Double? = 42, access: Bool = true
    ) throws -> World {
        let control = TitleStandControl(reading: reading)
        let harness = try SessionHarness(
            item: sessionItem(streamID: "a", kind: kind, sourceID: source.id), source: source, resumePolicy: policy,
            titleResume: access ? control.access : nil
        )
        try seedSessionSource(source, in: harness.container)
        if let ownPosition {
            try seedSessionProgress(
                streamID: "a", sourceID: source.id, kind: kind, position: ownPosition, duration: 100, in: harness.container
            )
        }
        return World(harness: harness, control: control, source: source)
    }

    private func start(
        _ world: World, duration: Double? = 6000
    ) async throws -> (run: Task<Void, Never>, engine: FakePlaybackEngine) {
        let harness = world.harness
        let run = Task { @MainActor in await harness.model.resolveAndLoad(isAutoplayEnabled: false) }
        await sessionWaitUntil("Engine wird gebaut") { harness.factory.engines.count == 1 && harness.model.engine != nil }
        let engine = try #require(harness.factory.engines.first)
        engine.playbackTime = duration.map { PlaybackTime(position: 0, duration: $0) }
        return (run, engine)
    }

    private func tickerStarted(_ harness: SessionHarness) async -> Bool {
        await harness.sleeper.calls.contains(.seconds(10))
    }

    // MARK: - P1, P2: ohne Zugang unverändert, Sprung

    @Test("P1: ohne Zugang, mit „Neu starten“ und bei Serienfolgen gibt es null Titelabrufe")
    func p1WithoutAccessFromStartAndSeriesNeverReadTheTitle() async throws {
        let foreign = try await foreignReading()
        struct Case { let access: Bool, kind: ChannelKind, policy: PlaybackResumePolicy, expected: [Double] }
        let cases = [
            Case(access: false, kind: .vod, policy: .automatic, expected: [42]),
            Case(access: true, kind: .vod, policy: .fromStart, expected: []),
            Case(access: true, kind: .series, policy: .automatic, expected: [42])
        ]
        for item in cases {
            let (access, kind, policy, expected) = (item.access, item.kind, item.policy, item.expected)
            let world = try makeWorld(foreign, kind: kind, policy: policy, access: access)
            let (run, engine) = try await start(world)
            engine.emit(.playing)
            await sessionWaitUntil("Erststart erledigt") { world.harness.model.progressTask != nil }
            #expect(engine.seekCalls == expected)
            #expect(world.control.readCalls == 0, "null Titelabrufe")
            engine.finishStateStream()
            await run.value
        }
    }

    @Test("P2: der Titelstand springt, das Ziel bleibt die Fassung der Sitzung, der Takt startet")
    func p2JumpsToTheTitleStand() async throws {
        let foreign = try await foreignReading()
        let world = try makeWorld(foreign)
        let (run, engine) = try await start(world)
        engine.emit(.playing)
        await sessionWaitUntil("Sprung") { engine.seekCalls.count == 1 }
        #expect(engine.seekCalls == [2400])
        #expect(world.harness.model.currentItem.streamID == "a", "der fremde Stand ist nie das Ziel")
        await sessionWaitUntil("Takt") { await tickerStarted(world.harness) }
        engine.finishStateStream()
        await run.value
    }

    // MARK: - P3 bis P11, T1: verworfene Erststarts über die echte Beobachtung

    enum Interference: CaseIterable, CustomTestStringConvertible {
        case displacement, newAttempt, engineSwap, closing, pipHandoff, parentalLock, cancellation
        var testDescription: String { String(describing: self) }
    }

    @Test("T1: ein an S-P verworfener Erststart beendet die Beobachtung — kein Sprung, kein Takt", arguments: Interference.allCases, [false, true])
    func t1DiscardedStartLeavesNoJumpAndNoTicker(interference: Interference, failure: Bool) async throws {
        let foreign = try await foreignReading()
        let world = try makeWorld(foreign)
        let hold = SessionTestSignal()
        world.control.plans = [.init(hold: hold, fails: failure)]
        let harness = world.harness
        let (run, engine) = try await start(world)
        engine.emit(.playing)
        await sessionWaitUntil("Leser angehalten") { world.control.readCalls == 1 }
        switch interference {
        case .displacement: _ = harness.model.commitDisplacement(PlaybackDisplacement(deviceName: "iPad", foreignStartedAt: .now))
        case .newAttempt: harness.model.prepareForNewPlaybackAttempt()
        case .engineSwap: harness.model.engine = FakePlaybackEngine()
        case .closing: harness.model.handleDisappear(isPiPActive: false)
        case .pipHandoff: harness.model.handleDisappear(isPiPActive: true)
        case .parentalLock: harness.model.terminateForParentalLock()
        case .cancellation: run.cancel()
        }
        await hold.open()
        await run.value
        #expect(engine.seekCalls.isEmpty, "kein Sprung")
        #expect(harness.model.progressTask == nil, "kein Takt für die abgelöste Engine")
        #expect(!(await tickerStarted(harness)))
    }

    @Test("T1: ein neuer Takt bleibt, wenn der alte Erststart verspätet verworfen wird")
    func t1ANewTickerSurvivesTheLateDiscard() async throws {
        let foreign = try await foreignReading()
        let world = try makeWorld(foreign)
        let hold = SessionTestSignal()
        world.control.plans = [.init(hold: hold)]
        let harness = world.harness
        let (run, first) = try await start(world)
        first.emit(.playing)
        await sessionWaitUntil("Leser angehalten") { world.control.readCalls == 1 }
        let second = Task { @MainActor in await harness.model.resolveAndLoad(isAutoplayEnabled: false) }
        await sessionWaitUntil("zweite Engine") { harness.factory.engines.count == 2 && harness.model.engine != nil }
        let engine = try #require(harness.factory.engines.last)
        engine.playbackTime = PlaybackTime(position: 0, duration: 6000)
        engine.emit(.playing)
        await sessionWaitUntil("neuer Takt") { harness.model.progressTask != nil }
        await hold.open()
        await run.value
        #expect(first.seekCalls.isEmpty)
        #expect(harness.model.progressTask != nil, "der alte Durchlauf lässt den neuen Takt unberührt")
        #expect(engine.seekCalls == [2400])
        engine.finishStateStream()
        await second.value
    }

    @Test("P10: ein eingefrorener Stand geht vor und wird genau einmal verbraucht, ohne Titelabruf")
    func p10FrozenStandWinsAndIsConsumedOnce() async throws {
        let foreign = try await foreignReading()
        let world = try makeWorld(foreign)
        let harness = world.harness
        let (run, engine) = try await start(world)
        engine.playbackTime = PlaybackTime(position: 700, duration: 6000)
        engine.emit(.playing)
        await sessionWaitUntil("erster Start") { engine.seekCalls.count == 1 }
        #expect(engine.seekCalls == [2400])
        _ = harness.model.commitDisplacement(PlaybackDisplacement(deviceName: "iPad", foreignStartedAt: .now))
        await run.value
        let readsBefore = world.control.readCalls
        let again = Task { @MainActor in await harness.model.resolveAndLoad(isAutoplayEnabled: false) }
        await sessionWaitUntil("zweite Engine") { harness.factory.engines.count == 2 && harness.model.engine != nil }
        let next = try #require(harness.factory.engines.last)
        next.playbackTime = PlaybackTime(position: 0, duration: 6000)
        next.emit(.playing)
        await sessionWaitUntil("eingefrorener Sprung") { next.seekCalls.count == 1 }
        #expect(next.seekCalls == [700])
        #expect(world.control.readCalls == readsBefore, "der eingefrorene Stand braucht keinen Titelabruf")
        #expect(harness.model.displacedResume == nil, "genau einmal verbraucht")
        next.finishStateStream()
        await again.value
    }

    // MARK: - P4, P5, P12, T3, T4: Stempel, Tor, Lesefehler
}

extension PlayerSessionTitleStartTests {
    @Test("P4/P5/T4: Sperr-, Katalogzähler und Tor-Generation (auch zu und wieder auf) entwerten den Fremdstand")
    func stampChangeDuringTheReadFallsBackToTheOwnStand() async throws {
        let foreign = try await foreignReading()
        for change in [0, 1, 2] {
            let world = try makeWorld(foreign)
            let hold = SessionTestSignal()
            world.control.plans = [.init(hold: hold)]
            let (run, engine) = try await start(world)
            engine.emit(.playing)
            await sessionWaitUntil("Leser angehalten") { world.control.readCalls == 1 }
            switch change {
            case 0: world.control.revision += 1
            case 1: world.control.catalogEpoch += 1
            default: world.control.gateGeneration += 1 // Tor zu und wieder auf, ohne Zwischenlesung
            }
            await hold.open()
            await sessionWaitUntil("eigener Stand") { engine.seekCalls.count == 1 }
            #expect(engine.seekCalls == [42], "der eigene Stand, nie der fremde")
            engine.finishStateStream()
            await run.value
        }
    }

    @Test("T3: Tor zu vor dem Erststart und während der Lesung — wörtlich der Basisweg")
    func t3ClosedGateIsTheBaseWay() async throws {
        let foreign = try await foreignReading()
        let closed = try makeWorld(foreign)
        closed.control.gateOpen = false
        let (run, engine) = try await start(closed)
        engine.emit(.playing)
        await sessionWaitUntil("Basissprung") { engine.seekCalls.count == 1 }
        #expect(engine.seekCalls == [42] && closed.control.readCalls == 0, "null Titelabrufe")
        engine.finishStateStream()
        await run.value

        let during = try makeWorld(foreign)
        let hold = SessionTestSignal()
        during.control.plans = [.init(hold: hold)]
        let (run2, engine2) = try await start(during)
        engine2.emit(.playing)
        await sessionWaitUntil("Leser angehalten") { during.control.readCalls == 1 }
        during.control.gateOpen = false
        await hold.open()
        await sessionWaitUntil("Basissprung") { engine2.seekCalls.count == 1 }
        #expect(engine2.seekCalls == [42])
        engine2.finishStateStream()
        await run2.value
    }

    @Test("P12: ein Lesefehler heißt kein Fortsetzen, der Takt startet trotzdem")
    func p12ReadFailureMeansNoResume() async throws {
        let foreign = try await foreignReading()
        let world = try makeWorld(foreign)
        world.control.plans = [.init(fails: true)]
        let (run, engine) = try await start(world)
        engine.emit(.playing)
        await sessionWaitUntil("Takt") { world.harness.model.progressTask != nil }
        #expect(engine.seekCalls.isEmpty)
        engine.finishStateStream()
        await run.value
    }

    // MARK: - P13, T2: Länge, unbekannte Dauer, hinter dem Ende, Rückfall

    @Test("P13/T2: abweichende oder unbekannte Länge und eine Position hinter dem Ende fallen auf den eigenen Stand zurück")
    func lengthDeviationUnknownDurationAndPastTheEndFallBack() async throws {
        let foreign = try await foreignReading()
        let cases: [(duration: Double?, expected: [Double])] = [(9000, [300]), (nil, [300]), (2000, [300]), (6000, [2400])]
        for (duration, expected) in cases {
            let world = try makeWorld(foreign)
            let (run, engine) = try await start(world, duration: duration)
            engine.emit(.playing)
            await sessionWaitUntil("Sprung") { engine.seekCalls.count == 1 }
            #expect(engine.seekCalls == expected)
            engine.finishStateStream()
            await run.value
        }
    }

    @Test("Gesehen und eigener Stand: kein Sprung beziehungsweise der Basisleser")
    func seenMeansNoJumpAndOwnReadsTheBase() async throws {
        let seen = try makeWorld(TitleStandReading(title: .seen, ownSnapshot: nil))
        let (run, engine) = try await start(seen)
        engine.emit(.playing)
        await sessionWaitUntil("Takt") { seen.harness.model.progressTask != nil }
        #expect(engine.seekCalls.isEmpty)
        engine.finishStateStream()
        await run.value
        let own = try makeWorld(.own)
        let (run2, engine2) = try await start(own)
        engine2.emit(.playing)
        await sessionWaitUntil("Basissprung") { engine2.seekCalls.count == 1 }
        #expect(engine2.seekCalls == [42])
        engine2.finishStateStream()
        await run2.value
    }
    // MARK: - T5: Der Sprung gilt als Fortschritt von B (hier: der Fassung der Sitzung)

    private func row(_ harness: SessionHarness) throws -> WatchProgress? {
        try ModelContext(harness.container).fetch(FetchDescriptor<WatchProgress>()).first {
            $0.streamID == "a" && $0.positionSeconds > 1000
        }
    }

    @Test("T5: nach bestätigter Landung schreibt der Takt die übernommene Stelle als eigene Zeile")
    func t5TickerWritesTheJumpAsOwnProgress() async throws {
        let foreign = try await foreignReading()
        let world = try makeWorld(foreign, ownPosition: nil)
        await world.harness.sleeper.enableStepping()
        let (run, engine) = try await start(world)
        engine.emit(.playing)
        await sessionWaitUntil("Sprung") { engine.seekCalls == [2400] }
        engine.playbackTime = PlaybackTime(position: 2410, duration: 6000)
        await sessionWaitUntil("Takt wartet") { await world.harness.sleeper.pendingDurations.contains(.seconds(10)) }
        await world.harness.sleeper.advance()
        await sessionWaitUntil("Zeile geschrieben") { (try? row(world.harness)) != nil }
        #expect(try row(world.harness)?.positionSeconds == 2410)
        engine.finishStateStream()
        await run.value
    }

    @Test("T5: sofortiges Schließen vor bestätigter Landung schreibt nichts, nach der Landung die Stelle")
    func t5ClosingBeforeAndAfterTheLanding() async throws {
        let foreign = try await foreignReading()
        for landed in [false, true] {
            let world = try makeWorld(foreign, ownPosition: nil)
            let (run, engine) = try await start(world)
            engine.emit(.playing)
            await sessionWaitUntil("Sprung") { engine.seekCalls == [2400] }
            engine.withholdsProgressEvidence = !landed
            engine.playbackTime = PlaybackTime(position: 2400, duration: 6000)
            world.harness.model.handleDisappear(isPiPActive: false)
            await run.value
            await sessionDrain()
            if landed {
                await sessionWaitUntil("Abschlusssicherung") { (try? row(world.harness)) != nil }
                #expect(try row(world.harness)?.positionSeconds == 2400)
            } else {
                #expect(try row(world.harness) == nil, "ohne Beleg bleibt der gespeicherte Stand")
            }
        }
    }
}
