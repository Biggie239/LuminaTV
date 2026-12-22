import Foundation
import Testing
import IPTVDownloads
import IPTVModels
import IPTVPlayback
import IPTVSync
@testable import IPTVPlayerSession

/// B-863 „Warten auf den Anbieter“: Bei Grenze 1 ersetzt ein sichtbarer Wartezustand das endlose Laden.
/// Die Zeit steuert der Einzelschritt-Schläfer (`SessionTestSleeper.advance()`), nicht die Wanduhr.
///
/// Namensliste (Nummern wie im Entwurf 3e):
/// 1. `providerWait_armsAfter15sWithoutFirstFrame_single`
/// 2. `providerWait_notArmed_unknownOrMultiple`
/// 3. `providerWait_notArmed_live_localFile_pipRestore`
/// 4. `providerWait_disarmedByFirstPlaying`
/// 5. `providerWait_retryAfter45s_rebuildsWithoutResolveOrAssessment`
/// 6. `providerWait_successOnRetry`
/// 7. `providerWait_expiresAfterSeventhStart`
/// 8. `providerWait_cancelDismissesAndReleasesHold`
/// 9. `providerWait_displacementDuringWait_winsAndStopsRetries`
/// 10. `providerWait_earlyFailureAtSingle_entersWait`, `providerWait_failureAfterFirstFrame_staysFailed`,
///     `providerWait_earlyFailureAtUnknownLimit_staysFailed`; die Titelnachfrage (B-966) in
///     `PlayerSessionProviderWaitTitleCheckTests.swift`
/// 11. `providerWait_noRebuildWhileBackground`
@MainActor
@Suite("PlayerSessionModel – Warten auf den Anbieter (B-863)")
struct PlayerSessionProviderWaitTests {
    static let single = PlaybackStartAssessment(limit: .single(account: "konto"), ownHoldCount: 0, transfer: nil)
    static let probeWindow = Duration.seconds(15)
    static let retryDelay = Duration.seconds(45)

    @Test("1: ohne erstes Bild nach 15 s baut Grenze 1 die Engine ab und wartet")
    func providerWait_armsAfter15sWithoutFirstFrame_single() async throws {
        let running = try await start()
        let harness = running.harness
        await letWindowExpire(running, expecting: 1)

        #expect(harness.model.engine == nil)
        #expect(harness.factory.engines[0].teardownCount == 1)
        #expect(harness.model.playbackState == .idle)
        #expect(await harness.sleeper.calls == [Self.probeWindow, Self.retryDelay])
        #expect(await harness.sourceHolder.endCalls.isEmpty, "Die Sperre bleibt im Warten.")
        #expect(harness.model.activePlaybackLease != nil)
        guard case let .waitingForProvider(wait) = harness.model.phase else {
            Issue.record("Phase ist nicht Warten")
            return
        }
        #expect(wait.nextAttemptNumber == 2)
        #expect(wait.totalStarts == 7)
        #expect(harness.model.phase.logToken == "waitingForProvider")
        running.run.cancel()
        await running.run.value
    }

    @Test("2: bei unbekannter oder mehrfacher Grenze bleibt alles wie heute", arguments: [ConnectionLimit.unknown, .multiple])
    func providerWait_notArmed_unknownOrMultiple(limit: ConnectionLimit) async throws {
        let assessment = PlaybackStartAssessment(limit: limit, ownHoldCount: 0, transfer: nil)
        let running = try await start(assessment: assessment)
        await sessionDrain()

        #expect(await running.harness.sleeper.calls.isEmpty, "Keine 15-s-Wache.")
        #expect(isPlaying(running.harness.model))
        #expect(running.harness.factory.engines.count == 1)
        running.run.cancel()
        await running.run.value
    }

    enum Excluded: CaseIterable { case live, localFile, pipRestore }

