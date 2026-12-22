import SwiftUI
import Synchronization
import Testing
@testable import IPTVSync
@testable import IPTVPlayer_iOS

#if DEBUG
/// B-898 R7c: Der Serien-Rastertest läuft **nicht** durch die prozessweite Katalogreparatur.
///
/// `SeriesGroupGridScreen.fetchPage` wartet vor jedem Lesen auf `SeriesDirectoryHealCoordinator.shared`. Das
/// Gegenstück hält für einen Altbestand (ohne aktuellen Ableitungsstempel) das `CacheTableMutationGate` — und im
/// Host kann ein anderer Test oder ein Hintergrundjob es gerade exklusiv halten. Der Messbestand trägt deshalb den
/// aktuellen Stempel (`PosterGridMeasureHarness.seed`), und die Reparatur ist für ihn nicht nötig.
///
/// Der Test hält das Gate **exklusiv** und rendert das Serien-Raster; es muss seine Karten zeigen, statt zu hängen.
@Suite @MainActor struct PosterGridSeriesIsolationHostedTests {
    private struct NotAcquired: Error, CustomStringConvertible {
        var description: String { "CacheTableMutationGate wurde nicht exklusiv erworben (keine Bestätigung nach 5 s)" }
    }

    /// Hält das Gate exklusiv, bis `release()` kommt. Den Erwerb bestätigt der Halter **aus dem Inneren** von
    /// `withExclusiveAccess`; ohne Bestätigung bricht der Test mit eindeutiger Meldung ab.
    private final class GateHolder: @unchecked Sendable {
        private let stream = AsyncStream<Void>.makeStream()
        private var task: Task<Void, Error>?
        private let acquired = Mutex(false)

        func hold() async throws {
            let events = stream.stream
            task = Task {
                try await CacheTableMutationGate.withExclusiveAccess {
                    self.acquired.withLock { $0 = true }
                    for await _ in events { break }
                }
            }
            for _ in 0..<250 {
                if acquired.withLock({ $0 }) { return }
                try? await Task.sleep(for: .milliseconds(20))
            }
            stream.continuation.finish()
            task?.cancel()
            throw NotAcquired()
        }

        func release() async {
            stream.continuation.finish()
            _ = try? await task?.value
        }
    }

    @Test func theSeriesGridRendersWhileTheCacheGateIsHeldExclusively() async throws {
        let holder = GateHolder()
        try await holder.hold()
        let result: PosterGridMeasureHarness.Measurement
        do {
            result = try await PosterGridMeasureHarness.render(.series, width: 393, options: .init(channelCount: nil))
        } catch {
            await holder.release()
            throw error
        }
        await holder.release()
        #expect(result.cards.count >= 6, "Serien-Raster hängt am gehaltenen Cache-Zugriff: \(result.cards.count) Karten")
    }
}
#endif
