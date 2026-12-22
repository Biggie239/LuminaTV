import Foundation
import Testing
import IPTVModels
@testable import IPTVPlayback
@testable import IPTVPlayerSession

/// B-930 D2-3b: Wächter der Sitzung gegen Absichtswiederholung und Haltezustand. Gleiche
/// Ausgangslage wie `PlayerSessionArchiveHandoffTests` (übernommenes B im Fenster).
extension PlayerSessionArchiveHandoffTests {
    // MARK: Wiederholtes Play verschiebt die Frist nicht

    @Test("Mehrfaches Play während `.buffering` im bildlosen Abschnitt — der Wächter läuft weiter, genau ein Neuabruf nach 4 + 6 s")
    func repeatedPlayKeepsTheWatchdogDeadline() async throws {
        let (fixture, engine) = try await archiveWithStandby()
        await openStandby(fixture, engine)
        await endNaturally(fixture, engine)
        await sessionWaitUntil("übernommen") { window(fixture)?.fromStandby == true }
        let attempt = fixture.model.resolveAttempt
        await sessionWaitUntil("Wächter scharf") { await fixture.harness.sleeper.waitingCount(.seconds(4)) == 1 }
        let watch = try #require(fixture.model.archiveRuntime.seamless.watchTask)

        for _ in 0..<3 { fixture.model.setPlaybackIntent(.playing) }
        #expect(fixture.model.playbackIntent == .playing)
        #expect(fixture.model.archiveRuntime.seamless.watchTask == watch, "derselbe Wächter, nicht neu gestartet")
        #expect(!watch.isCancelled)

        await fixture.harness.sleeper.wake(.seconds(4))
        await sessionWaitUntil("echter Zustand sichtbar") { window(fixture)?.revealsRealState == true }
        for _ in 0..<3 { fixture.model.setPlaybackIntent(.playing) }
        await fixture.harness.sleeper.wake(.seconds(6))
        await sessionWaitUntil("Neuabruf") { fixture.model.resolveAttempt == attempt + 1 }
        fixture.pump()
        _ = try await fixture.awaitEngine(3)
        await sessionDrain(yields: 300)
        #expect(fixture.model.resolveAttempt == attempt + 1, "genau ein Neuabruf")
        await fixture.finish()
    }

    @Test("Eine echte Pause mit anschließendem Play startet die Frist neu")
    func realPauseThenPlayRestartsTheDeadline() async throws {
        let (fixture, engine) = try await archiveWithStandby()
        await openStandby(fixture, engine)
        await endNaturally(fixture, engine)
        await sessionWaitUntil("übernommen") { window(fixture)?.fromStandby == true }
        await sessionWaitUntil("Wächter scharf") { await fixture.harness.sleeper.waitingCount(.seconds(4)) == 1 }
        let watch = try #require(fixture.model.archiveRuntime.seamless.watchTask)

        fixture.model.setPlaybackIntent(.paused)
        #expect(fixture.model.archiveRuntime.seamless.watchTask == nil, "die Pause hält den Wächter an")
        fixture.model.setPlaybackIntent(.playing)

        let fresh = try #require(fixture.model.archiveRuntime.seamless.watchTask)
        #expect(fresh != watch, "nach einer echten Pause beginnt die Frist frisch")
        await sessionWaitUntil("Wächter neu scharf") { await fixture.harness.sleeper.waitingCount(.seconds(4)) == 1 }
        await fixture.finish()
    }

    @Test("R5: Ende von B ohne Bild vor Fristablauf (Bildmerker wie im Produktions-Gate zurückgesetzt) — genau ein regulärer Neuabruf")
    func endOfPictureLessStandbyBeforeTheDeadlineRefetchesOnce() async throws {
        let (fixture, engine) = try await archiveWithStandby()
        await openStandby(fixture, engine)
        await endNaturally(fixture, engine)
        await sessionWaitUntil("übernommen") { window(fixture)?.fromStandby == true }
        // Das Gate setzt den Bildmerker bei der Übernahme zurück; die Attrappe behält ihn, deshalb ausdrücklich.
        engine.mediumShowedPicture = false
        engine.hasDisplayedPictureOfCurrentMedia = false
        let attempt = fixture.model.resolveAttempt

        await fixture.deliver(.ended, to: engine)
        await sessionWaitUntil("Neuabruf") { fixture.model.resolveAttempt == attempt + 1 }
        fixture.pump()
        _ = try await fixture.awaitEngine(3)
        // Die alte Frist verstreicht: kein zweiter Neuabruf.
        await fixture.harness.sleeper.wake(.seconds(4))
        await fixture.harness.sleeper.wake(.seconds(6))
        await sessionDrain(yields: 300)
        #expect(fixture.model.resolveAttempt == attempt + 1, "genau ein Neuabruf")
        await fixture.finish()
    }

    // MARK: Archivwache gegen den Haltezustand

    @Test("Selbstanhalten nach belegtem Bild — beide Wächterfristen verstreichen, das Fenster bleibt, ein Play fragt und schließt es")
    func watchdogKeepsTheWindowOfAPausedTakeoverWithPicture() async throws {
        let (fixture, engine) = try await archiveWithStandby()
        await openStandby(fixture, engine)
        await endNaturally(fixture, engine)
        await sessionWaitUntil("übernommen") { window(fixture)?.fromStandby == true }
        let attempt = fixture.model.resolveAttempt
        let epoch = try #require(window(fixture)).epoch
        let ask = try #require(engine.consentCallback)
        // VLC hält B von selbst an; danach das erste eigene Bild. Das Gate hält `.playing` bis Play zurück.
        engine.hasDisplayedPictureOfCurrentMedia = true
        await fixture.deliver(.paused, to: engine)

        await fixture.harness.sleeper.wake(.seconds(4))
        await fixture.harness.sleeper.wake(.seconds(6))
        await sessionDrain(yields: 300)
        #expect(fixture.model.resolveAttempt == attempt, "kein Neuabruf trotz verstrichener Fristen")
        #expect(window(fixture)?.epoch == epoch, "dieselbe Fensteridentität")

        // Das ausdrückliche Play fragt die Sitzung — die Bindung gibt es noch — und `.playing` mit Bild schließt das Fenster.
        fixture.model.setPlaybackIntent(.playing)
        #expect(ask() == true)
        await fixture.deliver(.playing, to: engine)
        #expect(window(fixture) == nil)
        #expect(fixture.model.resolveAttempt == attempt)
        await fixture.finish()
    }

