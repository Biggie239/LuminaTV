import Foundation
import SwiftData
import Testing
@testable import IPTVSync

/// B-871: `rebuildLocalStoreAndLoad` — jeder Test mit eigener Bootstrap-Instanz, damit kein
/// Zustand mit `ModelContainerBootstrapTests` (geteilter Singleton) über Kreuz läuft.
@Suite(.serialized)
struct ModelContainerBootstrapRebuildTests {

    private final class StubEraser: LocalStoreErasing, @unchecked Sendable {
        private let lock = NSLock()
        private var _eraseCalls = 0
        let failure: (any Error)?
        init(failure: (any Error)? = nil) { self.failure = failure }
        var eraseCalls: Int { lock.withLock { _eraseCalls } }
        func erase() throws {
            lock.withLock { _eraseCalls += 1 }
            if let failure { throw failure }
        }
        func remainingCount() -> Int { failure == nil ? 0 : 1 }
    }

    private final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var value = 0
        func increment() { lock.withLock { value += 1 } }
        var count: Int { lock.withLock { value } }
    }

    private struct Boom: Error {}

    private let inMemory: @Sendable () async throws -> ModelContainer = {
        try ModelContainerFactory.makeInMemoryContainer()
    }

    @Test func refusesWhileALiveContainerExists() async throws {
        let bootstrap = ModelContainerBootstrap()
        let live = try await bootstrap.load(using: inMemory)
        withExtendedLifetime(live) {}
        let eraser = StubEraser()
        let downloads = Counter()

        await #expect(throws: StoreRebuildError.containerAlreadyLive) {
            try await bootstrap.rebuildLocalStoreAndLoad(
                eraser: eraser,
                removeDownloadFiles: { downloads.increment() },
                using: inMemory
            )
        }
        #expect(eraser.eraseCalls == 0)
        #expect(downloads.count == 0)
    }

    @Test func eraseFailureSkipsFactoryAndDownloadsAndStaysRepeatable() async throws {
        let bootstrap = ModelContainerBootstrap()
        let factoryCalls = Counter()
        let downloads = Counter()
        let eraser = StubEraser(failure: LocalStoreEraserError.residualFiles(count: 1))

        await #expect(throws: LocalStoreEraserError.residualFiles(count: 1)) {
            try await bootstrap.rebuildLocalStoreAndLoad(
                eraser: eraser,
                removeDownloadFiles: { downloads.increment() },
                using: { factoryCalls.increment(); return try ModelContainerFactory.makeInMemoryContainer() }
            )
        }
        #expect(factoryCalls.count == 0)
        #expect(downloads.count == 0)

        // Wiederholbar: der Slot ist frei, ein zweiter Versuch läuft.
        await #expect(throws: LocalStoreEraserError.residualFiles(count: 1)) {
            try await bootstrap.rebuildLocalStoreAndLoad(
                eraser: eraser, removeDownloadFiles: {}, using: inMemory
            )
        }
        #expect(eraser.eraseCalls == 2)
    }

    @Test func downloadPortFailureIsNotFatal() async throws {
        let bootstrap = ModelContainerBootstrap()
        let eraser = StubEraser()
        let container = try await bootstrap.rebuildLocalStoreAndLoad(
            eraser: eraser,
            removeDownloadFiles: { throw Boom() },
            using: inMemory
        )
        withExtendedLifetime(container) {}
        #expect(eraser.eraseCalls == 1)
    }

    @Test func rebuildAfterFailedLoadRunsEraseDownloadsThenFactory() async throws {
        let bootstrap = ModelContainerBootstrap()
        await #expect(throws: Boom.self) {
            try await bootstrap.load(using: { throw Boom() })
        }
        let order = OrderLog()
        let eraser = OrderEraser(log: order)
        let container = try await bootstrap.rebuildLocalStoreAndLoad(
            eraser: eraser,
            removeDownloadFiles: { order.append("downloads") },
            using: { order.append("factory"); return try ModelContainerFactory.makeInMemoryContainer() }
        )
        withExtendedLifetime(container) {}
        #expect(order.entries == ["erase", "downloads", "factory"])
    }

    @Test func rebuildIsRefusedWhileLoadIsInFlight() async throws {
        let bootstrap = ModelContainerBootstrap()
        let release = AsyncStream<Void>.makeStream()
        let loading = Task {
            try await bootstrap.load(using: {
                for await _ in release.stream { break }
                return try ModelContainerFactory.makeInMemoryContainer()
            })
        }
        try await Task.sleep(for: .milliseconds(50))
        let eraser = StubEraser()
        await #expect(throws: StoreRebuildError.loadInFlight) {
            try await bootstrap.rebuildLocalStoreAndLoad(
                eraser: eraser, removeDownloadFiles: {}, using: inMemory
            )
        }
        #expect(eraser.eraseCalls == 0)
        release.continuation.yield()
        _ = try await loading.value
    }
}

private final class OrderLog: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [String] = []
    func append(_ entry: String) { lock.withLock { items.append(entry) } }
    var entries: [String] { lock.withLock { items } }
}

private struct OrderEraser: LocalStoreErasing {
    let log: OrderLog
    func erase() throws { log.append("erase") }
    func remainingCount() -> Int { 0 }
}
