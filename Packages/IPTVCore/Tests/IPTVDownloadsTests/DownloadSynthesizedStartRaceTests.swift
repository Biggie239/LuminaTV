import Foundation
import Testing
import IPTVModels
@testable import IPTVSync
@testable import IPTVDownloads

/// Die Start-Pipeline ist die zweite Tür der Pflicht-Neustart-Regel (B-735).
///
/// Der Scheduler schärft die Fortschritts-Frist. Entsteht der synthetisierte Auftrag aber
/// gerade, während WLAN dazukommt, rief die Pipeline bisher die unbedingte Verdrängung —
/// denselben sofortigen Abbruch, den B-735 am Scheduler beseitigt hat.
@Suite struct DownloadSynthesizedStartRaceTests {

    @Test func aNetworkFlipAfterSynthesizedBeginArmsTheWatchInsteadOfCancelling() async throws {
        let harness = try DownloadHarness()
        let task = Task { await harness.coordinator.run() }
        defer { harness.transport.finish(); task.cancel() }

        // B-719 PR 1: Der Heilweg greift schon am ERSTEN Start — kein roher Vorlauf mehr nötig.
        await harness.synthesizer.setNAT64Capable(true)
        await harness.redirects.setAnswers([
            DownloadRedirectProbe(statusCode: 302, location: "http://203.0.113.7:15001/f.mkv")
        ])
        await harness.synthesizer.setResult("64:ff9b::cb00:7107")

        let gate = TestSignal()
        await harness.transport.setBeginGate(gate)
        let row = try await harness.enqueue(allowsCellular: true)
        await harness.coordinator.networkClassChanged(.expensive)
        await waitUntil("Der synthetisierte Auftrag wird gerade erzeugt") {
            await harness.transport.begunAttempts.count == 1
        }
        let synthesized = try #require(await harness.transport.begunAttempts.last)
        await harness.transport.setReceivedByteCount(400_468_488, for: synthesized)
        await harness.coordinator.networkClassChanged(.unrestricted)
        await gate.open()

        await waitUntil("Der synthetisierte Versuch läuft im WLAN weiter") {
            guard let snapshot = try? await harness.snapshot(row.id) else { return false }
            return snapshot.status == .downloading && snapshot.currentAttemptID == synthesized
        }
        #expect(await harness.transport.cancelledAttempts.contains(synthesized) == false)
        let running = try #require(try await harness.snapshot(row.id))
        #expect(running.cellularSynthesized)
        #expect(harness.deadlines.lastArmedDuration == DownloadPolicy.synthesizedPathWatchTimeout)
    }
}
