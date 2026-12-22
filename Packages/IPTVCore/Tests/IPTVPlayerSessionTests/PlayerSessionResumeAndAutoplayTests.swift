import Foundation
import SwiftData
import Testing
import IPTVModels
import IPTVPlayback
import IPTVSync
@testable import IPTVPlayerSession

@MainActor
@Suite("PlayerSessionModel – Resume und Autoplay")
struct PlayerSessionResumeAndAutoplayTests {
    @Test("B-201/B-202: Resume springt beim ersten Playing und startet danach den Ticker")
    func automaticResumeSeeksOnFirstPlayingAndStartsTickerAfterwards() async throws {
        let source = makeSessionSource()
        let streamID = "resume-first-playing"
        let harness = try SessionHarness(
            item: sessionItem(streamID: streamID, kind: .vod, sourceID: source.id),
            source: source,
            resumePolicy: .automatic
        )
        try seedSessionSource(source, in: harness.container)
        try seedSessionProgress(
            streamID: streamID, sourceID: source.id, position: 42, duration: 100,
            in: harness.container
        )

        let run = Task { @MainActor in
            await harness.model.resolveAndLoad(isAutoplayEnabled: false)
        }
        await sessionWaitUntil("Resume-Engine wird gebaut") {
            harness.factory.engines.count == 1 && harness.model.engine != nil
        }
        let engine = try #require(harness.factory.engines.first)
        #expect(engine.seekCalls.isEmpty)
        #expect(await harness.sleeper.calls.isEmpty)

        engine.emit(.playing)
        await sessionWaitUntil("Resume-Sprung wird ausgeführt") {
            engine.seekCalls.count == 1
        }
        #expect(engine.seekCalls == [42])
        await sessionWaitUntil("Ticker startet nach dem ersten Playing") {
            await harness.sleeper.calls.contains(.seconds(10))
        }

        engine.emit(.playing)
        await sessionDrain()
        #expect(engine.seekCalls == [42])

        engine.finishStateStream()
        await run.value
    }

    @Test("B-201: fromStart ignoriert vorhandenen Fortschritt")
    func fromStartSkipsSavedResumePosition() async throws {
        let source = makeSessionSource()
        let streamID = "from-start"
        let harness = try SessionHarness(
            item: sessionItem(streamID: streamID, kind: .vod, sourceID: source.id),
            source: source,
            resumePolicy: .fromStart
        )
        try seedSessionSource(source, in: harness.container)
        try seedSessionProgress(
            streamID: streamID, sourceID: source.id, position: 52, duration: 120,
            in: harness.container
        )

        let run = Task { @MainActor in
            await harness.model.resolveAndLoad(isAutoplayEnabled: false)
        }
        await sessionWaitUntil("FromStart-Engine wird gebaut") {
            harness.factory.engines.count == 1 && harness.model.engine != nil
        }
        let engine = try #require(harness.factory.engines.first)
        engine.emit(.playing)
        await sessionWaitUntil("FromStart wird als begonnen markiert") {
            harness.model.didBeginPlayback
        }

        #expect(engine.seekCalls.isEmpty)
        #expect(harness.model.didBeginPlayback)
        engine.finishStateStream()
        await run.value
    }

    @Test("B-202: der Fortschritts-Ticker entsteht erst nach dem ersten Playing")
    func progressTickerStartsOnlyAfterFirstPlaying() async throws {
        let source = makeSessionSource()
        let harness = try SessionHarness(
            item: sessionItem(kind: .vod, sourceID: source.id),
            source: source
        )
        try seedSessionSource(source, in: harness.container)

        let run = Task { @MainActor in
            await harness.model.resolveAndLoad(isAutoplayEnabled: false)
        }
        await sessionWaitUntil("Ticker-Engine wird gebaut") {
            harness.factory.engines.count == 1 && harness.model.engine != nil
        }
        let engine = try #require(harness.factory.engines.first)
        await sessionDrain()
        #expect(await harness.sleeper.calls.isEmpty)
        #expect(harness.model.progressTask == nil)

        engine.emit(.playing)
        await sessionWaitUntil("Ticker wird nach Playing angelegt") {
            harness.model.progressTask != nil
        }
        await sessionWaitUntil("Ticker erreicht die Schlaf-Naht") {
            await harness.sleeper.calls.contains(.seconds(10))
        }
        #expect(await harness.sleeper.calls.contains(.seconds(10)))

        engine.finishStateStream()
        await run.value
    }

