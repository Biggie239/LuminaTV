import Foundation
import Testing
import IPTVDownloads
import IPTVModels
import IPTVPlayback
import IPTVSync
@testable import IPTVPlayerSession

/// Hilfs-Engine für F8: verwirft den eigenen Start genau nach `makeEngine`/`load`/`play`, vor der Übernahme.
@MainActor
private final class RevokingOnPlayEngine: FakePlaybackEngine {
    var onPlay: (() -> Void)?

    override func play() {
        super.play()
        onPlay?()
    }
}

/// B-931: Widerrufbare Startfreigabe für Filme und Live.
/// Jeder F-Test (F1–F9) scheitert auf dem Stand vor der Umsetzung und belegt einen Weg, auf dem die Schutzbedingung
/// „Portwirkung und Zustandsänderung nur solange der Start aktuell ist“ brach. R1 und R2 sichern die Regressionen.
@MainActor
@Suite("PlayerSessionModel – Startfreigabe für Filme und Live (B-931)")
struct PlayerSessionUnboundStartPermitTests {

    private static let account = "konto"

    private static func foreignDownload() -> PlaybackStartAssessment {
        PlaybackStartAssessment(
            limit: .single(account: account), ownHoldCount: 0, transfer: nil,
            foreign: .init(kind: .download, deviceName: "iPad")
        )
    }

    /// Baut eine frische Film- oder Live-Sitzung ohne laufenden Versuch.
    private static func makeHarness(streamID: String, kind: ChannelKind) throws -> SessionHarness {
        let source = makeSessionSource()
        let item = sessionItem(streamID: streamID, title: streamID, kind: kind, sourceID: source.id)
        let harness = try SessionHarness(item: item, source: source)
        try seedSessionSource(source, in: harness.container)
        return harness
    }

    // MARK: - F1–F9

    @Test("F1) Film: Auskunft hängt, retryPlayback — kein Effekt, kein Erwerb, keine Vorfahrtbitte")
    func filmRetryWhileAssessmentInFlightPreventsAllPortEffects() async throws {
        let harness = try Self.makeHarness(streamID: "f1-film", kind: .vod)
        let holder = harness.sourceHolder
        let gate = SessionTestSignal()
        await holder.setAssessment(Self.foreignDownload())
        await holder.setYieldOutcome(.granted)
        await holder.holdNextAssessment(at: gate)
        let model = harness.model

        let run = Task { @MainActor in await model.resolveAndLoad(isAutoplayEnabled: false) }
        await sessionWaitUntil("Auskunft läuft") { await holder.assessCalls == 1 }
        model.retryPlayback()
        await gate.open()
        await sessionDrain()

        #expect(await holder.assessEffects.isEmpty)
        #expect(await holder.yieldCalls.isEmpty)
        #expect(await holder.yieldEffects.isEmpty)
        #expect(await holder.beginCalls.isEmpty)
        #expect(await holder.beginEffects.isEmpty)
        #expect(harness.factory.engines.isEmpty)

        for engine in harness.factory.engines { engine.finishStateStream() }
        await run.value
    }

    @Test("F2) Film: Auskunft hängt, Schließen — kein Effekt, kein Erwerb, keine Vorfahrtbitte")
    func filmDisappearWhileAssessmentInFlightPreventsAllPortEffects() async throws {
        let harness = try Self.makeHarness(streamID: "f2-film", kind: .vod)
        let holder = harness.sourceHolder
        let gate = SessionTestSignal()
        await holder.setAssessment(Self.foreignDownload())
        await holder.setYieldOutcome(.granted)
        await holder.holdNextAssessment(at: gate)
        let model = harness.model
        model.handleAppear()

        let run = Task { @MainActor in await model.resolveAndLoad(isAutoplayEnabled: false) }
        await sessionWaitUntil("Auskunft läuft") { await holder.assessCalls == 1 }
        model.handleDisappear(isPiPActive: false)
        await gate.open()
        await sessionDrain()

        #expect(await holder.assessEffects.isEmpty)
        #expect(await holder.yieldCalls.isEmpty)
        #expect(await holder.yieldEffects.isEmpty)
        #expect(await holder.beginCalls.isEmpty)
        #expect(await holder.beginEffects.isEmpty)
        #expect(harness.factory.engines.isEmpty)

        for engine in harness.factory.engines { engine.finishStateStream() }
        await run.value
    }

