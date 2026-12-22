import Foundation
import Testing
@testable import IPTVMetadata

/// B-972: Die sichtbare Folie der Start-Bühne geht den Suchen der Reihen vor — ohne eine Anfrage mehr und ohne den
/// gemeinsamen Deckel zu dehnen.
@Suite struct TMDBRequestGatePrecedenceTests {
    private actor Order {
        private(set) var names: [String] = []
        func note(_ name: String) { names.append(name) }
    }

    @Test func aWaitingRequestWithPrecedenceStartsBeforeEverythingInTheQueue() async throws {
        let gate = TMDBRequestGate.test(maxConcurrent: 1)
        let order = Order()
        try await gate.enter()
        let queue = (0..<6).map { index in
            Task {
                try await gate.enter()
                await order.note("reihe \(index)")
                await gate.leave()
            }
        }
        try await Task.sleep(for: .milliseconds(60))
        let stage = Task {
            try await TMDBRequestGate.$hasPrecedence.withValue(true) { try await gate.enter() }
            await order.note("bühne")
            await gate.leave()
        }
        try await Task.sleep(for: .milliseconds(60))
        #expect(await gate.runningCount == 1, "der Vortritt dehnt den Deckel nicht")
        await gate.leave()
        try await stage.value
        for task in queue { try await task.value }
        #expect(await order.names.first == "bühne")
        #expect(await order.names.count == 7, "danach kommen alle anderen dran")
        #expect(await gate.runningCount == 0)
    }

    /// Ein abgebrochener Wartender mit Vortritt hält niemanden mehr auf.
    @Test func aCancelledRequestWithPrecedenceReleasesTheQueue() async throws {
        let gate = TMDBRequestGate.test(maxConcurrent: 1)
        try await gate.enter()
        let stage = Task { try await TMDBRequestGate.$hasPrecedence.withValue(true) { try await gate.enter() } }
        try await Task.sleep(for: .milliseconds(40))
        stage.cancel()
        await #expect(throws: CancellationError.self) { try await stage.value }
        await gate.leave()
        try await gate.enter()
        #expect(await gate.runningCount == 1)
    }
}