    @Test("B-604: Serienende schreibt genau einen Abschluss-Marker")
    func endedSeriesWritesCompletionMarker() async throws {
        let source = makeSessionSource()
        let streamID = "ended-marker"
        let harness = try SessionHarness(
            item: sessionItem(streamID: streamID, title: "Serie – Folge 1", kind: .series, sourceID: source.id),
            source: source
        )
        try seedSessionSource(source, in: harness.container)

        let run = Task { @MainActor in
            await harness.model.resolveAndLoad(isAutoplayEnabled: false)
        }
        await sessionWaitUntil("Serien-Engine wird gebaut") {
            harness.factory.engines.count == 1 && harness.model.engine != nil
        }
        let engine = try #require(harness.factory.engines.first)
        engine.emit(.playing)
        engine.playbackTime = nil
        engine.emit(.ended)
        engine.finishStateStream()
        await run.value
        // B-931: Das Ende jeder Serienfolge läuft über das Buch; die Sitzung wartet nie auf die Kette.
        await harness.model.segmentRuntime.progressChain.flush()

        let context = ModelContext(harness.container)
        let rows = try context.fetch(FetchDescriptor<WatchProgress>())
        let marker = try #require(rows.first { $0.streamID == streamID })
        #expect(marker.finished)
        #expect(marker.positionSeconds == 0)
        #expect(rows.filter { $0.streamID == streamID }.count == 1)
    }

    @Test("B-604: Countdown erscheint nur, solange die Engine nach dem Ende ended ist")
    func endedStateOffersNextEpisodeOnlyWhileStillEnded() async throws {
        let source = makeSessionSource()
        let current = sessionItem(
            streamID: "episode-one", title: "Serie – Folge 1", kind: .series, sourceID: source.id
        )
        let next = sessionItem(
            streamID: "episode-two", title: "Serie – Folge 2", kind: .series, sourceID: source.id
        )
        let entry = EpisodeAutoplayQueue.Entry(
            item: next, seasonNumber: 1, episodeNumber: 2, displayLabel: "S01 E02 · Folge 2"
        )
        let queue = EpisodeAutoplayQueue(entries: [
            EpisodeAutoplayQueue.Entry(
                item: current, seasonNumber: 1, episodeNumber: 1, displayLabel: "S01 E01 · Folge 1"
            ),
            entry
        ])
        let harness = try SessionHarness(
            item: current,
            source: source,
            autoplayQueue: queue
        )
        try seedSessionSource(source, in: harness.container)

        let run = Task { @MainActor in
            await harness.model.resolveAndLoad(isAutoplayEnabled: true)
        }
        await sessionWaitUntil("Autoplay-Engine wird gebaut") {
            harness.factory.engines.count == 1 && harness.model.engine != nil
        }
        let engine = try #require(harness.factory.engines.first)
        engine.emit(.playing)
        engine.playbackTime = nil
        engine.emit(.ended)
        await sessionWaitUntil("Autoplay-Countdown wird angeboten") {
            harness.model.autoplayPrompt == entry
        }
        #expect(harness.callbacks.count == 0)

        engine.emit(.playing)
        await sessionWaitUntil("Autoplay-Countdown verschwindet nach erneutem Playing") {
            harness.model.autoplayPrompt == nil
        }
        engine.finishStateStream()
        await run.value
    }

