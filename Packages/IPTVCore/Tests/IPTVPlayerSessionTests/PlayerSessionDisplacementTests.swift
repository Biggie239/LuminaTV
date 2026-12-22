import Foundation
import Testing
import IPTVDownloads
import IPTVModels
import IPTVPlayback
import IPTVSync
@testable import IPTVPlayerSession

/// B-860 PR 2c: Ein anderes Gerät spielt das Konto mit Vorfahrt — der Player gibt seinen Zugang auf
/// und startet nie von selbst neu (P8–P13). Der Verdrängungsstrom ist steuerbar (`FakeSourceHolder`).
@MainActor
@Suite("PlayerSessionModel – Verdrängung durch ein anderes Gerät")
struct PlayerSessionDisplacementTests {
    static let foreign = PlaybackDisplacement(
        deviceName: "iPad", foreignStartedAt: Date(timeIntervalSince1970: 2_000_000)
    )

    func isDisplaced(_ model: PlayerSessionModel) -> Bool {
        if case .displaced = model.phase { return true }
        return false
    }

    func isResolving(_ model: PlayerSessionModel) -> Bool {
        if case .resolving = model.phase { return true }
        return false
    }

    struct PlayingSession {
        let harness: SessionHarness
        let source: SourceSnapshot
        let run: Task<Void, Never>
    }

    func makePlayingHarness(
        kind: ChannelKind = .vod, resumePolicy: PlaybackResumePolicy = .automatic
    ) async throws -> PlayingSession {
        let source = makeSessionSource()
        let harness = try SessionHarness(
            item: sessionItem(kind: kind, sourceID: source.id), source: source, resumePolicy: resumePolicy
        )
        try seedSessionSource(source, in: harness.container)
        let run = Task { @MainActor in
            await harness.model.resolveAndLoad(isAutoplayEnabled: false)
        }
        await sessionWaitUntil("Engine läuft und die Verdrängung ist abonniert") {
            guard harness.model.engine != nil else { return false }
            return await harness.sourceHolder.displacementSubscriptions.count == 1
        }
        return PlayingSession(harness: harness, source: source, run: run)
    }

    @Test("P8: eine Verdrängung baut die Engine ab, beendet die Sperre und baut keine neue Engine")
    func aDisplacementTearsDownTheEngineEndsTheHoldAndBuildsNoNewEngine() async throws {
        let playing = try await makePlayingHarness()
        let harness = playing.harness
        let source = playing.source
        let run = playing.run
        await harness.sourceHolder.sendDisplacement(Self.foreign)
        await sessionWaitUntil("Phase wechselt auf verdrängt") { isDisplaced(harness.model) }
        await run.value

        #expect(harness.model.engine == nil)
        #expect(harness.factory.engines[0].teardownCount == 1)
        #expect(harness.model.activePlaybackLease == nil)
        #expect(await harness.sourceHolder.endCalls == [source.id])
        await sessionDrain()
        #expect(harness.factory.makeCalls.count == 1, "Nach der Verdrängung entsteht nie von selbst eine Engine.")
        #expect(await harness.sourceHolder.beginCalls == [source.id])
        guard case let .displaced(shown) = harness.model.phase else {
            Issue.record("Phase ist nicht verdrängt")
            return
        }
        #expect(shown == Self.foreign)
        #expect(harness.model.phase.logToken == "displaced")
    }

    @Test("P9: „Hier weiterschauen“ ist ein neuer Start mit neuer Sperre und automatischer Fortsetzung")
    func resumeHereStartsAFreshAttemptWithANewHold() async throws {
        let playing = try await makePlayingHarness(resumePolicy: .fromStart)
        let harness = playing.harness
        let source = playing.source
        let run = playing.run
        await harness.sourceHolder.sendDisplacement(Self.foreign)
        await sessionWaitUntil("Phase wechselt auf verdrängt") { isDisplaced(harness.model) }
        await run.value
        let attemptBefore = harness.model.resolveAttempt

        harness.model.resumeHereAfterDisplacement()
        #expect(isResolving(harness.model))
        #expect(harness.model.resolveAttempt == attemptBefore + 1)
        #expect(harness.model.activeResumePolicy == .automatic)

        let second = Task { @MainActor in
            await harness.model.resolveAndLoad(isAutoplayEnabled: false)
        }
        await sessionWaitUntil("Zweite Engine spielt") {
            harness.factory.engines.count == 2 && harness.model.engine != nil
        }
        #expect(await harness.sourceHolder.beginCalls == [source.id, source.id])
        #expect(await harness.sourceHolder.endCalls == [source.id])
        harness.factory.engines[1].finishStateStream()
        await second.value
        #expect(await harness.sourceHolder.endCalls == [source.id, source.id])
    }

