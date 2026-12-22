import Foundation
import SwiftData
import Testing
import IPTVModels
import IPTVPlayback
import IPTVSync
@testable import IPTVPlayerSession

/// B-908 P5a: Eine Film-Marke wird nur bei einer bewusst neu begonnenen Abspielrunde derselben Zeile
/// aufgehoben, und nur gegen Marken, die vor dieser Runde gesetzt wurden. Jeder Test beobachtet die Filmzeile und eine fremde
/// Kontrollzeile. Alle Namen sind erfunden.
extension PlayerSessionTitleStampTests {
    private func seedMarker(_ container: ModelContainer, _ source: SourceSnapshot, _ id: String) throws {
        try seedSessionProgress(
            streamID: id, sourceID: source.id, kind: .vod, position: 5900, duration: 6000, finished: true, in: container
        )
    }

    @Test("FM-B1: Replay im sichtbaren Player hebt die Marke der eigenen Zeile auf, die fremde bleibt")
    func replayLiftsOnlyTheOwnMarker() async throws {
        try await open {
            let source = makeSessionSource()
            let harness = try SessionHarness(item: filmItem(source), source: source)
            try seedSessionSource(source, in: harness.container)
            let (run, engine) = try await started(harness, position: 10, duration: nil)
            engine.emit(.playing)
            await sessionWaitUntil("Erststart") { harness.model.progressTask != nil }
            // Die erste Runde endet mit Marke (hier gesetzt), dann beginnt der Nutzer erneut — der Ticker läuft weiter.
            try seedMarker(harness.container, source, "film-a")
            try seedMarker(harness.container, source, "film-z")
            engine.emit(.ended)
            engine.emit(.playing)
            await sessionWaitUntil("Marke aufgehoben") { (try? finished(harness.container)) == false }
            #expect(try finished(harness.container, "film-z") == true, "die fremde Kontrollzeile bleibt")
            engine.finishStateStream()
            await run.value
        }
    }

    @Test("FM-B2: ohne Replay (kein Ende davor) bleibt eine spätere Marke stehen")
    func aPausedResumeIsNoNewRound() async throws {
        try await open {
            let source = makeSessionSource()
            let harness = try SessionHarness(item: filmItem(source), source: source)
            try seedSessionSource(source, in: harness.container)
            let (run, engine) = try await started(harness, position: 10, duration: nil)
            engine.emit(.playing)
            await sessionWaitUntil("Erststart") { harness.model.progressTask != nil }
            try seedMarker(harness.container, source, "film-a")
            engine.emit(.paused)
            engine.emit(.playing)
            await sessionDrain()
            #expect(try finished(harness.container) == true, "Pause und Weiter ist keine neue Runde")
            engine.finishStateStream()
            await run.value
        }
    }

    @Test("FM-B3: Start aus Downloads (ohne Kennung) hebt die Marke der eigenen Zeile auf, nicht die fremde")
    func aStartWithoutAClaimLiftsTheOwnMarker() async throws {
        try await open {
            let source = makeSessionSource()
            let item = sessionItem(streamID: "film-a", kind: .vod, sourceID: source.id)
            #expect(item.titleKey == nil)
            let harness = try SessionHarness(item: item, source: source)
            try seedSessionSource(source, in: harness.container)
            try seedMarker(harness.container, source, "film-a")
            try seedMarker(harness.container, source, "film-z")
            let (run, engine) = try await started(harness, position: 0, duration: nil)
            engine.emit(.playing)
            await sessionWaitUntil("Marke aufgehoben") { (try? finished(harness.container)) == false }
            #expect(try finished(harness.container, "film-z") == true)
            engine.finishStateStream()
            await run.value
        }
    }

    @Test("FM-B4: bei geschlossenem Gate hebt weder Start noch Replay etwas auf, null zusätzliche Zugriffe")
    func aClosedGateTouchesNothing() async throws {
        try await TitleGroupingReleaseGate.$testOverride.withValue(false) {
            let source = makeSessionSource()
            let harness = try SessionHarness(item: sessionItem(streamID: "film-a", kind: .vod, sourceID: source.id), source: source)
            try seedSessionSource(source, in: harness.container)
            try seedMarker(harness.container, source, "film-a")
            let (run, engine) = try await started(harness, position: 0, duration: nil)
            engine.emit(.playing)
            await sessionWaitUntil("Erststart") { harness.model.progressTask != nil }
            engine.emit(.ended)
            engine.emit(.playing)
            await sessionDrain()
            #expect(try finished(harness.container) == true)
            #expect(harness.model.handedOverReactivations == 0)
            engine.finishStateStream()
            await run.value
        }
    }