    @Test("3: Live, lokale Datei und PiP-Rückkehr bekommen keine 15-s-Wache", arguments: Excluded.allCases)
    func providerWait_notArmed_live_localFile_pipRestore(scenario: Excluded) async throws {
        let source = makeSessionSource()
        let sleeperCalls: [Duration]
        let harness: SessionHarness
        switch scenario {
        case .live:
            harness = try SessionHarness(item: sessionItem(kind: .live, sourceID: source.id), source: source)
        case .localFile:
            harness = try SessionHarness(
                item: sessionItem(kind: .vod, sourceID: source.id, localDownloadID: UUID()), source: source
            )
            await harness.leaseProvider.setDefaultOutcome(.acquired(URL(string: "file:///tmp/offline.mp4")!))
        case .pipRestore:
            let restored = FakePlaybackEngine(initialState: .paused, emitInitialState: true)
            harness = try SessionHarness(
                item: sessionItem(kind: .vod, sourceID: source.id), source: source,
                resumeSession: .init(engine: restored, downloadLease: nil)
            )
        }
        try seedSessionSource(source, in: harness.container)
        await harness.sourceHolder.setAssessment(Self.single)
        await harness.sleeper.enableStepping()
        let run = Task { @MainActor in await harness.model.resolveAndLoad(isAutoplayEnabled: false) }
        await sessionWaitUntil("Engine läuft") { harness.model.engine != nil }
        await sessionDrain()
        sleeperCalls = await harness.sleeper.calls

        // Andere Schläfe (7-s-Zaun, Fortschrittstakt der Rückkehr) sind erlaubt, nur die 15-s-Wache nicht.
        #expect(!sleeperCalls.contains(Self.probeWindow))
        if scenario == .live {
            #expect(sleeperCalls.contains(LiveStreamStartupFailurePolicy.timeout), "Der bestehende 7-s-Zaun bleibt.")
        }
        #expect(isPlaying(harness.model))
        run.cancel()
        harness.model.handleDisappear(isPiPActive: false)
        await run.value
    }

    @Test("4: das erste Bild entwaffnet die Wache")
    func providerWait_disarmedByFirstPlaying() async throws {
        let running = try await start()
        let harness = running.harness
        harness.factory.engines[0].emit(.playing)
        await sessionWaitUntil("Fortschrittstakt läuft") { harness.model.progressTask != nil }
        // Wäre die Wache noch scharf, wäre sie der älteste Schlaf und liefe hiermit ab.
        await harness.sleeper.advance()
        await sessionDrain()

        #expect(isPlaying(harness.model))
        #expect(harness.factory.engines[0].teardownCount == 0)
        #expect(harness.factory.engines.count == 1)
        running.run.cancel()
        await running.run.value
    }

    @Test("5: nach 45 s entsteht eine neue Engine ohne neue Auflösung und ohne neue Auskunft")
    func providerWait_retryAfter45s_rebuildsWithoutResolveOrAssessment() async throws {
        let running = try await start()
        let harness = running.harness
        let attemptBefore = harness.model.playbackAttemptID
        let resolveAttemptBefore = harness.model.resolveAttempt
        await letWindowExpire(running, expecting: 1)
        await letRetryDelayExpire(running, engineCount: 2)
        await sessionWaitUntil("Wache der zweiten Runde schläft") { await harness.sleeper.calls.count == 3 }

        #expect(harness.factory.makeCalls.count == 2)
        #expect(await harness.resolver.calls.count == 1)
        #expect(await harness.sourceHolder.assessCalls == 1)
        #expect(await harness.sourceHolder.beginCalls.count == 1)
        #expect(await harness.sleeper.calls == [Self.probeWindow, Self.retryDelay, Self.probeWindow])
        #expect(harness.model.playbackAttemptID == attemptBefore)
        #expect(harness.model.resolveAttempt == resolveAttemptBefore)
        #expect(harness.factory.engines[1].loadCalls.count == 1)
        #expect(harness.factory.engines[1].playCount == 1)
        #expect(harness.factory.makeCalls[1].url == harness.factory.makeCalls[0].url)
        #expect(isPlaying(harness.model))
        running.run.cancel()
        await running.run.value
    }

    @Test("6: kommt beim Neuversuch ein Bild, läuft der Film mit derselben Sperre weiter")
    func providerWait_successOnRetry() async throws {
        let running = try await start()
        let harness = running.harness
        await letWindowExpire(running, expecting: 1)
        let leaseBefore = harness.model.activePlaybackLease
        await letRetryDelayExpire(running, engineCount: 2)
        harness.factory.engines[1].emit(.playing)
        await sessionWaitUntil("Fortschrittstakt läuft") { harness.model.progressTask != nil }

        #expect(isPlaying(harness.model))
        #expect(harness.model.playbackState == .playing)
        #expect(harness.model.activePlaybackLease === leaseBefore)
        #expect(await harness.sourceHolder.endCalls.isEmpty)
        #expect(await harness.sourceHolder.beginCalls.count == 1)
        harness.factory.engines[1].finishStateStream()
        await settle(running)
        #expect(await harness.sourceHolder.endCalls == [running.source.id], "Ein Freigabepunkt, einmal.")
    }

