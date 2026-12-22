import Foundation
import SwiftData
import Testing
import IPTVModels
import IPTVSync
@testable import IPTVPlayback
@testable import IPTVPlayerSession

/// Die Kernzusage dieses PRs: Der Engine-Wechsel beim Zappen wird an der **tatsächlich
/// laufenden** Engine gemessen, nicht an einer Vorhersage über sie.
///
/// Die Fälle laufen bewusst über einen echten `EngineRouter` mit beiden Stellungen des Schalters
/// „Nativen Player nutzen wenn möglich" — dieselbe Verzweigung, dasselbe Zappziel, nur die
/// Einstellung unterscheidet sich. Ein Aufbau, in dem der Testdoppelgänger seine Antwort selbst
/// gesetzt bekommt, hätte hier nur sich selbst geprüft.
@MainActor
@Suite("PlayerSessionModel – Engine-Wechsel beim Zappen")
struct PlayerSessionEngineSwitchTests {
    /// Ein laufender Live-Player auf einem TS-Rohstream. TS ist in **beiden** Schalterstellungen
    /// ein VLC-Fall — die laufende Engine ist damit in beiden Fällen dieselbe, und der Unterschied
    /// im Ausgang kann nur vom Zappziel kommen.
    /// Ein gestarteter Live-Player samt seiner Engine und dem noch laufenden Beobachtungslauf.
    private struct StartedLiveSession {
        let harness: SessionHarness
        let engine: FakePlaybackEngine
        let run: Task<Void, Never>
    }

    private func startedLiveSession(prefersNativePlayer: Bool) async throws -> StartedLiveSession {
        let source = makeSessionSource()
        let harness = try SessionHarness(
            item: sessionItem(kind: .live, sourceID: source.id, containerExtension: "ts"),
            source: source
        )
        try seedSessionSource(source, in: harness.container)
        harness.factory.router = EngineRouter(prefersNativePlayer: prefersNativePlayer)
        await harness.resolver.setResult(.success(URL(string: "https://example.invalid/live.ts")!))

        let run = Task { @MainActor in
            await harness.model.resolveAndLoad(isAutoplayEnabled: false)
        }
        await sessionWaitUntil("Live-Engine wird gebaut") {
            harness.factory.engines.count == 1 && harness.model.engine != nil
        }
        let engine = try #require(harness.factory.engines.first)
        return StartedLiveSession(harness: harness, engine: engine, run: run)
    }

    private func zapSelection(
        to snapshot: CachedChannelSnapshot
    ) -> LiveZapNavigationSession<CachedChannelSnapshot>.Selection {
        LiveZapNavigationSession<CachedChannelSnapshot>.Selection(
            generation: 1,
            commandSerial: 1,
            requestID: nil,
            element: snapshot,
            rawIndex: 0,
            window: LiveZapWindow(
                elements: [snapshot], offset: 0, totalCount: 1, currentIndex: 0, cap: 5
            )
        )
    }

    private func nativeCandidate(sourceID: UUID) -> CachedChannelSnapshot {
        CachedChannelSnapshot(
            streamID: "next-live",
            name: "Nächster Sender",
            tvgID: nil,
            streamURL: "https://example.invalid/next.mp4",
            kind: .live,
            containerExtension: "mp4",
            sourceID: sourceID
        )
    }

    @Test("B-562: Ein MP4-Zappziel baut bei eingeschaltetem Systemplayer neu auf")
    func nativeTargetSchedulesRebuildWhenNativePlayerIsPreferred() async throws {
        let started = try await startedLiveSession(prefersNativePlayer: true)
        let harness = started.harness
        let sourceID = try #require(harness.source?.id)
        let target = nativeCandidate(sourceID: sourceID)

        let outcome = harness.model.zap.applyCommittedZap(
            selection: zapSelection(to: target),
            stream: ResolvedStream(url: URL(string: "https://example.invalid/next.mp4")!)
        )

        #expect(outcome == .scheduledRebuild)
        // Die laufende VLC-Engine wird NICHT weiterbenutzt — sie trägt weiterhin nur den
        // ursprünglichen Live-Ladevorgang. Stattdessen merkt sich die Sitzung das Ziel und zählt
        // den Auflösungslauf hoch.
        #expect(started.engine.loadCalls.count == 1)
        #expect(started.engine.loadCalls.last?.streamType == .ts)
        #expect(harness.model.resolveAttempt == 1)
        #expect(harness.model.pendingResolvedZapMediaItem?.id == "next-live")

        started.engine.finishStateStream()
        await started.run.value
    }