    @Test("P10: eine späte Verdrängung nach Versuchsende oder in .resolving wirkt nicht")
    func aDisplacementForAFinishedOrNotYetPlayingAttemptIsIgnored() async throws {
        // Versuch beendet: Der Strom ist abbestellt, die Meldung trifft ins Leere.
        let playing = try await makePlayingHarness()
        let harness = playing.harness
        let run = playing.run
        harness.factory.engines[0].finishStateStream()
        await run.value
        await harness.sourceHolder.sendDisplacement(Self.foreign, toSubscription: 0)
        await sessionDrain()
        #expect(!isDisplaced(harness.model))
        #expect(harness.factory.engines[0].teardownCount == 0)

        // Neuer Versuch noch nicht spielend (Auflösung hängt): die alte Meldung bleibt wirkungslos.
        let gate = SessionTestSignal()
        await harness.resolver.setGate(gate)
        harness.model.retryPlayback()
        await sessionWaitUntil("Neuer Versuch ist angefordert") { harness.model.resolveAttempt == 1 }
        let second = Task { @MainActor in
            await harness.model.resolveAndLoad(isAutoplayEnabled: false)
        }
        await sessionWaitUntil("Neuer Versuch löst auf") { isResolving(harness.model) }
        await harness.sourceHolder.sendDisplacement(Self.foreign, toSubscription: 0)
        await sessionDrain()
        #expect(isResolving(harness.model))
        #expect(harness.factory.engines.count == 1)
        await gate.open()
        await sessionWaitUntil("Zweite Engine spielt") { harness.model.engine != nil }
        harness.factory.engines[1].finishStateStream()
        await second.value
    }

    @Test("P11: Zappen mit Neuaufbau behält die Sperre und abonniert die Verdrängung neu")
    func aZapRebuildKeepsTheHoldAndResubscribesToDisplacements() async throws {
        let playing = try await makePlayingHarness()
        let harness = playing.harness
        let source = playing.source
        let first = playing.run
        let second = Task { @MainActor in
            await harness.model.resolveAndLoad(isAutoplayEnabled: false)
        }
        await sessionWaitUntil("Zweite Engine spielt") {
            harness.factory.engines.count == 2 && harness.model.engine != nil
        }
        await first.value
        #expect(await harness.sourceHolder.beginCalls == [source.id])
        #expect(await harness.sourceHolder.endCalls.isEmpty)
        #expect(await harness.sourceHolder.displacementSubscriptions.count == 2)

        // Die Meldung des alten Abonnements zählt nicht, die des neuen schon.
        await harness.sourceHolder.sendDisplacement(Self.foreign, toSubscription: 0)
        await sessionDrain()
        #expect(!isDisplaced(harness.model))
        await harness.sourceHolder.sendDisplacement(Self.foreign, toSubscription: 1)
        await sessionWaitUntil("Phase wechselt auf verdrängt") { isDisplaced(harness.model) }
        await second.value
        #expect(await harness.sourceHolder.endCalls == [source.id])
        #expect(harness.factory.makeCalls.count == 2)
    }

    @Test("P12: Verschwinden im Dialog meldet das Ende genau einmal und gibt nichts doppelt frei")
    func disappearingWhileDisplacedEndsPresenceOnceAndReleasesNothingTwice() async throws {
        let playing = try await makePlayingHarness()
        let harness = playing.harness
        let source = playing.source
        let run = playing.run
        await harness.sourceHolder.sendDisplacement(Self.foreign)
        await sessionWaitUntil("Phase wechselt auf verdrängt") { isDisplaced(harness.model) }
        await run.value

        harness.model.handleDisappear(isPiPActive: false)
        await sessionDrain()
        #expect(harness.callbacks.presenceEndedCount == 1)
        #expect(await harness.sourceHolder.endCalls == [source.id])
    }

    @Test("P13: ein aufgehobener Verdränger setzt die Wiedergabe nicht von selbst fort")
    func aClearedDisplacementDoesNotResumePlaybackByItself() async throws {
        let playing = try await makePlayingHarness()
        let harness = playing.harness
        let run = playing.run
        await harness.sourceHolder.sendDisplacement(Self.foreign)
        await sessionWaitUntil("Phase wechselt auf verdrängt") { isDisplaced(harness.model) }
        await run.value

        await harness.sourceHolder.sendDisplacement(nil, toSubscription: 0)
        await sessionDrain()
        #expect(isDisplaced(harness.model))
        #expect(harness.model.engine == nil)
        #expect(harness.factory.makeCalls.count == 1)
        #expect(await harness.sourceHolder.beginCalls.count == 1)
    }

    @Test("Schließen im Dialog beendet den Player über den bekannten Weg")
    func dismissingTheDisplacementDialogClosesThePlayer() async throws {
        let playing = try await makePlayingHarness()
        let harness = playing.harness
        let run = playing.run
        await harness.sourceHolder.sendDisplacement(Self.foreign)
        await sessionWaitUntil("Phase wechselt auf verdrängt") { isDisplaced(harness.model) }
        await run.value

        harness.model.dismissDisplacement()
        #expect(harness.callbacks.count == 1)
    }
}
