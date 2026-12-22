import Foundation
import SwiftData
import Testing
import IPTVModels
import IPTVSync
@testable import IPTVPlayback
@testable import IPTVPlayerSession

/// B-930 D2-4 (S-M7, A6 nach K7, K6): Nur das Sitzungsergebnis `.next` darf eine Übernahme versuchen. Ein Abriss der
/// Übertragung erfüllt die drei Zeichen der Wache wie ein echtes Ende (M7); über das Ende urteilt allein die Sitzung.
/// Aufbau wie `PlayerSessionArchiveStandbyTests`: Sendung seit 30 Minuten, erster Abschnitt 28 Minuten.
@MainActor
@Suite("PlayerSessionModel – Archiv: Abriss, Freigabe und Übernahme")
struct PlayerSessionArchiveAbortTests {
    private let minute: TimeInterval = 60
    private var sectionSeconds: TimeInterval { 28 * minute }

    private func archiveWithStandby() async throws -> (ArchiveFixture, FakeStandbyPlaybackEngine) {
        let fixture = try ArchiveFixture(programmeMinutes: 120, minutesIn: 30)
        _ = try await fixture.startLive()
        fixture.harness.factory.makesStandbyEngines = true
        let engine = try #require(try await fixture.startArchive() as? FakeStandbyPlaybackEngine)
        engine.acceptsSeamlessContinuation = true
        return (fixture, engine)
    }

    private func standby(_ fixture: ArchiveFixture) -> PlayerSessionModel.ArchiveStandbyRuntime {
        fixture.model.archiveRuntime.seamless.standby
    }

    private func tick(_ fixture: ArchiveFixture) async {
        await fixture.harness.sleeper.wake(PlayerSessionModel.standbyPollInterval)
        await sessionDrain(yields: 400)
    }

    /// Übertragung fertig, 27,5 Minuten später: B wird vorbereitet und steht bereit.
    private func openReadyStandby(_ fixture: ArchiveFixture, _ engine: FakeStandbyPlaybackEngine) async {
        engine.isArchiveTransferComplete = true
        fixture.clock.advance(by: 27.5 * minute)
        await fixture.harness.sleeper.wake(PlayerSessionModel.standbyPollInterval)
        await sessionWaitUntil("B vorbereitet") { engine.prepareCalls.count == 1 && standby(fixture).openEpoch != nil }
        engine.markStandbyReady()
    }

    private func fraction(secondsBeforeEnd: TimeInterval) -> Double { (sectionSeconds - secondsBeforeEnd) / sectionSeconds }

    @Test("S-M7: Abriss 30 s vor dem Abschnittsende mit bereitem B — keine Übernahme, B verworfen, genau ein neuer Versuch")
    func abortFarFromTheEndNeverTakesOver() async throws {
        let (fixture, engine) = try await archiveWithStandby()
        await openReadyStandby(fixture, engine)
        let attempt = fixture.model.resolveAttempt
        engine.callLog.removeAll()

        engine.mediaPositionFraction = fraction(secondsBeforeEnd: 30)
        await fixture.deliver(.ended, to: engine)
        await sessionWaitUntil("Neuabruf") { fixture.model.resolveAttempt == attempt + 1 }
        await sessionDrain(yields: 400)

        #expect(engine.takeoverCalls.isEmpty, "ein Abriss führt nie zur Übernahme")
        #expect(engine.discardCount >= 1 && engine.callLog.contains("discard"), "B wird vor dem neuen Versuch verworfen")
        #expect(fixture.model.resolveAttempt == attempt + 1, "genau ein neuer Versuch")
        #expect(standby(fixture).openEpoch == nil)
        await fixture.finish()
    }