    @Test("B-812: vorzeitiges Ende mit bekannter Dauer startet keinen Autoplay-Countdown")
    func prematureEndedWithKnownDurationSkipsAutoplay() async throws {
        let source = makeSessionSource()
        let current = sessionItem(
            streamID: "episode-early", title: "Serie – Folge 1", kind: .series, sourceID: source.id
        )
        let next = sessionItem(
            streamID: "episode-next", title: "Serie – Folge 2", kind: .series, sourceID: source.id
        )
        let entry = EpisodeAutoplayQueue.Entry(
            item: next, seasonNumber: 1, episodeNumber: 2, displayLabel: "S01 E02 · Folge 2"
        )
        let queue = EpisodeAutoplayQueue(entries: [
            EpisodeAutoplayQueue.Entry(
                item: current, seasonNumber: 1, episodeNumber: 1, displayLabel: "S01 E01 · Folge 1"
            ),
            entry
        ])
        let harness = try SessionHarness(
            item: current,
            source: source,
            autoplayQueue: queue
        )
        try seedSessionSource(source, in: harness.container)

        let run = Task { @MainActor in
            await harness.model.resolveAndLoad(isAutoplayEnabled: true)
        }
        await sessionWaitUntil("Autoplay-Engine wird gebaut") {
            harness.factory.engines.count == 1 && harness.model.engine != nil
        }
        let engine = try #require(harness.factory.engines.first)
        engine.emit(.playing)
        engine.playbackTime = PlaybackTime(position: 400, duration: 1_000)
        engine.emit(.ended)
        try await Task.sleep(for: .milliseconds(150))
        #expect(harness.model.autoplayPrompt == nil)
        #expect(harness.callbacks.count == 0)

        let context = ModelContext(harness.container)
        let rows = try context.fetch(FetchDescriptor<WatchProgress>())
        #expect(rows.filter { $0.streamID == "episode-early" && $0.finished }.isEmpty)

        engine.finishStateStream()
        await run.value
    }

    @Test("B-604: am Staffelende wird die Session geschlossen")
    func endedLastEpisodeRequestsDismissal() async throws {
        let source = makeSessionSource()
        let item = sessionItem(
            streamID: "episode-last", title: "Serie – Finale", kind: .series, sourceID: source.id
        )
        let queue = EpisodeAutoplayQueue(entries: [
            EpisodeAutoplayQueue.Entry(
                item: item, seasonNumber: 1, episodeNumber: 10, displayLabel: "S01 E10 · Finale"
            )
        ])
        let harness = try SessionHarness(item: item, source: source, autoplayQueue: queue)
        try seedSessionSource(source, in: harness.container)

        let run = Task { @MainActor in
            await harness.model.resolveAndLoad(isAutoplayEnabled: true)
        }
        await sessionWaitUntil("Finale-Engine wird gebaut") {
            harness.factory.engines.count == 1 && harness.model.engine != nil
        }
        let engine = try #require(harness.factory.engines.first)
        engine.emit(.playing)
        engine.playbackTime = nil
        engine.emit(.ended)
        await sessionWaitUntil("Staffelende fordert Dismiss an") {
            harness.callbacks.count == 1
        }
        #expect(harness.model.autoplayPrompt == nil)

        engine.finishStateStream()
        await run.value
    }

    @Test("B-604: wiederholtes Ende bleibt beim gespeicherten Marker idempotent")
    func repeatedEndKeepsSingleCompletionMarker() async throws {
        let source = makeSessionSource()
        let streamID = "ended-idempotent"
        let item = sessionItem(streamID: streamID, kind: .series, sourceID: source.id)
        let harness = try SessionHarness(item: item, source: source)
        try seedSessionSource(source, in: harness.container)

        let run = Task { @MainActor in
            await harness.model.resolveAndLoad(isAutoplayEnabled: false)
        }
        await sessionWaitUntil("Marker-Engine wird gebaut") {
            harness.factory.engines.count == 1 && harness.model.engine != nil
        }
        let engine = try #require(harness.factory.engines.first)
        engine.emit(.playing)
        engine.playbackTime = nil
        engine.emit(.ended)
        await sessionWaitUntil("Erster Marker wird geschrieben") {
            let context = ModelContext(harness.container)
            return (try? context.fetchCount(FetchDescriptor<WatchProgress>())) == 1
        }
        harness.model.handlePlaybackEnded(harness.model.segmentRuntime.attempt?.token, isAutoplayEnabled: false)

        let context = ModelContext(harness.container)
        let rows = try context.fetch(FetchDescriptor<WatchProgress>())
        #expect(rows.count == 1)
        let marker = try #require(rows.first)
        #expect(marker.finished)
        engine.finishStateStream()
        await run.value
    }
}

/// PR #550, Nutzerentscheid 2026-10-10: Solange ein Sprung nicht bestätigt ist, zeigt die
/// Engine optimistisch das Ziel, liefert aber keinen Fortschrittsbeleg. Die Session darf dann
/// nichts speichern — sonst gälte ein Titel nach einem nie angekommenen Sprung kurz vors Ende
/// als gesehen.
@MainActor
@Suite("PlayerSessionModel – Fortschrittsbeleg")
struct PlayerSessionProgressEvidenceTests {
    private struct Started {
        let harness: SessionHarness
        let engine: FakePlaybackEngine
        let run: Task<Void, Never>
    }

