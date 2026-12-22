import Foundation
import Testing
import IPTVModels
@testable import IPTVPlayback
@testable import IPTVPlayerSession

/// B-930 D2-3b (Neuentwurf N6, K3, K5, N8 „Sitzung mit Attrappe“): Die Sitzung bei der Übernahme des vorausgeladenen
/// Players. Die Attrappe bildet nur den Vertrag nach (`FakeStandbyPlaybackEngine`): typisierte Antwort, Zustimmung
/// und Abbruchmeldung, beide an Fenster-Epoche, Versuch und Engine der Sitzung gebunden.
@MainActor
@Suite("PlayerSessionModel – Archiv: Übernahmephase")
struct PlayerSessionArchiveHandoffTests {
    let minute: TimeInterval = 60

    func archiveWithStandby() async throws -> (ArchiveFixture, FakeStandbyPlaybackEngine) {
        let fixture = try ArchiveFixture(programmeMinutes: 120, minutesIn: 30)
        _ = try await fixture.startLive()
        fixture.harness.factory.makesStandbyEngines = true
        let engine = try #require(try await fixture.startArchive() as? FakeStandbyPlaybackEngine)
        engine.acceptsSeamlessContinuation = true
        return (fixture, engine)
    }

    func window(_ fixture: ArchiveFixture) -> PlayerSessionModel.ArchiveSeamlessWindow? {
        fixture.model.archiveRuntime.seamless.window
    }

    func openStandby(_ fixture: ArchiveFixture, _ engine: FakeStandbyPlaybackEngine, ready: Bool = true) async {
        let before = engine.prepareCalls.count
        engine.isArchiveTransferComplete = true
        fixture.clock.advance(by: 27.5 * minute)
        await fixture.harness.sleeper.wake(PlayerSessionModel.standbyPollInterval)
        await sessionWaitUntil("B vorbereitet") {
            engine.prepareCalls.count == before + 1 && fixture.model.archiveRuntime.seamless.standby.openEpoch != nil
        }
        if ready { engine.markStandbyReady() }
    }

    func endNaturally(_ fixture: ArchiveFixture, _ engine: FakeStandbyPlaybackEngine) async {
        engine.mediaPositionFraction = 0.995
        await fixture.deliver(.ended, to: engine)
    }

    // MARK: E1 — A hat nie ein Bild gezeigt

    @Test("E1: Ohne Bild von A wird B nicht vorbereitet, und das Ende ruft direkt neu ab (Nutzerentscheid 2)")
    func noPictureOfAMeansNoStandbyAndDirectRefetch() async throws {
        let (fixture, engine) = try await archiveWithStandby()
        engine.mediumShowedPicture = false
        engine.isArchiveTransferComplete = true
        fixture.clock.advance(by: 27.5 * minute)
        await fixture.harness.sleeper.wake(PlayerSessionModel.standbyPollInterval)
        await sessionDrain(yields: 400)
        #expect(engine.prepareCalls.isEmpty, "B wird nicht vorbereitet")

        let attempt = fixture.model.resolveAttempt
        await endNaturally(fixture, engine)
        _ = try await fixture.awaitEngine(3)
        #expect(engine.takeoverCalls.isEmpty && engine.continuationCalls.isEmpty, "weder Übernahme noch Anschluss")
        #expect(fixture.model.resolveAttempt == attempt + 1)
        #expect(window(fixture) == nil)
        await fixture.finish()
    }

    // MARK: K3 — typisierte Ablehnung der Engine