    @Test("S-M7: Beiderseits der 15-s-Grenze — 14,9 s vor dem Ende übernimmt B, 15,1 s davor nicht")
    func toleranceBoundary() async throws {
        // Innerhalb: natürliches Ende, Übernahme.
        let (inside, insideEngine) = try await archiveWithStandby()
        await openReadyStandby(inside, insideEngine)
        insideEngine.mediaPositionFraction = fraction(secondsBeforeEnd: 14.9)
        await inside.deliver(.ended, to: insideEngine)
        #expect(insideEngine.takeoverCalls.count == 1)
        await inside.finish()
        // Außerhalb: vorzeitiges Ende, Neuabruf an der Stelle.
        let (outside, outsideEngine) = try await archiveWithStandby()
        await openReadyStandby(outside, outsideEngine)
        let attempt = outside.model.resolveAttempt
        outsideEngine.mediaPositionFraction = fraction(secondsBeforeEnd: 15.1)
        await outside.deliver(.ended, to: outsideEngine)
        await sessionWaitUntil("Neuabruf") { outside.model.resolveAttempt == attempt + 1 }
        #expect(outsideEngine.takeoverCalls.isEmpty)
        await outside.finish()
    }

    @Test("S-M7: Ein offenes Sprungziel hat Vorrang vor der letzten Stelle — keine Übernahme, Neuabruf am Ziel")
    func pendingSeekTargetBeatsTheLastPlace() async throws {
        let (fixture, engine) = try await archiveWithStandby()
        await openReadyStandby(fixture, engine)
        let attempt = fixture.model.resolveAttempt
        engine.mediaPositionFraction = 0.5
        fixture.model.seekArchive(toOffset: 20 * minute)
        // VLC kommt nicht an; das Ende kommt trotz scheinbar später Stelle.
        engine.mediaPositionFraction = 0.995
        await fixture.deliver(.ended, to: engine)
        await sessionWaitUntil("Neuabruf") { fixture.model.resolveAttempt >= attempt + 1 }
        #expect(engine.takeoverCalls.isEmpty)
        await fixture.finish()
    }

    @Test("S-M7: Ohne frische Position gilt der Stellenmerker — er liegt weit vor dem Ende, keine Übernahme")
    func missingPositionFallsBackToThePlaceNotTheEnd() async throws {
        let (fixture, engine) = try await archiveWithStandby()
        await openReadyStandby(fixture, engine)
        let attempt = fixture.model.resolveAttempt
        engine.mediaPositionFraction = nil
        await fixture.deliver(.ended, to: engine)
        await sessionWaitUntil("Neuabruf") { fixture.model.resolveAttempt >= attempt + 1 }
        #expect(engine.takeoverCalls.isEmpty)
        await fixture.finish()
    }

    // MARK: - K6: überholte Freigabe

    @Test("K6: Freigabe → A liest erneut → Auflösung für B kommt zurück: B wird nicht geöffnet, die Grenze bleibt versuchbar")
    func overtakenReleaseIsDiscardedWhenOpening() async throws {
        let (fixture, engine) = try await archiveWithStandby()
        let gate = SessionTestSignal()
        await fixture.archiveResolver.hold(until: gate)
        let resolvesBefore = await fixture.archiveResolver.calls.count
        engine.isArchiveTransferComplete = true
        fixture.clock.advance(by: 27.5 * minute)

        await tick(fixture)
        await sessionWaitUntil("Auflösung läuft") { await fixture.archiveResolver.calls.count == resolvesBefore + 1 }
        // A liest erneut: Die Freigabe ist überholt, bevor die Auflösung zurückkommt.
        engine.isArchiveTransferComplete = false
        await gate.open()
        await sessionDrain(yields: 400)

        #expect(engine.prepareCalls.count == 1, "der Versuch ging an die Engine und wurde dort abgewiesen")
        #expect(standby(fixture).openEpoch == nil && standby(fixture).opensAtBoundary == 0)
        #expect(!standby(fixture).boundaryRefused, "kein Verbrauch der Grenze durch eine überholte Freigabe")

        // Ist die Übertragung später wieder fertig, geht ein neuer Versuch durch.
        engine.isArchiveTransferComplete = true
        await tick(fixture)
        await sessionWaitUntil("B vorbereitet") { engine.prepareCalls.count == 2 && standby(fixture).openEpoch != nil }
        await fixture.finish()
    }
}