    @Test("F5) Live: Archiv-Übergang während eines hängenden Erwerbs widerruft die Freigabe sofort")
    func liveArchiveTransitionWhileHoldInFlightRevokesPermitSynchronously() async throws {
        let fixture = try ArchiveFixture()
        let holder = fixture.harness.sourceHolder
        await holder.setGrants(false)
        _ = try await fixture.startLive()
        let beforeEffects = await holder.beginEffects.count

        let gate = SessionTestSignal()
        await holder.setGrants(true)
        await holder.setNextBeginGate(gate)
        fixture.model.startCurrentProgrammeFromBeginning()
        fixture.pump()

        await sessionWaitUntil("Archiv-Erwerb hängt") { await holder.beginCalls.count == 2 }
        let permit = try #require(await holder.beginPermits.last)

        fixture.model.returnToLive()

        #expect(!permit.isValid, "beginArchiveTransition muss die Freigabe sofort widerrufen.")
        await gate.open()
        await sessionDrain()

        #expect(await holder.beginEffects.count == beforeEffects)
        #expect(fixture.harness.factory.engines.count == 1)

        await fixture.finish()
    }

    @Test("F6) Film: bloßer Task-Abbruch während der Auskunft — Freigabe ungültig, kein Erwerb")
    func filmTaskCancelDuringAssessmentRevokesPermit() async throws {
        let harness = try Self.makeHarness(streamID: "f6-film", kind: .vod)
        let holder = harness.sourceHolder
        let gate = SessionTestSignal()
        await holder.holdNextAssessment(at: gate)
        let model = harness.model

        let run = Task { @MainActor in await model.resolveAndLoad(isAutoplayEnabled: false) }
        await sessionWaitUntil("Auskunft läuft") { await holder.assessCalls == 1 }
        let permit = try #require(await holder.assessPermits.last)

        run.cancel()
        await gate.open()
        await sessionDrain()

        #expect(!permit.isValid)
        #expect(await holder.assessEffects.isEmpty)
        #expect(await holder.beginCalls.isEmpty)
        #expect(harness.factory.engines.isEmpty)

        for engine in harness.factory.engines { engine.finishStateStream() }
        await run.value
    }

    @Test("F7) Film: Auflösung scheitert nach Retry — Phase bleibt beim neuen Versuch")
    func filmResolveFailureAfterRetryDoesNotFailPhase() async throws {
        let harness = try Self.makeHarness(streamID: "f7-film", kind: .vod)
        let gate = SessionTestSignal()
        await harness.resolver.setGate(gate)
        await harness.resolver.setResult(.failure(.invalidSource))
        let model = harness.model

        let first = Task { @MainActor in await model.resolveAndLoad(isAutoplayEnabled: false) }
        await sessionWaitUntil("Auflösung läuft") { await harness.resolver.calls.count == 1 }
        model.retryPlayback()
        await gate.open()
        await first.value
        await sessionDrain()

        #expect(!isFailed(model.phase), "Ein verworfener Auflösungsfehler darf die Phase nicht auf Fehler setzen.")
        #expect(harness.factory.engines.isEmpty)
    }

    @Test("F8) Film: Engine gebaut, dann verworfen — abgebaut, nicht übernommen")
    func filmBuiltEngineAfterRevocationIsTornDownAndNotAdopted() async throws {
        let harness = try Self.makeHarness(streamID: "f8-film", kind: .vod)
        let model = harness.model
        let built = RevokingOnPlayEngine()
        built.onPlay = { [weak model] in model?.retryPlayback() }
        harness.factory.customEngines = [built]

        let run = Task { @MainActor in await model.resolveAndLoad(isAutoplayEnabled: false) }
        await sessionWaitUntil("Engine wurde gebaut und gestartet") { built.playCount == 1 }
        await sessionDrain()

        #expect(built.teardownCount == 1, "Die gebaute Engine eines verworfenen Starts muss abgebaut werden.")
        #expect(model.engine == nil, "Die gebaute Engine eines verworfenen Starts darf nicht übernommen werden.")

        built.finishStateStream()
        await run.value
    }