    @Test("K3: Lehnt die Engine synchron ab, wechselt nichts; die Sitzung verwirft ihr Fenster und ruft genau einmal neu ab",
          arguments: [ArchiveTakeoverAnswer.noPicture, .denied, .notReady])
    func synchronousRefusalRefetchesOnce(answer: ArchiveTakeoverAnswer) async throws {
        let (fixture, engine) = try await archiveWithStandby()
        await openStandby(fixture, engine)
        engine.takeoverRefusal = answer
        let attempt = fixture.model.resolveAttempt

        await endNaturally(fixture, engine)
        _ = try await fixture.awaitEngine(3)

        #expect(engine.takeoverCalls.count == 1)
        #expect(engine.continuationCalls.isEmpty)
        #expect(window(fixture) == nil, "das neue Fenster ist verworfen")
        #expect(fixture.model.resolveAttempt == attempt + 1, "genau ein Neuabruf")
        #expect(fixture.model.archivePlayback?.segment.start == ArchiveFixture.programmeStart.addingTimeInterval(28 * minute))
        await fixture.finish()
    }

    // MARK: K3 — declined und Zustimmung sind gebunden

    @Test("K3: `declined` des aktuellen Fensters löst genau einen Neuabruf desselben Abschnitts aus")
    func declinedRefetchesOnce() async throws {
        let (fixture, engine) = try await archiveWithStandby()
        await openStandby(fixture, engine)
        await endNaturally(fixture, engine)
        await sessionWaitUntil("übernommen") { window(fixture)?.fromStandby == true }
        let attempt = fixture.model.resolveAttempt
        let segment = try #require(fixture.model.archivePlayback?.segment)
        let declined = try #require(engine.declinedCallback)

        declined()
        declined()
        await sessionDrain(yields: 200)
        fixture.pump()
        _ = try await fixture.awaitEngine(3)

        #expect(fixture.model.resolveAttempt == attempt + 1, "ein zweites `declined` ist veraltet und bewirkt nichts")
        #expect(fixture.model.archivePlayback?.segment == segment)
        #expect(window(fixture) == nil)
        await fixture.finish()
    }

    @Test("K3: ein `declined` nach einer Entwertung des Fensters (andere Epoche) bewirkt nichts")
    func staleDeclinedDoesNothing() async throws {
        let (fixture, engine) = try await archiveWithStandby()
        await openStandby(fixture, engine)
        await endNaturally(fixture, engine)
        await sessionWaitUntil("übernommen") { window(fixture)?.fromStandby == true }
        let attempt = fixture.model.resolveAttempt
        let declined = try #require(engine.declinedCallback)

        fixture.model.invalidateArchiveSeamless()
        declined()
        await sessionDrain(yields: 300)

        #expect(fixture.model.resolveAttempt == attempt)
        #expect(fixture.harness.factory.engines.count == 2)
        await fixture.finish()
    }

    @Test("K3: ein `declined` eines früheren Fensters bewirkt nichts, solange ein jüngeres Fenster derselben Übernahme gilt")
    func declinedOfAnEarlierWindowDoesNothing() async throws {
        let (fixture, engine) = try await archiveWithStandby()
        await openStandby(fixture, engine)
        await endNaturally(fixture, engine)
        await sessionWaitUntil("übernommen") { window(fixture)?.fromStandby == true }
        let attempt = fixture.model.resolveAttempt
        let declined = try #require(engine.declinedCallback)
        // Dasselbe Fenster mit anderer Epoche: derselbe Versuch, dieselbe Engine, aber nicht mehr die Übernahme des Rückrufs.
        let current = try #require(window(fixture))
        fixture.model.archiveRuntime.seamless.window = .init(
            epoch: current.epoch + 5, attemptID: current.attemptID, engineID: current.engineID, segment: current.segment,
            stage: .switched, fromStandby: true
        )

        declined()
        await sessionDrain(yields: 300)

        #expect(fixture.model.resolveAttempt == attempt)
        #expect(window(fixture)?.epoch == current.epoch + 5)
        await fixture.finish()
    }

