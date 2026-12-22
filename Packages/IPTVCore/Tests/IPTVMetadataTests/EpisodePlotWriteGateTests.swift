import Testing
@testable import IPTVMetadata

@Suite struct EpisodePlotWriteGateTests {
    private actor Events {
        private var values: [String] = []

        func append(_ value: String) { values.append(value) }
        func snapshot() -> [String] { values }
    }

    @Test func sameSeasonWaitsForTheActiveWrite() async throws {
        let gate = EpisodePlotWriteGate()
        let key = EpisodePlotWriteGate.Key(tmdbID: 42, season: 1, contentLanguageRawValue: "de")
        let events = Events()
        let (entered, signalEntered) = AsyncStream<Void>.makeStream()
        let (release, signalRelease) = AsyncStream<Void>.makeStream()

        let first = Task {
            await gate.withExclusiveAccess(for: key) {
                await events.append("first")
                signalEntered.yield()
                var iterator = release.makeAsyncIterator()
                _ = await iterator.next()
                await events.append("first-finished")
            }
        }
        var enteredIterator = entered.makeAsyncIterator()
        _ = await enteredIterator.next()

        let second = Task {
            await gate.withExclusiveAccess(for: key) {
                await events.append("second")
            }
        }
        await Task.yield()
        #expect(await events.snapshot() == ["first"])

        signalRelease.yield()
        await first.value
        await second.value
        #expect(await events.snapshot() == ["first", "first-finished", "second"])
    }

}