    @Test("F9) Film: Erwerb meldet false nach Widerruf — kein Start ohne Sperre")
    func filmRefusedHoldAfterRevocationDoesNotStartWithoutHold() async throws {
        let harness = try Self.makeHarness(streamID: "f9-film", kind: .vod)
        let holder = harness.sourceHolder
        let gate = SessionTestSignal()
        await holder.setGrants(false)
        await holder.setNextBeginGate(gate)
        let model = harness.model

        let run = Task { @MainActor in await model.resolveAndLoad(isAutoplayEnabled: false) }
        await sessionWaitUntil("Erwerb läuft") { await holder.beginCalls.count == 1 }
        model.retryPlayback()
        await gate.open()
        await sessionDrain()

        #expect(harness.factory.engines.isEmpty, "Ein nach Widerruf abgelehnter Erwerb darf nicht ohne Sperre starten.")
        #expect(model.engine == nil)

        for engine in harness.factory.engines { engine.finishStateStream() }
        await run.value
    }

    // MARK: - R1, R2

    @Test("R1) Film: ersetzter Versuch läuft aus und widerruft nie die Quelle des neuen")
    func filmFinishingReplacedAttemptNeverRevokesNewPermit() async throws {
        let session = try await SegmentSession.start(kind: .vod, withAccess: false, answer: nil, holderGrants: false)
        await sessionWaitUntil("erster Versuch spielt") { session.model.didBeginPlayback }
        let holder = session.harness.sourceHolder
        await holder.setGrants(true)
        let model = session.model

        let second = Task { @MainActor in await model.resolveAndLoad(isAutoplayEnabled: false) }
        await sessionWaitUntil("zweiter Versuch übernimmt Engine") {
            session.harness.factory.engines.count == 2 && model.engine === session.harness.factory.engines[1]
        }
        // Der erste Versuch läuft jetzt durch `finishAttemptProgress` aus.
        await session.run.value
        await sessionDrain()

        let secondPermit = try #require(await holder.beginPermits.last)
        #expect(secondPermit.isValid, "Der Auslauf des ersetzten Versuchs darf die neue Freigabe nicht widerrufen.")

        session.harness.factory.engines[1].finishStateStream()
        await second.value
    }

    /// Ein In-Place-Zap wechselt den Versuch, verwirft den Start aber nicht (dieselbe Engine, dieselbe
    /// Sperre). Seine Freigabe muss gültig bleiben, sonst lehnt der App-Adapter eine noch ausstehende Präsenzbuchung ab.
    @Test("R2) Live: In-Place-Zap bleibt spielfähig und lässt die Freigabe des übernommenen Starts gültig")
    func liveInPlaceZapRemainsPlayableAfterPermitRevocation() async throws {
        let session = try await SegmentSession.start(kind: .live, withAccess: false, answer: nil, holderGrants: true)
        await sessionWaitUntil("Live spielt") { session.model.didBeginPlayback }
        let model = session.model
        let oldPermit = try #require(await session.harness.sourceHolder.beginPermits.last)

        let media = model.playbackMediaItem(
            for: URL(string: "https://example.invalid/live/202.ts")!, requestHints: nil
        )
        _ = model.beginInPlaceZap(with: session.engine, mediaItem: media)
        session.engine.emit(.playing)
        await sessionDrain()

        #expect(oldPermit.isValid, "Der übernommene Start ist nicht verworfen: seine Freigabe gilt weiter.")
        #expect(model.engine === session.engine)
        #expect(model.playbackState == .playing)
        if case .playing = model.phase {
            // Erwartet: Sitzung bleibt spielfähig.
        } else {
            Issue.record("Phase nach In-Place-Zap sollte .playing sein, war \(model.phase)")
        }
        #expect(session.engine.loadCalls.last?.url == media.url)

        await session.finish()
    }
}
