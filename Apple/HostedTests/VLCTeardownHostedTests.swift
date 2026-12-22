import Foundation
import Network
import os
import Testing
import UIKit
import IPTVModels
import IPTVPlayback
import VLCKit
@testable import IPTVPlayer_iOS

// MARK: - B-930 D2-3: Abbau — Freigabe abseits des Hauptthreads (A10, Z4)

/// Wo der Player stirbt und was der Hauptthread davon merkt — **getrennt gemessen** (A10):
/// - die **Freigabe** (Thread und Dauer von `dealloc`), mit einem Player, der seine Freigabe selbst meldet;
/// - die **Lücke des Hauptthreads** während 50 echter Ladevorgänge der Engine (Takt von 5 ms).
///
/// D0b hatte auf dem Hauptthread freigegeben (41–120 ms Lücke); `DeferredPlayerRelease` lässt die letzte
/// Referenz auf einer Hintergrund-Warteschlange fallen. Ob das unter 4.x ohne Absturz und ohne Hauptthread-
/// Freigabe geht, belegt dieser Test über 50 Läufe.
/// Die Freigabe eines `TeardownProbePlayer`, von seinem `deinit` gemeldet.
final class TeardownReleaseSink: Sendable {
    struct Record: Sendable {
        let onMainThread: Bool
        let startedAt: ContinuousClock.Instant
    }

    private let records = OSAllocatedUnfairLock<[Record]>(initialState: [])
    func note(_ record: Record) { records.withLock { $0.append(record) } }
    var all: [Record] { records.withLock { $0 } }
}

/// Ein `VLCMediaPlayer`, der meldet, auf welchem Thread seine Freigabe läuft.
final class TeardownProbePlayer: VLCMediaPlayer, @unchecked Sendable {
    var sink: TeardownReleaseSink?
    deinit { sink?.note(.init(onMainThread: Thread.isMainThread, startedAt: .now)) }
}

@Suite(.serialized) struct VLCTeardownHostedTests {
    private func seconds(_ duration: Duration) -> Double {
        Double(duration.components.seconds) + Double(duration.components.attoseconds) / 1e18
    }

    @MainActor
    @Test func fiftyLoadsReleaseOffTheMainThreadAndKeepTheMainThreadFree() async throws {
        let file = try await ArchiveTestMovie.make(name: "abbau", seconds: 8)
        defer { try? FileManager.default.removeItem(at: file) }
        let sink = TeardownReleaseSink()
        let queue = DispatchQueue(label: "de.lokalwerk.iptv.b930-abbau-freigabe", qos: .utility)
        let markers = OSAllocatedUnfairLock<[ContinuousClock.Instant]>(initialState: [])
        let delay = 0.2

        // (1) Freigabe: 50 echte Player, geöffnet, gestoppt und über `DeferredPlayerRelease` freigegeben.
        for index in 0..<50 {
            let probe = TeardownProbePlayer()
            probe.sink = sink
            probe.media = VLCMedia(url: file)
            probe.play()
            try? await Task.sleep(for: .milliseconds(80))
            probe.stop()
            DeferredPlayerRelease.release(probe, after: delay, on: queue)
            // Die Marke läuft hinter der Freigabe auf derselben seriellen Warteschlange: ihr Abstand zum
            // `deinit` ist die Dauer der Freigabe (mit 1 ms Vorlauf).
            queue.asyncAfter(deadline: .now() + delay + 0.001) { markers.withLock { $0.append(.now) } }
            if index % 10 == 9 { try? await Task.sleep(for: .milliseconds(50)) }
        }
        #expect(await EngineRig().waitUntil(10) { sink.all.count == 50 && markers.withLock { $0.count } == 50 },
                "Nicht alle Player freigegeben: \(sink.all.count) von 50")
        let released = sink.all
        #expect(released.allSatisfy { !$0.onMainThread }, "\(released.filter(\.onMainThread).count) Freigaben liefen auf dem Hauptthread")
        let durations = zip(released, markers.withLock { $0 }).map { seconds($1 - $0.startedAt) - 0.001 }
        let slowestRelease = durations.max() ?? 0
        print("B-930 Abbau: Freigabe abseits des Hauptthreads, längste Freigabe \(slowestRelease * 1000) ms (50 Läufe)")

        // (2) Hauptthread: 50 Ladevorgänge der Engine, dabei ein 5-ms-Takt auf dem Hauptthread.
        let engine = VLCPlaybackEngine()
        defer { engine.teardown() }
        let ticker = Task { @MainActor () -> Double in
            var last = ContinuousClock.now
            var maxGap = 0.0
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(5))
                let now = ContinuousClock.now
                maxGap = max(maxGap, seconds(last.duration(to: now)) - 0.005)
                last = now
            }
            return maxGap
        }
        for index in 0..<50 {
            engine.load(EngineRig.movie(file, id: "b930-abbau-\(index)"))
            engine.play()
            try? await Task.sleep(for: .milliseconds(60))
        }
        ticker.cancel()
        let maxGap = await ticker.value
        print("B-930 Abbau: größte Lücke des Hauptthreads über 50 Ladevorgänge \(maxGap * 1000) ms")
        #expect(maxGap < 0.25, "Hauptthread-Lücke \(maxGap * 1000) ms über 50 Ladevorgänge")
    }
}
