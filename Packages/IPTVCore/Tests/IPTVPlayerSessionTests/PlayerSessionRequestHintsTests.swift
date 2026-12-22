import Foundation
import Testing
import IPTVModels
import IPTVPlayback
import IPTVSync
@testable import IPTVPlayerSession

/// B-893: Anfrage-Header erreichen die Engine beim Erststart; die Fehlernachfrage ohne Header
/// entfällt, weil sie über einen Sender ohne seine Header urteilen würde.
@MainActor
@Suite("PlayerSessionModel – Anfrage-Header (B-893)")
struct PlayerSessionRequestHintsTests {
    private static let hints = StreamRequestHints(userAgent: "StartAgent", referer: "https://example.com/")

    private func startedSession(hints: StreamRequestHints?) async throws -> (SessionHarness, Task<Void, Never>) {
        let source = makeSessionSource()
        let harness = try SessionHarness(item: sessionItem(kind: .vod, sourceID: source.id), source: source)
        try seedSessionSource(source, in: harness.container)
        await harness.resolver.setRequestHints(hints)
        let run = Task { @MainActor in await harness.model.resolveAndLoad(isAutoplayEnabled: false) }
        await sessionWaitUntil("Engine wird gebaut") {
            harness.factory.engines.count == 1 && harness.model.engine != nil
        }
        return (harness, run)
    }

    @Test("Erststart: die Header gehen mit dem Medium an die Engine und in die Sitzung")
    func firstStartCarriesHints() async throws {
        let (harness, run) = try await startedSession(hints: Self.hints)
        #expect(harness.factory.makeCalls.first?.requestHints == Self.hints)
        #expect(harness.factory.engines[0].loadCalls.first?.requestHints == Self.hints)
        #expect(harness.model.currentRequestHints == Self.hints)
        harness.factory.engines[0].finishStateStream()
        await run.value
    }

    @Test("Erststart ohne Header lässt alles beim Alten")
    func firstStartWithoutHints() async throws {
        let (harness, run) = try await startedSession(hints: nil)
        #expect(harness.factory.engines[0].loadCalls.first?.requestHints == nil)
        #expect(harness.model.currentRequestHints == nil)
        harness.factory.engines[0].finishStateStream()
        await run.value
    }

    @Test("Mit Headern entfällt die Fehlernachfrage, ohne Header läuft sie")
    func refusalProbeIsSkippedForHintedStreams() async throws {
        let (hinted, hintedRun) = try await startedSession(hints: Self.hints)
        await hinted.refusalProbe.setResult(.providerRefusesTitle)
        hinted.factory.engines[0].emit(.failed(.loadFailed("provider")))
        await sessionDrain()
        #expect(await hinted.refusalProbe.calls.isEmpty)
        await hintedRun.value

        let (plain, plainRun) = try await startedSession(hints: nil)
        await plain.refusalProbe.setResult(.providerRefusesTitle)
        plain.factory.engines[0].emit(.failed(.loadFailed("provider")))
        await sessionWaitUntil("Nachfrage läuft") { await plain.refusalProbe.calls.count == 1 }
        await plainRun.value
    }

    @Test("B-893: der Neuaufbau nach dem Warten trägt die Header des Senders weiter")
    func providerWait_rebuildKeepsRequestHints() async throws {
        let hints = try #require(StreamRequestHints(userAgent: "WaitAgent", referer: nil))
        let waitTests = PlayerSessionProviderWaitTests()
        let running = try await waitTests.start(requestHints: hints)
        let harness = running.harness
        await waitTests.letWindowExpire(running, expecting: 1)
        await waitTests.letRetryDelayExpire(running, engineCount: 2)

        #expect(harness.factory.makeCalls[0].requestHints == hints)
        #expect(harness.factory.makeCalls[1].requestHints == hints)
        #expect(harness.factory.engines[1].loadCalls.first?.requestHints == hints)
        running.run.cancel()
        await running.run.value
    }
}
