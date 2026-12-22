import Foundation
import Testing
import IPTVDownloads
import IPTVModels
import IPTVPlayback
@testable import IPTVPlayerSession

/// B-966: Ein früher Fehler bei Grenze 1 kann auch ein toter Titel sein. Nach dem Abbau der Engine fragt die
/// Warteschleife genau einmal beim Anbieter nach; nur eine titelbezogene Antwort beendet das Warten.
extension PlayerSessionProviderWaitTests {

    @Test("10d: stellt der Anbieter den Titel nicht bereit, endet das Warten sofort mit dem echten Grund")
    func providerWait_earlyFailure_titleRefused_failsWithRealReason() async throws {
        let running = try await start()
        let harness = running.harness
        let gate = SessionTestSignal()
        await harness.refusalProbe.setGate(gate)
        await harness.refusalProbe.setResult(.providerRefusesTitle)
        harness.factory.engines[0].emit(.failed(.loadFailed("provider")))

        await sessionWaitUntil("Nachfrage läuft") { await harness.refusalProbe.calls.count == 1 }
        // Während der Nachfrage ist die Engine schon weg: Die Nachfrage ist die einzige Verbindung (B-664).
        #expect(harness.factory.engines[0].teardownCount == 1)
        #expect(harness.model.engine == nil)
        #expect(waitingRound(harness.model) == 1)
        await gate.open()

        await sessionWaitUntil("Fehler mit echtem Grund") { isTitleRefused(harness.model) }
        await settle(running)

        #expect(isTitleRefused(harness.model))
        #expect(harness.factory.makeCalls.count == 1, "Kein Neuaufbau für einen toten Titel.")
        #expect(await harness.refusalProbe.calls.count == 1)
        #expect(await harness.sourceHolder.endCalls == [running.source.id], "Die Sperre ist frei.")
        #expect(harness.model.activePlaybackLease == nil)
    }

    @Test("10e: nach einer nichtssagenden Antwort fragt eine weitere frühe Runde nicht erneut")
    func providerWait_titleCheck_onlyOncePerAttempt() async throws {
        let running = try await start()
        let harness = running.harness
        await harness.refusalProbe.setResult(.inconclusive)
        harness.factory.engines[0].emit(.failed(.loadFailed("provider")))
        await sessionWaitUntil("Wartezustand nach frühem Fehler") { waitingRound(harness.model) == 1 }
        await sessionWaitUntil("Nachfrage gelaufen") { await harness.refusalProbe.calls.count == 1 }

        // Probe-Fenster zu Ende, dann die 45-s-Pause: die zweite Engine entsteht und scheitert ebenfalls früh.
        await harness.sleeper.advance()
        await sessionWaitUntil("45-s-Pause schläft") { await harness.sleeper.pendingDurations == [Self.retryDelay] }
        await letRetryDelayExpire(running, engineCount: 2)
        harness.factory.engines[1].emit(.failed(.loadFailed("provider")))
        await sessionWaitUntil("Wartezustand nach Start 2") { waitingRound(harness.model) == 2 }
        await sessionDrain()

        #expect(await harness.refusalProbe.calls.count == 1, "Genau eine Nachfrage je Versuch (B-664).")
        // Die Schleife läuft nach der nichtssagenden Antwort weiter: zweite Engine gebaut, Karte steht.
        #expect(harness.factory.makeCalls.count == 2)
        #expect(waitingRound(harness.model) == 2)
        running.run.cancel()
        await running.run.value
    }

    @Test("10f: ohne frühen Fehler (nur kein Bild nach 15 s) fragt die Wartekarte nicht nach")
    func providerWait_timeoutWithoutError_doesNotProbe() async throws {
        let running = try await start()
        let harness = running.harness
        await harness.refusalProbe.setResult(.providerRefusesTitle)
        await letWindowExpire(running, expecting: 1)
        await sessionDrain()

        #expect(await harness.refusalProbe.calls.isEmpty)
        #expect(waitingRound(harness.model) == 1)
        running.run.cancel()
        await running.run.value
    }

    @Test("10g: eine Verdrängung während der Nachfrage gewinnt gegen das Urteil")
    func providerWait_titleCheck_displacementDuringProbe_wins() async throws {
        let running = try await start()
        let harness = running.harness
        let gate = try await gatedTitleCheck(running)

        await harness.sourceHolder.sendDisplacement(PlayerSessionDisplacementTests.foreign)
        await sessionWaitUntil("Phase wechselt auf verdrängt") {
            if case .displaced = harness.model.phase { return true }
            return false
        }
        await gate.open()
        await sessionDrain()

        #expect(harness.model.phase.logToken == "displaced", "Das späte Urteil überschreibt die Verdrängung nicht.")
        #expect(!isTitleRefused(harness.model))
        #expect(harness.factory.makeCalls.count == 1)
        running.run.cancel()
        await running.run.value
    }