    /// Startet, wartet auf den Ticker und lässt dann ein Replay beginnen, dessen Rücknahme am Beobachter angehalten bleibt.
    private func replayWithHeldLift(
        _ harness: SessionHarness, _ source: SourceSnapshot, hold: SessionTestSignal,
        beforeReplay: () throws -> Void = {}
    ) async throws -> (run: Task<Void, Never>, engine: FakePlaybackEngine) {
        let entered = SessionFlag()
        let (run, engine) = try await started(harness, position: 10, duration: nil)
        engine.emit(.playing)
        await sessionWaitUntil("Erststart") { harness.model.progressTask != nil }
        await sessionWaitUntil("Ticker schläft") { await harness.sleeper.waitingCount(.seconds(10)) == 1 }
        try beforeReplay()
        harness.model.reactivationEntryObserver = {
            entered.set()
            await hold.wait()
        }
        engine.emit(.ended)
        engine.emit(.playing)
        await sessionWaitUntil("die Rücknahme der neuen Runde wartet") { entered.isSet }
        return (run, engine)
    }

    @Test("FM-B5a: ein Tick ohne Dauer hebt die alte Marke auf, auch solange die Rücknahme noch wartet")
    func aTickDropsTheOldMarkerWhileTheLiftWaits() async throws {
        try await open {
            let source = makeSessionSource()
            let harness = try SessionHarness(item: filmItem(source), source: source)
            try seedSessionSource(source, in: harness.container)
            let hold = SessionTestSignal()
            // Die alte Marke entsteht erst nach dem Erststart (Abschluss der ersten Runde), vor dem Replay.
            let (run, engine) = try await replayWithHeldLift(harness, source, hold: hold) {
                try seedMarker(harness.container, source, "film-a")
                try seedMarker(harness.container, source, "film-z")
            }
            engine.playbackTime = PlaybackTime(position: 10, duration: nil)
            await harness.sleeper.wake(.seconds(10))
            await sessionWaitUntil("der Tick schreibt, die Rücknahme wartet immer noch") {
                (try? finished(harness.container)) == false
            }
            #expect(try finished(harness.container, "film-z") == true, "die fremde Kontrollzeile bleibt")
            await hold.open()
            engine.finishStateStream()
            await run.value
        }
    }

    @Test("FM-B5b: ein Abschluss dieser Runde bleibt, auch wenn danach ein Tick ohne Dauer folgt und die Rücknahme eintrifft")
    func aMarkerOfThisRoundSurvivesTicksAndTheLift() async throws {
        try await open {
            let source = makeSessionSource()
            let item = filmItem(source)
            let harness = try SessionHarness(item: item, source: source)
            try seedSessionSource(source, in: harness.container)
            let hold = SessionTestSignal()
            let (run, engine) = try await replayWithHeldLift(harness, source, hold: hold)
            // Der reguläre Abschluss dieser Runde (95 % mit bekannter Dauer) über den echten Writer.
            await WatchProgressWriter.write(
                time: PlaybackTime(position: 5900, duration: 6000), container: harness.container, item: item,
                sourceID: source.id, rounds: harness.model.filmRounds
            )
            #expect(try finished(harness.container) == true)
            engine.playbackTime = PlaybackTime(position: 5950, duration: nil)
            await harness.sleeper.wake(.seconds(10))
            await sessionWaitUntil("Tick geschrieben") { (try? rows(harness.container).first?.positionSeconds) == 5950 }
            #expect(try finished(harness.container) == true, "ein Tick ohne Dauer nimmt den Abschluss dieser Runde nicht zurück")
            await hold.open()
            await sessionDrain()
            #expect(try finished(harness.container) == true, "die Rücknahme der eigenen Runde findet nichts aufzuheben")
            engine.finishStateStream()
            await run.value
        }
    }

    @Test("FM-B6: der Zähler erkennt Replay nach Ende, auch bei einer Engine, die schon auf .ended steht (Zurückholen)")
    func theTrackerStartsRoundsAfterAnEnd() {
        var fresh = FilmRoundTracker(engineState: .loading)
        let firstStart = fresh.beginsNewRound(after: .playing)
        let ended = fresh.beginsNewRound(after: .ended)
        let replay = fresh.beginsNewRound(after: .playing)
        let again = fresh.beginsNewRound(after: .playing)
        #expect(!firstStart && !ended, "der Erststart ist keine Replay-Runde")
        #expect(replay && !again, "genau einmal je Ende")
        var restored = FilmRoundTracker(engineState: .ended)
        let restoredReplay = restored.beginsNewRound(after: .playing)
        #expect(restoredReplay, "zurückgeholt auf .ended, dann Replay")
        var paused = FilmRoundTracker(engineState: .paused)
        let pausedStart = paused.beginsNewRound(after: .playing)
        #expect(!pausedStart)
    }

    // MARK: - C: verspätetes ungebundenes Ende

    private func startXtreamEpisode(
        _ source: SourceSnapshot, _ harness: SessionHarness
    ) async throws -> (run: Task<Void, Never>, engine: FakePlaybackEngine) {
        try seedSessionSource(source, in: harness.container)
        try seedCatalog(harness.container, source: source, anchor: "P1", kind: .series)
        await harness.sleeper.setIgnoresCancellation(true)
        let (run, engine) = try await started(harness, position: 0, duration: nil)
        engine.emit(.playing)
        await sessionWaitUntil("Ticker schläft") { await harness.sleeper.waitingCount(.seconds(10)) == 1 }
        return (run, engine)
    }