    @Test("7: nach dem siebten Start ohne Bild läuft der Zugang ab")
    func providerWait_expiresAfterSeventhStart() async throws {
        let running = try await start()
        let harness = running.harness
        for round in 1...6 {
            await letWindowExpire(running, expecting: round)
            await letRetryDelayExpire(running, engineCount: round + 1)
        }
        await harness.sleeper.advance()
        await sessionWaitUntil("Ablauf nach dem siebten Start") { isStillBlocked(harness.model) }
        await settle(running)

        #expect(harness.factory.makeCalls.count == 7)
        #expect(harness.factory.engines.allSatisfy { $0.teardownCount == 1 })
        #expect(await harness.sourceHolder.endCalls == [running.source.id])
        #expect(await harness.sourceHolder.assessCalls == 1)
        let calls = await harness.sleeper.calls
        #expect(calls.filter { $0 == Self.probeWindow }.count == 7)
        #expect(calls.filter { $0 == Self.retryDelay }.count == 6)
        #expect(harness.model.engine == nil)
        #expect(harness.model.activePlaybackLease == nil)
    }

    @Test("8: Abbrechen schließt den Player, und das Verlassen gibt die Sperre frei")
    func providerWait_cancelDismissesAndReleasesHold() async throws {
        let running = try await start()
        let harness = running.harness
        await letWindowExpire(running, expecting: 1)

        harness.model.cancelProviderWait()
        #expect(harness.callbacks.count == 1)

        // Die Präsentation verschwindet: Der Task des Versuchs wird abgebrochen, das Modell räumt ab.
        running.run.cancel()
        harness.model.handleDisappear(isPiPActive: false)
        await running.run.value

        #expect(await harness.sourceHolder.endCalls == [running.source.id])
        #expect(harness.callbacks.presenceEndedCount == 1)
        #expect(harness.factory.makeCalls.count == 1, "Nach dem Abbrechen entsteht keine Engine mehr.")
    }

    @Test("9: eine Verdrängung im Warten gewinnt und beendet die Neuversuche")
    func providerWait_displacementDuringWait_winsAndStopsRetries() async throws {
        let running = try await start()
        let harness = running.harness
        await letWindowExpire(running, expecting: 1)

        await harness.sourceHolder.sendDisplacement(PlayerSessionDisplacementTests.foreign)
        await sessionWaitUntil("Phase wechselt auf verdrängt") {
            if case .displaced = harness.model.phase { return true }
            return false
        }
        // B-865: Die Phase wechselt in `commitDisplacement` ohne `await`; die Freigabe folgt erst über den
        // Sprung zum Halter-Actor. Wer sofort liest, sieht sie in rund 10 % der Läufe noch nicht.
        await sessionWaitUntil("Die Sperre ist frei") {
            await harness.sourceHolder.endCalls == [running.source.id]
        }
        #expect(await harness.sourceHolder.endCalls == [running.source.id], "Die Sperre ist sofort frei.")
        #expect(harness.model.activePlaybackLease == nil)

        await harness.sleeper.advance()
        await settle(running)
        await sessionDrain()

        #expect(harness.factory.makeCalls.count == 1, "Nach der Verdrängung kein weiterer Aufbau.")
        #expect(harness.model.engine == nil)
        #expect(await harness.sourceHolder.endCalls == [running.source.id])
        #expect(harness.model.phase.logToken == "displaced")
    }

    @Test("10a: ein früher Fehler ohne Bild geht bei Grenze 1 ins Warten; die Probe läuft erst nach dem Abbau")
    func providerWait_earlyFailureAtSingle_entersWait() async throws {
        let running = try await start()
        let harness = running.harness
        await harness.refusalProbe.setResult(.inconclusive)
        harness.factory.engines[0].emit(.failed(.loadFailed("provider")))
        await sessionWaitUntil("Wartezustand nach frühem Fehler") { waitingRound(harness.model) == 1 }

        // B-966: genau eine Nachfrage, und erst ohne Engine — sonst öffnete sie eine zweite Verbindung (B-664).
        await sessionWaitUntil("Nachfrage nach dem Abbau") { await harness.refusalProbe.calls.count == 1 }
        #expect(waitingRound(harness.model) == 1, "Eine nichtssagende Antwort lässt die Wartekarte stehen.")
        #expect(harness.model.engine == nil)
        #expect(harness.factory.engines[0].teardownCount == 1)
        // Karte und Abbau sofort; das Probe-Fenster läuft weiter, die 45 s beginnen erst danach.
        #expect(await harness.sleeper.pendingDurations == [Self.probeWindow])
        await harness.sleeper.advance()
        await sessionWaitUntil("45-s-Pause schläft") { await harness.sleeper.pendingDurations == [Self.retryDelay] }
        #expect(harness.factory.makeCalls.count == 1)
        running.run.cancel()
        await running.run.value
    }

    @Test("10b: ein Fehler nach dem ersten Bild bleibt ein Fehler")
    func providerWait_failureAfterFirstFrame_staysFailed() async throws {
        let running = try await start()
        let harness = running.harness
        harness.factory.engines[0].emit(.playing)
        await sessionWaitUntil("Fortschrittstakt läuft") { harness.model.progressTask != nil }
        harness.factory.engines[0].emit(.failed(.loadFailed("später")))
        await settle(running)

        guard case .failed(.playbackFailed) = harness.model.phase else {
            Issue.record("Phase ist kein Wiedergabefehler")
            return
        }
        #expect(harness.factory.makeCalls.count == 1)
    }

