import Foundation
import Testing
@testable import IPTVMetadata

/// Gemeinsamer Deckel aller TMDB-Anfragen (B-902, Plan 10.3). Zeitprüfungen kennen nur **Untergrenzen**
/// („wartet mindestens …") mit reichlichem Abstand und keine Obergrenzen — die wären auf einem
/// ausgelasteten Rechner (geteilter Mac, CI) unzuverlässig.
@Suite struct TMDBRequestGateTests {
    private actor Peak {
        private var current = 0
        private(set) var maximum = 0
        func begin() { current += 1; maximum = max(maximum, current) }
        func end() { current -= 1 }
    }

    private func elapsed(_ work: () async throws -> Void) async rethrows -> Duration {
        let clock = ContinuousClock()
        let start = clock.now
        try await work()
        return start.duration(to: clock.now)
    }

    @Test func theMaximumOfConcurrentRequestsIsNeverExceeded() async throws {
        let gate = TMDBRequestGate.test(maxConcurrent: 3)
        let peak = Peak()

        try await withThrowingTaskGroup(of: Void.self) { group in
            for _ in 0..<14 {
                group.addTask {
                    try await gate.enter()
                    await peak.begin()
                    try? await Task.sleep(for: .milliseconds(25))
                    await peak.end()
                    await gate.leave()
                }
            }
            try await group.waitForAll()
        }

        let maximum = await peak.maximum
        #expect(maximum <= 3, "Gleichzeitig \(maximum) statt höchstens 3.")
        #expect(maximum >= 2, "Der Deckel darf nicht serialisieren, was parallel laufen darf.")
        #expect(await gate.runningCount == 0)
    }

    @Test func aMaximumBelowOneIsRaisedToOne() async throws {
        let gate = TMDBRequestGate.test(maxConcurrent: 0)
        #expect(await gate.maxConcurrent == 1)
        try await gate.enter()
        #expect(await gate.runningCount == 1)
        await gate.leave()
        #expect(await gate.runningCount == 0)
    }

    @Test func leavingMoreOftenThanEnteringNeverGoesNegative() async {
        let gate = TMDBRequestGate.test()
        await gate.leave()
        await gate.leave()
        #expect(await gate.runningCount == 0)
    }

    @Test func aCancelledWaiterTakesNoSlot() async throws {
        let gate = TMDBRequestGate.test(maxConcurrent: 1)
        try await gate.enter()

        let waiter = Task { try await gate.enter() }
        try await Task.sleep(for: .milliseconds(80))
        waiter.cancel()
        let result = await waiter.result
        #expect({ if case .failure(let error) = result { error is CancellationError } else { false } }())

        // Auch nach dem Abbruch und nach weiterem Warten bleibt nur der erste Platz belegt.
        try await Task.sleep(for: .milliseconds(80))
        #expect(await gate.runningCount == 1)

        await gate.leave()
        #expect(await gate.runningCount == 0)
        try await gate.enter()
        #expect(await gate.runningCount == 1)
        await gate.leave()
    }

    @Test func anAlreadyCancelledCallerNeverEnters() async {
        let gate = TMDBRequestGate.test()
        let task = Task {
            try? await Task.sleep(for: .seconds(10))
            try await gate.enter()
        }
        task.cancel()
        let result = await task.result
        #expect({ if case .failure = result { true } else { false } }())
        #expect(await gate.runningCount == 0)
    }

    @Test func aThrottleHoldsBackFurtherStartsForTheServerWaitTime() async throws {
        let gate = TMDBRequestGate.test(defaultThrottlePause: .seconds(30))
        try await gate.enter()
        await gate.leaveThrottled(retryAfter: 0.5)
        #expect(await gate.runningCount == 0)

        let waited = try await elapsed { try await gate.enter() }

        #expect(waited >= .milliseconds(350), "Gewartet nur \(waited), erwartet rund 0,5 s.")
        await gate.leave()
    }

    @Test func aThrottleWithoutAHintUsesTheDefaultPause() async throws {
        let gate = TMDBRequestGate.test(defaultThrottlePause: .milliseconds(500))
        try await gate.enter()
        await gate.leaveThrottled(retryAfter: nil)

        let waited = try await elapsed { try await gate.enter() }

        #expect(waited >= .milliseconds(350), "Gewartet nur \(waited), erwartet rund 0,5 s.")
        await gate.leave()
    }

    @Test func aThrottleStopsEveryWaiterNotOnlyTheNextOne() async throws {
        let gate = TMDBRequestGate.test(maxConcurrent: 4)
        try await gate.enter()
        await gate.leaveThrottled(retryAfter: 0.5)

        let waits = try await withThrowingTaskGroup(of: Duration.self) { group in
            for _ in 0..<3 {
                group.addTask {
                    let clock = ContinuousClock()
                    let start = clock.now
                    try await gate.enter()
                    let waited = start.duration(to: clock.now)
                    await gate.leave()
                    return waited
                }
            }
            return try await group.reduce(into: [Duration]()) { $0.append($1) }
        }

        #expect(waits.count == 3)
        for waited in waits { #expect(waited >= .milliseconds(350), "Ein Start ging durch die Pause: \(waited).") }
    }

    @Test func aZeroRetryAfterDoesNotPause() async throws {
        let gate = TMDBRequestGate.test(defaultThrottlePause: .seconds(30))
        try await gate.enter()
        await gate.leaveThrottled(retryAfter: 0)

        // Obergrenze nur als grobes Netz gegen die 30-s-Standardpause, nicht als Zeitzusage.
        let waited = try await elapsed { try await gate.enter() }
        #expect(waited < .seconds(10))
        await gate.leave()
    }

    @Test func theMinimumSpacingSeparatesTwoStarts() async throws {
        let gate = TMDBRequestGate.test(maxConcurrent: 6, minimumSpacing: .milliseconds(300))
        try await gate.enter()

        let waited = try await elapsed { try await gate.enter() }

        #expect(waited >= .milliseconds(200), "Gewartet nur \(waited), erwartet rund 0,3 s.")
        #expect(await gate.runningCount == 2)
        await gate.leave()
        await gate.leave()
    }
}