    @Test("10h: wird der Versuch während der Nachfrage abgebrochen, schreibt das Urteil nichts")
    func providerWait_titleCheck_cancelDuringProbe_writesNothing() async throws {
        let running = try await start()
        let harness = running.harness
        let gate = try await gatedTitleCheck(running)

        running.run.cancel()
        harness.model.handleDisappear(isPiPActive: false)
        await gate.open()
        await running.run.value

        #expect(!isTitleRefused(harness.model))
        #expect(harness.factory.makeCalls.count == 1, "Nach dem Abbruch entsteht keine Engine mehr.")
        #expect(await harness.sourceHolder.endCalls == [running.source.id], "Die Sperre ist frei.")
    }

    @Test("10i: ein neuer Versuch während der Nachfrage übernimmt das alte Urteil nicht")
    func providerWait_titleCheck_newAttemptDuringProbe_ignoresOldVerdict() async throws {
        let running = try await start()
        let harness = running.harness
        let gate = try await gatedTitleCheck(running)
        let oldAttempt = harness.model.playbackAttemptID

        let next = Task { @MainActor in await harness.model.resolveAndLoad(isAutoplayEnabled: false) }
        await sessionWaitUntil("Neuer Versuch begonnen") { harness.model.playbackAttemptID > oldAttempt }
        await gate.open()
        await sessionDrain()

        #expect(!isTitleRefused(harness.model), "Das Urteil des alten Versuchs gilt nicht für den neuen.")
        running.run.cancel()
        next.cancel()
        await running.run.value
        await next.value
    }

    @Test("10j: mit Anfrage-Headern fragt die Wartekarte nicht nach")
    func providerWait_titleCheck_skippedForHintedStreams() async throws {
        let hints = try #require(StreamRequestHints(userAgent: "WaitAgent", referer: nil))
        let running = try await start(requestHints: hints)
        let harness = running.harness
        await harness.refusalProbe.setResult(.providerRefusesTitle)
        harness.factory.engines[0].emit(.failed(.loadFailed("provider")))
        await sessionWaitUntil("Wartezustand nach frühem Fehler") { waitingRound(harness.model) == 1 }
        await sessionDrain()

        #expect(await harness.refusalProbe.calls.isEmpty, "Ohne Header wäre die Antwort kein Urteil über den Titel.")
        #expect(waitingRound(harness.model) == 1)
        running.run.cancel()
        await running.run.value
    }

    @Test("10k: 400 beendet nur in der Wartekarte das Warten, 458 lässt die Karte stehen", arguments: [
        (PlaybackRefusalCheck.Verdict.badRequest, true), (.accountBusy, false), (.inconclusive, false)
    ])
    func providerWait_titleCheck_measuredCodes(verdict: PlaybackRefusalCheck.Verdict, endsWait: Bool) async throws {
        let running = try await start()
        let harness = running.harness
        await harness.refusalProbe.setResult(verdict)
        harness.factory.engines[0].emit(.failed(.loadFailed("provider")))
        await sessionWaitUntil("Nachfrage gelaufen") { await harness.refusalProbe.calls.count == 1 }
        if endsWait {
            await sessionWaitUntil("Fehler mit echtem Grund") { isTitleRefused(harness.model) }
            await settle(running)
            #expect(harness.factory.makeCalls.count == 1)
        } else {
            await sessionDrain()
            #expect(waitingRound(harness.model) == 1, "Belegter Zugang oder unklare Antwort: weiter warten.")
            running.run.cancel()
            await running.run.value
        }
    }

    @Test("10l: außerhalb der Wartekarte bleibt 400 ohne Urteil über den Titel")
    func refusalProbe_badRequestOutsideWait_keepsPlaybackFailure() async throws {
        let assessment = PlaybackStartAssessment(limit: .unknown, ownHoldCount: 0, transfer: nil)
        let running = try await start(assessment: assessment)
        let harness = running.harness
        await harness.refusalProbe.setResult(.badRequest)
        harness.factory.engines[0].emit(.failed(.loadFailed("provider")))
        await sessionWaitUntil("Nachfrage gelaufen") { await harness.refusalProbe.calls.count == 1 }
        await settle(running)
        await sessionDrain()

        guard case .failed(.playbackFailed) = harness.model.phase else {
            Issue.record("400 darf außerhalb der Wartekarte nicht als toter Titel gelten")
            return
        }
    }

    /// Früher Fehler mit angehaltener Nachfrage, die „nicht bereitgestellt“ melden wird; wartet, bis sie läuft.
    func gatedTitleCheck(_ running: Running) async throws -> SessionTestSignal {
        let harness = running.harness
        let gate = SessionTestSignal()
        await harness.refusalProbe.setGate(gate)
        await harness.refusalProbe.setResult(.providerRefusesTitle)
        harness.factory.engines[0].emit(.failed(.loadFailed("provider")))
        await sessionWaitUntil("Nachfrage läuft") { await harness.refusalProbe.calls.count == 1 }
        #expect(waitingRound(harness.model) == 1)
        return gate
    }

    func isTitleRefused(_ model: PlayerSessionModel) -> Bool {
        if case .failed(.providerRefusesTitle) = model.phase { return true }
        return false
    }
}