    @Test("K3: die Zustimmung nach einer Entwertung des Fensters wird verweigert (frische Bindung)")
    func consentAfterInvalidationIsRefused() async throws {
        let (fixture, engine) = try await archiveWithStandby()
        await openStandby(fixture, engine)
        await endNaturally(fixture, engine)
        await sessionWaitUntil("übernommen") { window(fixture)?.fromStandby == true }

        fixture.model.invalidateArchiveSeamless()
        engine.showStandbyPicture()
        await sessionDrain(yields: 200)

        #expect(engine.unmuteDecisions == [false])
        await fixture.finish()
    }

    @Test("Entscheid 3: jede erneute Zustimmung fragt die Sitzung frisch — erst Ja, später (Abdeckung) Nein")
    func everyConsentAsksTheSessionAgain() async throws {
        let (fixture, engine) = try await archiveWithStandby()
        await openStandby(fixture, engine)
        await endNaturally(fixture, engine)
        await sessionWaitUntil("übernommen") { window(fixture)?.fromStandby == true }

        let ask = try #require(engine.consentCallback)
        #expect(ask() == true)
        fixture.model.applyParentalCover(true)
        #expect(ask() == false, "die Abdeckung entzieht die Berechtigung zwischen zwei Fragen")
        await fixture.finish()
    }

    // MARK: E3 beim Anschluss auf derselben Instanz

    @Test("E3: `.playing` ohne Bild bei gesicherter Spurlage `absent` führt sofort zum Neuabruf; bei `unknown` wartet der Wächter",
          arguments: [PlaybackRunGate.PictureExpectation.absent, .unknown])
    func playingWithoutPictureAfterContinuation(expectation: PlaybackRunGate.PictureExpectation) async throws {
        let (fixture, engine) = try await archiveWithStandby()
        await openStandby(fixture, engine, ready: false)
        await endNaturally(fixture, engine)
        await sessionWaitUntil("K4b umgeschaltet") { window(fixture)?.stage == .switched }
        let attempt = fixture.model.resolveAttempt
        engine.hasDisplayedPictureOfCurrentMedia = false
        engine.pictureExpectation = expectation

        await fixture.deliver(.playing, to: engine)

        if expectation == .absent {
            _ = try await fixture.awaitEngine(3)
            #expect(fixture.model.resolveAttempt == attempt + 1)
        } else {
            #expect(fixture.model.resolveAttempt == attempt)
            #expect(window(fixture)?.stage == .switched)
        }
        await fixture.finish()
    }

    // MARK: K5 — ein Medium ohne Bild endet ohne Abschlussbeleg im Wächter, genau einmal

    @Test("K5: Ein Medium ohne Bild und ohne Befund der Spurlage endet im Wächter — genau ein Neuabruf, kein zweiter")
    func pictureLessMediumEndsInTheWatchdogExactlyOnce() async throws {
        let (fixture, engine) = try await archiveWithStandby()
        await openStandby(fixture, engine)
        await endNaturally(fixture, engine)
        await sessionWaitUntil("übernommen") { window(fixture)?.fromStandby == true }
        let attempt = fixture.model.resolveAttempt
        engine.hasDisplayedPictureOfCurrentMedia = false
        engine.pictureExpectation = .unknown

        await fixture.deliver(.playing, to: engine)
        #expect(fixture.model.resolveAttempt == attempt, "kein sofortiger Abbruch ohne Befund")

        await fixture.harness.sleeper.wake(.seconds(4))
        await sessionWaitUntil("echter Zustand sichtbar") { window(fixture)?.revealsRealState == true }
        #expect(fixture.model.resolveAttempt == attempt)
        await fixture.harness.sleeper.wake(.seconds(6))
        await sessionWaitUntil("Neuabruf") { fixture.model.resolveAttempt == attempt + 1 }
        fixture.pump()
        _ = try await fixture.awaitEngine(3)
        await sessionDrain(yields: 300)

        #expect(fixture.model.resolveAttempt == attempt + 1, "genau ein Rückfall")
        #expect(window(fixture) == nil)
        await fixture.finish()
    }
}
