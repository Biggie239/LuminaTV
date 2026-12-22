import Foundation
import SwiftData
import Synchronization
import Testing
@testable import IPTVSync

/// B-886: `withExclusiveStoreAccess` — jeder Test mit eigener Instanz.
@Suite(.serialized)
struct ModelContainerBootstrapExclusiveTests {

    private struct Boom: Error {}

    private final class Counter: Sendable {
        private let box = Mutex(0)
        func increment() { box.withLock { $0 += 1 } }
        var count: Int { box.withLock { $0 } }
    }

    private let inMemory: @Sendable () async throws -> ModelContainer = {
        try ModelContainerFactory.makeInMemoryContainer()
    }

    private final class Absent: LocalStoreErasing {
        func erase() throws {}
        func remainingCount() -> Int { 0 }
    }

    @Test func refusesAfterAContainerWasCreated() async throws {
        let bootstrap = ModelContainerBootstrap()
        let live = try await bootstrap.load(using: inMemory)
        withExtendedLifetime(live) {}
        #expect(bootstrap.hasEverCreatedContainer)
        let body = Counter()
        await #expect(throws: StoreRebuildError.containerAlreadyLive) {
            try await bootstrap.withExclusiveStoreAccess { body.increment() }
        }
        #expect(body.count == 0)
    }

    @Test func refusesWhileALoadIsInFlight() async throws {
        let bootstrap = ModelContainerBootstrap()
        let entered = EmergencyGate()
        let release = EmergencyGate()
        let load = Task {
            try await bootstrap.load {
                await entered.open()
                await release.wait()
                return try ModelContainerFactory.makeInMemoryContainer()
            }
        }
        await entered.wait()
        let body = Counter()
        await #expect(throws: StoreRebuildError.loadInFlight) {
            try await bootstrap.withExclusiveStoreAccess { body.increment() }
        }
        #expect(body.count == 0)
        await release.open()
        _ = try await load.value
        #expect(bootstrap.hasEverCreatedContainer)
    }

    @Test func claimBlocksLoadAndRebuildAndIsReleasedAfterwards() async throws {
        let bootstrap = ModelContainerBootstrap()
        let factoryCalls = Counter()
        let counting: @Sendable () async throws -> ModelContainer = {
            factoryCalls.increment()
            return try ModelContainerFactory.makeInMemoryContainer()
        }
        let result: Int = try await bootstrap.withExclusiveStoreAccess {
            await #expect(throws: StoreRebuildError.storesClaimedForErase) {
                try await bootstrap.load(using: counting)
            }
            await #expect(throws: StoreRebuildError.storesClaimedForErase) {
                try await bootstrap.rebuildLocalStoreAndLoad(
                    eraser: Absent(), removeDownloadFiles: {}, using: counting
                )
            }
            #expect(!bootstrap.hasEverCreatedContainer)
            return 42
        }
        #expect(result == 42)
        #expect(factoryCalls.count == 0)

        let live = try await bootstrap.load(using: counting)
        withExtendedLifetime(live) {}
        #expect(factoryCalls.count == 1)
    }

    @Test func aFailingConcurrentLoadNeverReachesTheFactory() async throws {
        let bootstrap = ModelContainerBootstrap()
        let factoryCalls = Counter()
        _ = try await bootstrap.withExclusiveStoreAccess {
            await #expect(throws: StoreRebuildError.storesClaimedForErase) {
                try await bootstrap.load {
                    factoryCalls.increment()
                    throw Boom()
                }
            }
        }
        #expect(factoryCalls.count == 0)
    }

    @Test func claimIsReleasedWhenTheBodyThrows() async throws {
        let bootstrap = ModelContainerBootstrap()
        await #expect(throws: Boom.self) {
            try await bootstrap.withExclusiveStoreAccess { throw Boom() }
        }
        let live = try await bootstrap.load(using: inMemory)
        withExtendedLifetime(live) {}
    }

    @Test func aSecondClaimIsRefusedWhileOneIsHeld() async throws {
        let bootstrap = ModelContainerBootstrap()
        _ = try await bootstrap.withExclusiveStoreAccess {
            await #expect(throws: StoreRebuildError.storesClaimedForErase) {
                try await bootstrap.withExclusiveStoreAccess {}
            }
        }
        try await bootstrap.withExclusiveStoreAccess {}
    }

    @Test func aFailedLoadBeforeTheClaimDoesNotBlockIt() async throws {
        let bootstrap = ModelContainerBootstrap()
        await #expect(throws: Boom.self) {
            try await bootstrap.load { throw Boom() }
        }
        #expect(!bootstrap.hasEverCreatedContainer)
        let body = Counter()
        try await bootstrap.withExclusiveStoreAccess { body.increment() }
        #expect(body.count == 1)
    }

    @Test func resetForTestingClearsTheClaim() async throws {
        let bootstrap = ModelContainerBootstrap()
        try await bootstrap.withExclusiveStoreAccess {
            bootstrap.resetForTesting()
            let live = try await bootstrap.load(using: inMemory)
            withExtendedLifetime(live) {}
        }
        bootstrap.resetForTesting()
        #expect(!bootstrap.hasEverCreatedContainer)
    }
}
