import Foundation
import SwiftData
import Testing
import IPTVModels
import IPTVPlayback
import IPTVSync
@testable import IPTVPlayerSession

/// B-930 V1.2: Die Sitzung gibt der Engine die Soll-Laufzeit mit — nur fürs Ende-Urteil, nie für
/// Anzeige oder Fortsetzpunkt (U4).
@MainActor
@Suite("PlayerSessionModel – Soll-Laufzeit (B-930)")
struct PlayerSessionExpectedDurationTests {
    private func startedSession(
        item: PlayableItem, source: SourceSnapshot, seed: (ModelContainer) throws -> Void = { _ in }
    ) async throws -> (SessionHarness, Task<Void, Never>) {
        let harness = try SessionHarness(item: item, source: source)
        try seedSessionSource(source, in: harness.container)
        try seed(harness.container)
        let run = Task { @MainActor in await harness.model.resolveAndLoad(isAutoplayEnabled: false) }
        await sessionWaitUntil("Engine wird gebaut") {
            harness.factory.engines.count == 1 && !harness.factory.engines[0].loadCalls.isEmpty
        }
        return (harness, run)
    }

    private func finish(_ harness: SessionHarness, _ run: Task<Void, Never>) async {
        harness.factory.engines[0].finishStateStream()
        await run.value
    }

    private func seedDetail(_ container: ModelContainer, sourceID: UUID, streamID: String, seconds: Int?) throws {
        let context = ModelContext(container)
        context.insert(CachedProviderDetail(sourceID: sourceID, streamID: streamID, durationSeconds: seconds))
        try context.save()
    }

    @Test("Film: die Laufzeit des Anbieters aus dem Cache geht als Soll-Laufzeit an die Engine")
    func movieTakesTheProviderRuntime() async throws {
        let source = makeSessionSource()
        let item = sessionItem(streamID: "film-1", kind: .vod, sourceID: source.id)
        let (harness, run) = try await startedSession(item: item, source: source) {
            try seedDetail($0, sourceID: source.id, streamID: "film-1", seconds: 5_400)
        }
        #expect(harness.factory.engines[0].loadCalls.first?.expectedDuration == 5_400)
        await finish(harness, run)
    }

    @Test("Film ohne Cache-Zeile, ohne Angabe oder mit unbrauchbarer Angabe: keine Soll-Laufzeit")
    func movieWithoutUsableRuntime() async throws {
        let source = makeSessionSource()
        for (streamID, seconds) in [("ohne-zeile", Int?.none), ("ohne-angabe", nil), ("null", 0), ("negativ", -5)] {
            let item = sessionItem(streamID: streamID, kind: .vod, sourceID: source.id)
            let (harness, run) = try await startedSession(item: item, source: source) { container in
                if streamID != "ohne-zeile" { try seedDetail(container, sourceID: source.id, streamID: streamID, seconds: seconds) }
            }
            #expect(harness.factory.engines[0].loadCalls.first?.expectedDuration == nil, "\(streamID)")
            await finish(harness, run)
        }
    }

    @Test("Eine Cache-Zeile einer anderen Quelle oder eines anderen Films zählt nicht")
    func foreignRowsDoNotCount() async throws {
        let source = makeSessionSource()
        let item = sessionItem(streamID: "film-2", kind: .vod, sourceID: source.id)
        let (harness, run) = try await startedSession(item: item, source: source) {
            try seedDetail($0, sourceID: UUID(), streamID: "film-2", seconds: 7_000)
            try seedDetail($0, sourceID: source.id, streamID: "anderer", seconds: 8_000)
        }
        #expect(harness.factory.engines[0].loadCalls.first?.expectedDuration == nil)
        await finish(harness, run)
    }

    @Test("Folge: die Laufzeit steht im Item und geht an die Engine; Live bekommt nie eine")
    func episodeCarriesItsOwnRuntimeAndLiveNone() async throws {
        let source = makeSessionSource()
        let episode = PlayableItem(
            streamID: "folge-1", title: "Serie — Folge", kind: .series, containerExtension: "mkv",
            sourceID: source.id, seriesTitle: "Serie", expectedDurationSeconds: 2_700
        )
        let (harness, run) = try await startedSession(item: episode, source: source)
        #expect(harness.factory.engines[0].loadCalls.first?.expectedDuration == 2_700)
        await finish(harness, run)

        let live = PlayableItem(
            streamID: "sender", title: "Sender", kind: .live, containerExtension: "ts",
            sourceID: source.id, expectedDurationSeconds: 3_000
        )
        let (liveHarness, liveRun) = try await startedSession(item: live, source: source) {
            try seedDetail($0, sourceID: source.id, streamID: "sender", seconds: 3_000)
        }
        #expect(liveHarness.factory.engines[0].loadCalls.first?.expectedDuration == nil)
        await finish(liveHarness, liveRun)
    }
}