    /// B-931 (bewusst umgekehrt): Früher wartete das ungebundene Ende auf den Takt und markierte danach das *aktuelle*
    /// Item — nach einem Wechsel die neue Folge. Jetzt schließt das Buch synchron die beendete Folge ab.
    @Test("C1: wechselt das Item nach dem Ende, trägt die beendete Folge den Abschluss mit Behauptung, die neue bleibt leer")
    func aChangedItemLeavesTheEndedEpisodeMarked() async throws {
        try await open {
            let source = makeSessionSource(kind: .xtream)
            let harness = try SessionHarness(item: episodeItem(source), source: source)
            let (run, engine) = try await startXtreamEpisode(source, harness)
            engine.playbackTime = nil
            engine.emit(.ended)
            await sessionDrain()
            harness.model.switchEpisode(to: episodeItem(source, id: "502"))
            await harness.sleeper.release()
            await harness.model.segmentRuntime.progressChain.flush()
            let ended = try #require(try rows(harness.container).first { $0.streamID == "501" })
            #expect(ended.finished && ended.titleKey == key && ended.parentSeriesStreamID == "P1")
            #expect(try rows(harness.container).contains { $0.streamID == "502" } == false)
            engine.finishStateStream()
            await run.value
        }
    }

    @Test("C2: bleiben Item und Versuch gleich, trägt der Abschluss die Behauptung")
    func anUnchangedItemKeepsTheClaim() async throws {
        try await open {
            let source = makeSessionSource(kind: .xtream)
            let harness = try SessionHarness(item: episodeItem(source), source: source)
            let (run, engine) = try await startXtreamEpisode(source, harness)
            engine.playbackTime = nil
            engine.emit(.ended)
            await sessionDrain()
            await harness.sleeper.release()
            await sessionWaitUntil("Marke geschrieben") { (try? rows(harness.container).first?.finished) == true }
            let row = try #require(try rows(harness.container).first)
            #expect(row.streamID == "501" && row.titleKey == key && row.parentSeriesStreamID == "P1")
            engine.finishStateStream()
            await run.value
        }
    }

    // MARK: - A-1: Download-Ersatz

    private func completedDownload(_ source: SourceSnapshot, parent: String?) -> DownloadSnapshot {
        let download = OfflineDownload(
            streamID: "501", sourceID: source.id, kind: .series, displayTitle: "Lokal", parentSeriesStreamID: parent
        )
        let attempt = DownloadAttempt(downloadID: download.id, status: .completed)
        attempt.download = download
        download.attempts = [attempt]
        download.currentAttemptID = attempt.attemptID
        return DownloadSnapshot(download, currentAttempt: attempt, attempts: [attempt])
    }

    @Test("A-1: der lokale Ersatz mit abweichender oder unbekannter Elternserie stempelt nichts, mit gleicher Elternserie schon")
    func aDownloadReplacementNeedsTheSameParent() async throws {
        try await open {
            let source = makeSessionSource(kind: .xtream)
            for (parent, stamped) in [("P2", false), (nil, false), ("P1", true)] as [(String?, Bool)] {
                let container = try makeSessionContainer()
                try seedSessionSource(source, in: container)
                try seedCatalog(container, source: source, anchor: "P1", kind: .series)
                // Zweite Elternserie mit derselben Kennung, keine gespeicherte Folgenliste.
                let context = ModelContext(container)
                let generation = try #require(try context.fetch(FetchDescriptor<CachedSourceMeta>()).first?.activeChannelGeneration(for: .series))
                context.insert(CachedChannel(
                    streamID: "P2", name: "Zweite Fassung", groupTitle: "Frei", kind: .series, sourceID: source.id,
                    generation: generation, titleKey: key
                ))
                try context.save()
                let selected = PlayableItem.preferredPlaybackItem(
                    onlineItem: episodeItem(source), download: completedDownload(source, parent: parent)
                )
                #expect(selected.localDownloadID != nil, "gespielt wird trotzdem die lokale Datei")
                await WatchProgressWriter.write(
                    time: PlaybackTime(position: 100, duration: 2_700), container: container, item: selected, sourceID: source.id
                )
                let row = try #require(try rows(container).first)
                #expect(row.positionSeconds == 100, "der Fortschritt wird normal gespeichert")
                if stamped {
                    #expect(row.titleKey == key && row.seasonNumber == 2 && row.parentSeriesStreamID == "P1")
                } else {
                    #expect(selected.titleKey == nil)
                    #expect(row.titleKey == nil && row.seasonNumber == nil && row.episodeNumber == nil)
                    #expect(row.parentSeriesStreamID == nil, "vier leere Identitätsfelder (Elternserie \(parent ?? "unbekannt"))")
                }
            }
        }
    }
}

/// Ein einfacher Merker für Tests, der aus einer Schließung gesetzt wird.
@MainActor
final class SessionFlag {
    private(set) var isSet = false
    func set() { isSet = true }
}