    @Test("B-562: Dasselbe MP4-Zappziel lädt bei ausgeschaltetem Systemplayer in place")
    func nativeTargetLoadsInPlaceWhenVLCPlaysEverything() async throws {
        let started = try await startedLiveSession(prefersNativePlayer: false)
        let harness = started.harness
        let sourceID = try #require(harness.source?.id)
        let target = nativeCandidate(sourceID: sourceID)
        let playCountBeforeZap = started.engine.playCount

        let outcome = harness.model.zap.applyCommittedZap(
            selection: zapSelection(to: target),
            stream: ResolvedStream(url: URL(string: "https://example.invalid/next.mp4")!)
        )

        #expect(outcome == .loadedInPlace)
        // Zweiter Ladevorgang auf DERSELBEN Engine: erst der ursprüngliche Live-Stream, dann das
        // Zappziel.
        #expect(started.engine.loadCalls.count == 2)
        #expect(started.engine.loadCalls.last?.id == "next-live")
        #expect(started.engine.playCount == playCountBeforeZap + 1)
        #expect(harness.model.resolveAttempt == 0)
        #expect(harness.model.pendingResolvedZapMediaItem == nil)

        started.engine.finishStateStream()
        await started.run.value
    }

    private static let hints = StreamRequestHints(userAgent: "ZapAgent", referer: nil)

    @Test("B-893: ein Zappziel mit Headern bleibt trotz Systemplayer-Schalter in place auf VLC")
    func hintedTargetLoadsInPlaceEvenWhenNativePlayerIsPreferred() async throws {
        let started = try await startedLiveSession(prefersNativePlayer: true)
        let harness = started.harness
        let sourceID = try #require(harness.source?.id)
        let target = nativeCandidate(sourceID: sourceID)

        let outcome = harness.model.zap.applyCommittedZap(
            selection: zapSelection(to: target),
            stream: ResolvedStream(
                url: URL(string: "https://example.invalid/next.mp4")!, requestHints: Self.hints
            )
        )

        // Ohne Header wäre dasselbe Ziel ein Neuaufbau auf AVKit (siehe Test oben).
        #expect(outcome == .loadedInPlace)
        #expect(started.engine.loadCalls.last?.requestHints == Self.hints)
        #expect(harness.model.currentRequestHints == Self.hints)
        #expect(harness.model.resolveAttempt == 0)

        // Der nächste Sender ohne Header räumt die Header der Sitzung wieder ab.
        let plain = harness.model.zap.applyCommittedZap(
            selection: zapSelection(to: target),
            stream: ResolvedStream(url: URL(string: "https://example.invalid/other.ts")!)
        )
        #expect(plain == .loadedInPlace)
        #expect(started.engine.loadCalls.last?.requestHints == nil)
        #expect(harness.model.currentRequestHints == nil)

        started.engine.finishStateStream()
        await started.run.value
    }

    @Test("Ohne laufende Engine wird ein bestätigtes Zappziel gar nicht angewandt")
    func committedZapWithoutEngineIsNotApplied() throws {
        let source = makeSessionSource()
        let harness = try SessionHarness(
            item: sessionItem(kind: .live, sourceID: source.id, containerExtension: "ts"),
            source: source
        )
        let target = nativeCandidate(sourceID: source.id)

        let outcome = harness.model.zap.applyCommittedZap(
            selection: zapSelection(to: target),
            stream: ResolvedStream(url: URL(string: "https://example.invalid/next.mp4")!)
        )

        #expect(outcome == .notApplied)
        #expect(harness.model.resolveAttempt == 0)
    }
}
