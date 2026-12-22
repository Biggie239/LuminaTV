import Foundation
import SwiftData
import Testing
@testable import IPTVSync

@Suite
struct ModelContainerBootstrapTests {

    @Test func concurrentLoadsShareOneFactoryCall() async throws {
        ModelContainerBootstrap.shared.resetForTesting()
        let counter = CallCounter()
        let factory: @Sendable () async throws -> ModelContainer = {
            await counter.increment()
            try await Task.sleep(for: .milliseconds(40))
            return try ModelContainerFactory.makeInMemoryContainer()
        }

        async let first = ModelContainerBootstrap.shared.load(using: factory)
        try await Task.sleep(for: .milliseconds(10))
        async let second = ModelContainerBootstrap.shared.load(using: factory)
        _ = try await (first, second)

        #expect(await counter.value == 1)
    }

    @Test func cancelledWaiterLeavesSharedLoadRunning() async throws {
        ModelContainerBootstrap.shared.resetForTesting()
        let counter = CallCounter()
        let gate = AsyncGate()
        let factory: @Sendable () async throws -> ModelContainer = {
            await counter.increment()
            await gate.open()
            try await Task.sleep(for: .milliseconds(150))
            return try ModelContainerFactory.makeInMemoryContainer()
        }

        let firstWaiter = Task {
            try await ModelContainerBootstrap.shared.load(using: factory)
        }
        await gate.wait()
        firstWaiter.cancel()

        // Zweiten Aufruf noch während des laufenden Aufbaus — nicht erst danach,
        // sonst wäre der In-Flight-Slot schon freigegeben und eine zweite Factory erlaubt.
        let secondWaiter = Task {
            try await ModelContainerBootstrap.shared.load(using: {
                await counter.increment()
                return try ModelContainerFactory.makeInMemoryContainer()
            })
        }

        _ = await firstWaiter.result
        _ = try await secondWaiter.value

        #expect(await counter.value == 1)
    }
}

private actor CallCounter {
    private(set) var value = 0

    func increment() {
        value += 1
    }
}

/// Einfaches einmaliges Tor: der Worker öffnet, der Test wartet darauf.
private actor AsyncGate {
    private var continuation: CheckedContinuation<Void, Never>?
    private var isOpen = false

    func open() {
        isOpen = true
        continuation?.resume()
        continuation = nil
    }

    func wait() async {
        if isOpen { return }
        await withCheckedContinuation { continuation in
            self.continuation = continuation
        }
    }
}