    @Test("10c: ein früher Fehler bei unbekannter Grenze bleibt ein Fehler wie heute")
    func providerWait_earlyFailureAtUnknownLimit_staysFailed() async throws {
        let assessment = PlaybackStartAssessment(limit: .unknown, ownHoldCount: 0, transfer: nil)
        let running = try await start(assessment: assessment)
        running.harness.factory.engines[0].emit(.failed(.loadFailed("provider")))
        await settle(running)

        guard case .failed(.playbackFailed) = running.harness.model.phase else {
            Issue.record("Phase ist kein Wiedergabefehler")
            return
        }
        #expect(running.harness.factory.makeCalls.count == 1)
    }

    @Test("11: im Hintergrund entsteht keine neue Engine; zurück im Vordergrund geht es weiter")
    func providerWait_noRebuildWhileBackground() async throws {
        let running = try await start()
        let harness = running.harness
        await letWindowExpire(running, expecting: 1)

        harness.model.scenePhaseChanged(.background)
        await harness.sleeper.advance()
        await sessionWaitUntil("Die Runde bleibt liegen und schläft erneut") {
            await harness.sleeper.calls == [Self.probeWindow, Self.retryDelay, Self.retryDelay]
        }
        #expect(harness.factory.makeCalls.count == 1)
        #expect(waitingRound(harness.model) == 1, "Die ausgesetzte Runde zählt nicht.")

        harness.model.scenePhaseChanged(.active)
        await letRetryDelayExpire(running, engineCount: 2)
        #expect(harness.factory.makeCalls.count == 2)
        running.run.cancel()
        await running.run.value
    }
}

extension PlayerSessionProviderWaitTests {
    struct Running {
        let harness: SessionHarness
        let source: SourceSnapshot
        let run: Task<Void, Never>
        let ended: EndFlag
    }

    /// Merkt, ob der Versuch von selbst geendet ist — damit ein roter Test nicht endlos auf ihn wartet.
    @MainActor
    final class EndFlag { var value = false }

    func start(
        assessment: PlaybackStartAssessment = PlayerSessionProviderWaitTests.single,
        kind: ChannelKind = .vod,
        requestHints: StreamRequestHints? = nil
    ) async throws -> Running {
        let source = makeSessionSource()
        let harness = try SessionHarness(item: sessionItem(kind: kind, sourceID: source.id), source: source)
        try seedSessionSource(source, in: harness.container)
        await harness.resolver.setRequestHints(requestHints)
        await harness.sourceHolder.setAssessment(assessment)
        await harness.sleeper.enableStepping()
        let ended = EndFlag()
        let run = Task { @MainActor in
            await harness.model.resolveAndLoad(isAutoplayEnabled: false)
            ended.value = true
        }
        await sessionWaitUntil("Erste Engine läuft") {
            harness.factory.engines.count == 1 && harness.model.engine != nil
        }
        return Running(harness: harness, source: source, run: run, ended: ended)
    }

    func waitingRound(_ model: PlayerSessionModel) -> Int? {
        if case let .waitingForProvider(wait) = model.phase { return wait.round }
        return nil
    }

    /// Wartet begrenzt darauf, dass der Versuch endet; danach wird er sicherheitshalber abgebrochen.
    func settle(_ running: Running) async {
        await sessionWaitUntil("Der Versuch endet") { running.ended.value }
        running.run.cancel()
        await running.run.value
    }

    func isStillBlocked(_ model: PlayerSessionModel) -> Bool {
        if case .failed(.providerStillBlocked) = model.phase { return true }
        return false
    }

    func isPlaying(_ model: PlayerSessionModel) -> Bool {
        if case .playing = model.phase { return true }
        return false
    }

    /// Lässt die 15-s-Wache der laufenden Runde ablaufen und wartet auf den Wartezustand `round`.
    func letWindowExpire(_ running: Running, expecting round: Int) async {
        await running.harness.sleeper.advance()
        await sessionWaitUntil("Wartezustand nach Start \(round)") {
            waitingRound(running.harness.model) == round
        }
        await sessionWaitUntil("45-s-Pause schläft") { await running.harness.sleeper.calls.last == Self.retryDelay }
    }

    /// Lässt die 45-s-Pause enden und wartet auf die Engine mit der Nummer `engineCount`.
    func letRetryDelayExpire(_ running: Running, engineCount: Int) async {
        await running.harness.sleeper.advance()
        await sessionWaitUntil("Engine \(engineCount) entsteht") {
            running.harness.factory.engines.count == engineCount && running.harness.model.engine != nil
        }
    }
}