    @Test("Der Rückfall gilt weiter bildlosen Abschnitten — auch wenn B angehalten steht, ohne Bild gibt es einen Neuabruf")
    func watchdogStillFallsBackWithoutAPicture() async throws {
        let (fixture, engine) = try await archiveWithStandby()
        await openStandby(fixture, engine)
        await endNaturally(fixture, engine)
        await sessionWaitUntil("übernommen") { window(fixture)?.fromStandby == true }
        let attempt = fixture.model.resolveAttempt
        engine.hasDisplayedPictureOfCurrentMedia = false
        await fixture.deliver(.paused, to: engine)

        await fixture.harness.sleeper.wake(.seconds(4))
        await fixture.harness.sleeper.wake(.seconds(6))
        await sessionWaitUntil("Neuabruf") { fixture.model.resolveAttempt == attempt + 1 }
        fixture.pump()
        _ = try await fixture.awaitEngine(3)
        #expect(fixture.model.resolveAttempt == attempt + 1)
        await fixture.finish()
    }

    @Test("Mit Pausenwunsch (Absicht „pausiert“) ruht der Wächter — auch mit Bild kein Neuabruf, das Fenster bleibt")
    func watchdogRestsUnderAPauseWish() async throws {
        let (fixture, engine) = try await archiveWithStandby()
        await openStandby(fixture, engine)
        await endNaturally(fixture, engine)
        await sessionWaitUntil("übernommen") { window(fixture)?.fromStandby == true }
        let attempt = fixture.model.resolveAttempt
        engine.hasDisplayedPictureOfCurrentMedia = true
        fixture.model.setPlaybackIntent(.paused)
        engine.pause()
        await fixture.deliver(.paused, to: engine)

        await fixture.harness.sleeper.wake(.seconds(4))
        await fixture.harness.sleeper.wake(.seconds(6))
        await sessionDrain(yields: 300)
        #expect(fixture.model.resolveAttempt == attempt)
        #expect(window(fixture) != nil)
        await fixture.finish()
    }

    // MARK: Wächter der Sitzung gegen den Haltezustand (Klasse R6)

    @Test("R6: Die Vorauslade-Wache öffnet B nicht, solange A selbst angehalten steht (angezeigt `.paused`, Absicht „spielen“)")
    func standbyWatchDoesNotPrepareWhileHalted() async throws {
        let (fixture, engine) = try await archiveWithStandby()
        engine.isArchiveTransferComplete = true
        await fixture.deliver(.paused, to: engine)
        fixture.clock.advance(by: 27.5 * minute)
        await fixture.harness.sleeper.wake(PlayerSessionModel.standbyPollInterval)
        await sessionDrain(yields: 400)
        #expect(engine.prepareCalls.isEmpty, "kein B im Haltezustand")
        await fixture.finish()
    }

    // MARK: Halt aufheben startet den Wächter frisch

    @Test("Halt mit Bild, Fristen verstreichen, Play ja, B setzt nicht fort — nach 4 + 6 s genau ein Neuabruf")
    func playAfterAHeldTakeoverRestartsTheDeadline() async throws {
        let (fixture, engine) = try await archiveWithStandby()
        await openStandby(fixture, engine)
        await endNaturally(fixture, engine)
        await sessionWaitUntil("übernommen") { window(fixture)?.fromStandby == true }
        let attempt = fixture.model.resolveAttempt
        let ask = try #require(engine.consentCallback)
        engine.hasDisplayedPictureOfCurrentMedia = true
        await fixture.deliver(.paused, to: engine)
        await fixture.harness.sleeper.wake(.seconds(4))
        await fixture.harness.sleeper.wake(.seconds(6))
        await sessionDrain(yields: 300)
        #expect(fixture.model.resolveAttempt == attempt && window(fixture)?.watchRestsOnHold == true)

        // Play: Die Absicht bleibt `.playing`, der Halt endet — die Frist beginnt neu.
        fixture.model.togglePlayback()
        #expect(ask() == true)
        let restarted = try #require(fixture.model.archiveRuntime.seamless.watchTask)
        #expect(window(fixture)?.watchRestsOnHold == false)
        // B setzt nicht fort: Es hängt im Puffern.
        await fixture.deliver(.buffering, to: engine)
        // Weiteres Play bei laufender Frist verschiebt sie nicht (R5).
        fixture.model.setPlaybackIntent(.playing)
        #expect(fixture.model.archiveRuntime.seamless.watchTask == restarted)

        await sessionWaitUntil("Wächter scharf") { await fixture.harness.sleeper.waitingCount(.seconds(4)) == 1 }
        await fixture.harness.sleeper.wake(.seconds(4))
        await fixture.harness.sleeper.wake(.seconds(6))
        await sessionWaitUntil("Neuabruf") { fixture.model.resolveAttempt == attempt + 1 }
        fixture.pump()
        _ = try await fixture.awaitEngine(3)
        await sessionDrain(yields: 300)
        #expect(fixture.model.resolveAttempt == attempt + 1, "genau ein Neuabruf")
        await fixture.finish()
    }
}
