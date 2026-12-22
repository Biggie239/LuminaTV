import Foundation
import Testing
import IPTVPlayback
@testable import IPTVPlayerSession

/// B-863: Der Startabstand ist 60 s ab Rundenbeginn — auch wenn die Engine sofort scheitert.
/// Die Zeit ist virtuell: Sie wächst nur um die Schlafdauern, die tatsächlich ablaufen (Einzelschritt-Schläfer),
/// nie über die Wanduhr.
@MainActor
@Suite("PlayerSessionModel – Startkadenz beim Warten auf den Anbieter (B-863)")
struct PlayerSessionProviderWaitCadenceTests {
    let base = PlayerSessionProviderWaitTests()

    struct Outcome {
        var starts: [Double] = []
        var expiredAt: Double?
    }

    static func seconds(_ duration: Duration) -> Double {
        Double(duration.components.seconds)
    }

    /// Treibt die Runden: Jede Engine scheitert `failureOffset` Sekunden nach ihrem Start, außer der Anbieter
    /// gibt ab `releasesAt` frei — dann liefert sie ein Bild. Gibt die virtuellen Startzeitpunkte zurück.
    func drive(
        _ running: PlayerSessionProviderWaitTests.Running, failureOffset: Double, releasesAt: Double?
    ) async -> Outcome {
        let harness = running.harness
        var outcome = Outcome()
        var now = 0.0
        for round in 0..<7 {
            await sessionWaitUntil("Engine \(round + 1) entsteht") {
                harness.factory.engines.count == round + 1 && harness.model.engine != nil
            }
            let roundStart = now
            outcome.starts.append(roundStart)
            if let releasesAt, roundStart >= releasesAt {
                harness.factory.engines[round].emit(.playing)
                return outcome
            }
            now = roundStart + failureOffset
            harness.factory.engines[round].emit(.failed(.loadFailed("abgelehnt")))
            if round == 6 {
                await sessionWaitUntil("Ablauf nach dem siebten Start") { base.isStillBlocked(harness.model) }
                outcome.expiredAt = now
                return outcome
            }
            // Karte und Abbau sofort, danach läuft nur noch die Zeit der Schlaf-Naht.
            await sessionWaitUntil("Wartezustand") { base.waitingRound(harness.model) == round + 1 }
            for _ in 0..<2 {
                await sessionWaitUntil("Ein Schlaf wartet") { await !harness.sleeper.pendingDurations.isEmpty }
                guard let pending = await harness.sleeper.pendingDurations.first else { break }
                // Das Probe-Fenster begann mit der Runde, die Pause beginnt, wenn das Fenster endet.
                now = pending == PlayerSessionProviderWaitTests.probeWindow
                    ? max(now, roundStart + Self.seconds(pending)) : now + Self.seconds(pending)
                await harness.sleeper.advance()
            }
        }
        return outcome
    }

    @Test(
        "12: schnelle Ablehnungen halten den 60-s-Takt, ein Anbieter ab Minute 5 wird noch erreicht",
        arguments: [0.0, 5.0, 14.0]
    )
    func providerWait_earlyFailures_keepSixtySecondCadence_andReachLateRelease(failureOffset: Double) async throws {
        let running = try await base.start()
        let harness = running.harness
        let outcome = await drive(running, failureOffset: failureOffset, releasesAt: 300)

        #expect(outcome.starts == [0, 60, 120, 180, 240, 300])
        await sessionWaitUntil("Bild nach Freigabe") { base.isPlaying(harness.model) && harness.model.progressTask != nil }
        #expect(harness.factory.makeCalls.count == 6)
        #expect(await harness.sourceHolder.assessCalls == 1)
        #expect(await harness.sourceHolder.endCalls.isEmpty)
        harness.factory.engines[5].finishStateStream()
        await base.settle(running)
        #expect(await harness.sourceHolder.endCalls == [running.source.id], "Genau eine Freigabe der Sperre.")
    }

    @Test("13: sieben schnelle Ablehnungen ohne Erfolg — die Fehleransicht kommt erst nach dem 7. Start bei 6 Minuten")
    func providerWait_sevenEarlyFailures_expireOnlyAfterSeventhStart() async throws {
        let running = try await base.start()
        let outcome = await drive(running, failureOffset: 0, releasesAt: nil)

        #expect(outcome.starts == [0, 60, 120, 180, 240, 300, 360])
        #expect(outcome.expiredAt == 360)
        await base.settle(running)
        #expect(running.harness.factory.makeCalls.count == 7)
        #expect(await running.harness.sourceHolder.endCalls == [running.source.id])
    }
}