    private func startedSession(streamID: String, kind: ChannelKind) async throws -> Started {
        let source = makeSessionSource()
        let harness = try SessionHarness(
            item: sessionItem(streamID: streamID, kind: kind, sourceID: source.id), source: source
        )
        try seedSessionSource(source, in: harness.container)
        try seedSessionProgress(
            streamID: streamID, sourceID: source.id, kind: kind, position: 100, duration: 1_000,
            in: harness.container
        )
        let run = Task { @MainActor in
            await harness.model.resolveAndLoad(isAutoplayEnabled: false)
        }
        await sessionWaitUntil("Engine wird gebaut") {
            harness.factory.engines.count == 1 && harness.model.engine != nil
        }
        let engine = try #require(harness.factory.engines.first)
        engine.emit(.playing)
        // Erst die Speicherfreigabe (nach dem Basisleser): davor sichert ein Schließen bewusst nichts.
        await sessionWaitUntil("Wiedergabe hat begonnen") { harness.model.progressRelease != nil }
        return Started(harness: harness, engine: engine, run: run)
    }

    private func storedRows(in container: ModelContainer) throws -> [WatchProgress] {
        try ModelContext(container).fetch(FetchDescriptor<WatchProgress>())
    }

    /// Gegenprobe zuerst: MIT Beleg schreibt das Verlassen — der Film kurz vorm Ende verliert
    /// seinen Weiterschauen-Punkt. Ohne diese Probe bewiese der Test darunter nichts.
    @Test func leavingWithEvidenceNearTheEndClearsTheResumePoint() async throws {
        let started = try await startedSession(streamID: "evidence-given", kind: .vod)
        let (harness, engine, run) = (started.harness, started.engine, started.run)
        engine.playbackTime = PlaybackTime(position: 990, duration: 1_000)

        harness.model.handleDisappear(isPiPActive: false)
        await sessionWaitUntil("Abschluss wird geschrieben") {
            (try? ModelContext(harness.container).fetchCount(FetchDescriptor<WatchProgress>())) == 0
        }
        engine.finishStateStream()
        await run.value
    }

    /// Derselbe Ablauf mit angezeigtem Ziel 990 von 1000, aber ohne Beleg: Der gespeicherte
    /// Stand 100 bleibt. (Der Negativnachweis wartet kurz auf den losgelösten Schreibauftrag;
    /// er kann dadurch nur fälschlich bestehen, nie fälschlich scheitern.)
    @Test func leavingWithoutEvidenceKeepsTheStoredResumePoint() async throws {
        let started = try await startedSession(streamID: "evidence-withheld", kind: .vod)
        let (harness, engine, run) = (started.harness, started.engine, started.run)
        engine.playbackTime = PlaybackTime(position: 990, duration: 1_000)
        engine.withholdsProgressEvidence = true

        harness.model.handleDisappear(isPiPActive: false)
        engine.finishStateStream()
        await run.value
        try await Task.sleep(for: .milliseconds(300))

        let rows = try storedRows(in: harness.container)
        #expect(rows.count == 1)
        #expect(rows.first?.positionSeconds == 100)
        #expect(rows.first?.finished == false)
    }

    /// Dasselbe für eine Serienfolge: kein „gesehen" ohne Beleg.
    @Test func anEpisodeIsNotMarkedFinishedWithoutEvidence() async throws {
        let started = try await startedSession(streamID: "episode-withheld", kind: .series)
        let (harness, engine, run) = (started.harness, started.engine, started.run)
        engine.playbackTime = PlaybackTime(position: 990, duration: 1_000)
        engine.withholdsProgressEvidence = true

        harness.model.handleDisappear(isPiPActive: false)
        engine.finishStateStream()
        await run.value
        try await Task.sleep(for: .milliseconds(300))

        let rows = try storedRows(in: harness.container)
        #expect(rows.count == 1)
        #expect(rows.first?.positionSeconds == 100)
        #expect(rows.first?.finished == false)
    }
}
