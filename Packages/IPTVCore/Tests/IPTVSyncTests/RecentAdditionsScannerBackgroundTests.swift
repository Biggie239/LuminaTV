import Foundation
import SwiftData
import Synchronization
import Testing
import IPTVModels
@testable import IPTVSync

/// Der Neuzugangs-Scan darf die Hauptwarteschlange nicht belegen, auch wenn sein Aufrufer auf dem
/// Hauptakteur lebt (`CatalogHeroStore`). Gemessen wird am Scan selbst: `includeGroup` läuft je
/// Zeile auf dem Thread des Scans.
///
/// Bewusst nicht als Test festgehalten: dass der DIREKTE Aufruf vom Hauptakteur auf dem
/// Hauptthread scannt. Das war am 2026-10-07 im iOS-26.5-Simulator so, ist aber Verhalten des
/// Frameworks — eine spätere Fassung, die es besser macht, soll diese Suite nicht rot färben.
@Suite("RecentAdditionsScanner · abseits des Aufrufers")
@MainActor
struct RecentAdditionsScannerBackgroundTests {
    private func seededContainer(rows: Int = 3) throws -> (ModelContainer, UUID) {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let sourceID = UUID()
        let context = container.mainContext
        let source = Source(kind: .m3uURL, displayName: "Test")
        source.id = sourceID
        context.insert(source)
        for index in 0..<rows {
            context.insert(CachedChannel(
                streamID: "film-\(index)", name: "Film \(index)", groupTitle: "Filme", kind: .vod,
                sourceID: sourceID
            ))
        }
        try context.save()
        return (container, sourceID)
    }

    @Test func scanOffCallerExecutorLeavesTheMainThreadFree() async throws {
        let (container, sourceID) = try seededContainer()
        let threads = Mutex<[Bool]>([])

        let additions = try await RecentAdditionsScanner.scanOffCallerExecutor(
            modelContainer: container, kind: .vod, sourceID: sourceID,
            includeGroup: { _ in
                threads.withLock { $0.append(Thread.isMainThread) }
                return true
            },
            locks: .off
        )

        #expect(additions.additions.count == 3)
        #expect(threads.withLock { $0 } == [false, false, false])
    }

    @Test func anAlreadyCancelledCallerGetsNoScan() async throws {
        let (container, sourceID) = try seededContainer()
        let inspected = Mutex(0)

        let caller = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await RecentAdditionsScanner.scanOffCallerExecutor(
                modelContainer: container, kind: .vod, sourceID: sourceID,
                includeGroup: { _ in
                    inspected.withLock { $0 += 1 }
                    return true
                },
                locks: .off
            )
        }

        await #expect(throws: CancellationError.self) { try await caller.value }
        #expect(inspected.withLock { $0 } == 0)
    }

    /// Was die Filter-Closure des Abbruch-Tests beobachtet hat.
    private struct GateObservations {
        var inspected = 0
        var ranOnMainThread = false
        var gateTimedOut = false
    }

    /// Der Abbruch des Aufrufers erreicht den laufenden Scan: Die erste Zeile hält an, bis der
    /// Abbruch ausgesprochen ist, die nächste Zeile kommt nicht mehr dran.
    ///
    /// **Der Handshake hat für jeden Fehlerweg einen Ausgang**, damit ein kaputter Scan einen
    /// Befund liefert statt eines hängenden Laufs: Der Strom endet mit der Aufrufer-Task (früher
    /// Fehler, leerer Scan); auf dem Hauptthread wartet die Closure gar nicht erst (sie sperrte
    /// sonst genau den Thread, der sie freigeben soll); und das Tor hat eine Frist. Die Frist
    /// sichert nur gegen Hänger — die Reihenfolge bestimmt weiterhin der Handshake.
    @Test func cancellingTheCallerStopsARunningScan() async throws {
        let (container, sourceID) = try seededContainer()
        let observations = Mutex(GateObservations())
        let proceed = DispatchSemaphore(value: 0)
        let (firstRow, firstRowReached) = AsyncStream<Void>.makeStream()

        let caller = Task {
            defer { firstRowReached.finish() }
            return try await RecentAdditionsScanner.scanOffCallerExecutor(
                modelContainer: container, kind: .vod, sourceID: sourceID,
                includeGroup: { _ in
                    let isFirstRow = observations.withLock { state in
                        state.inspected += 1
                        return state.inspected == 1
                    }
                    guard isFirstRow else { return true }
                    guard !Thread.isMainThread else {
                        observations.withLock { $0.ranOnMainThread = true }
                        firstRowReached.yield()
                        return true
                    }
                    firstRowReached.yield()
                    if proceed.wait(timeout: .now() + .seconds(30)) == .timedOut {
                        observations.withLock { $0.gateTimedOut = true }
                    }
                    return true
                },
                locks: .off
            )
        }

        var reachedFirstRow = false
        for await _ in firstRow {
            reachedFirstRow = true
            break
        }
        caller.cancel()
        proceed.signal()
        let result = await caller.result
        let seen = observations.withLock { $0 }

        #expect(reachedFirstRow)
        #expect(!seen.ranOnMainThread)
        #expect(!seen.gateTimedOut)
        #expect(throws: CancellationError.self) { try result.get() }
        #expect(seen.inspected == 1)
    }
}
