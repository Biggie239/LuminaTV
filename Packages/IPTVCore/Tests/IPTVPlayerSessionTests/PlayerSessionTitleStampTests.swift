import Foundation
import SwiftData
import Testing
import IPTVModels
import IPTVPlayback
import IPTVSync
@testable import IPTVPlayerSession

/// B-908 P5a (Plan §29.7 PW1 bis PW4, FM2, Korrektur A3): Der Stempel und die Film-Marke laufen über die **echten**
/// Auslöser der Sitzung — den Ticker, das Engine-Ende, das gebundene Buch, die Abschlusssicherung beim Schließen und
/// den Start. Alle Titel sind erfunden. Jeder Test läuft unter geöffnetem Build-Gate (Testnaht), die Tasks der Sitzung
/// erben es.
@MainActor
@Suite("PlayerSessionModel – Stempel der Fortschrittszeile (B-908 P5a)")
struct PlayerSessionTitleStampTests {
    let key = "t:603"

    func open<T>(_ body: () async throws -> T) async rethrows -> T {
        try await TitleGroupingReleaseGate.$testOverride.withValue(true, operation: body)
    }

    /// Das Tor ausdrücklich zu (P7-5a): Der Test hängt nicht am Build-Wert.
    func closed<T>(_ body: () async throws -> T) async rethrows -> T {
        try await TitleGroupingReleaseGate.$testOverride.withValue(false, operation: body)
    }

    /// Quelle, gestempelter Katalog und die Zeile des Ankers (Film: der Stream selbst, Xtream-Folge: die Elternserie).
    func seedCatalog(
        _ container: ModelContainer, source: SourceSnapshot, anchor: String, kind: ChannelKind
    ) throws {
        let context = ModelContext(container)
        let generation = UUID()
        let meta = CachedSourceMeta(sourceID: source.id, lastRefreshedAt: Date())
        for each in ChannelKind.allCases { meta.setActiveChannelGeneration(generation, for: each) }
        for each in [ChannelKind.vod, .series] { meta.setTitleKeyVersion(TitleIdentity.ruleVersion, for: each) }
        context.insert(meta)
        context.insert(CachedChannel(
            streamID: anchor, name: "Testtitel", groupTitle: "Frei", kind: kind, sourceID: source.id,
            generation: generation, titleKey: key
        ))
        try context.save()
    }

    func filmItem(_ source: SourceSnapshot, id: String = "film-a", titleKey: String? = nil) -> PlayableItem {
        sessionItem(streamID: id, title: "Testfilm", kind: .vod, sourceID: source.id, titleKey: titleKey ?? key)
    }

    func episodeItem(_ source: SourceSnapshot, id: String = "501") -> PlayableItem {
        sessionItem(
            streamID: id, title: "Testserie — Folge", kind: .series, sourceID: source.id,
            episodeNumbering: EpisodeNumbering(season: 2, episode: 3), seriesTitle: "Testserie",
            parentSeriesStreamID: "P1", titleKey: key
        )
    }

    func rows(_ container: ModelContainer) throws -> [WatchProgress] {
        try ModelContext(container).fetch(FetchDescriptor<WatchProgress>())
    }

    func started(
        _ harness: SessionHarness, position: Double = 100, duration: Double? = 6000
    ) async throws -> (run: Task<Void, Never>, engine: FakePlaybackEngine) {
        let run = Task { @MainActor in await harness.model.resolveAndLoad(isAutoplayEnabled: false) }
        await sessionWaitUntil("Engine wird gebaut") { harness.factory.engines.count == 1 && harness.model.engine != nil }
        let engine = try #require(harness.factory.engines.first)
        engine.playbackTime = PlaybackTime(position: position, duration: duration)
        return (run, engine)
    }

    // MARK: - PW1: der echte Ticker

    @Test("PW1: der echte Ticker reicht die Behauptung des festgehaltenen Items durch")
    func tickerPassesTheClaimOfTheHeldItem() async throws {
        try await open {
            let source = makeSessionSource()
            let harness = try SessionHarness(item: filmItem(source), source: source)
            try seedSessionSource(source, in: harness.container)
            try seedCatalog(harness.container, source: source, anchor: "film-a", kind: .vod)
            let (run, engine) = try await started(harness)
            engine.emit(.playing)
            await sessionWaitUntil("Ticker schläft") { await harness.sleeper.calls.contains(.seconds(10)) }
            await harness.sleeper.wake(.seconds(10))
            await sessionWaitUntil("erster Tick geschrieben") { (try? rows(harness.container).first?.titleKey) == key }
            #expect(try rows(harness.container).first?.positionSeconds == 100)
            engine.finishStateStream()
            await run.value
        }
    }

    @Test("PW1b: bei geschlossenem Build-Gate bleibt der Tick ohne Stempel")
    func tickerWithClosedGateStampsNothing() async throws {
        try await closed {
            let source = makeSessionSource()
            let item = sessionItem(streamID: "film-a", kind: .vod, sourceID: source.id, titleKey: key)
            #expect(item.titleKey == nil, "das Item trägt bei geschlossenem Gate keine Behauptung")
            let harness = try SessionHarness(item: item, source: source)
            try seedSessionSource(source, in: harness.container)
            try seedCatalog(harness.container, source: source, anchor: "film-a", kind: .vod)
            let (run, engine) = try await started(harness)
            engine.emit(.playing)
            await sessionWaitUntil("Ticker schläft") { await harness.sleeper.calls.contains(.seconds(10)) }
            await harness.sleeper.wake(.seconds(10))
            await sessionWaitUntil("erster Tick geschrieben") { (try? rows(harness.container).count) == 1 }
            #expect(try rows(harness.container).first?.titleKey == nil)
            engine.finishStateStream()
            await run.value
        }
    }

    // MARK: - PW2: gebundenes Ende über das Buch

    @Test("PW2: das Buch der gebundenen Folge stempelt den Abschluss")
    func theLedgerStampsTheCompletion() async throws {
        try await open {
            let source = makeSessionSource(kind: .xtream)
            let container = try makeSessionContainer()
            try seedSessionSource(source, in: container)
            try seedCatalog(container, source: source, anchor: "P1", kind: .series)
            let ledger = EpisodeProgressLedger(
                item: episodeItem(source), sourceID: source.id, container: container, chain: EpisodeProgressChain()
            )
            ledger.record(PlaybackTime(position: 100, duration: 2_700))
            ledger.finish()
            await ledger.flush()
            let row = try #require(try rows(container).first)
            #expect(row.finished && row.titleKey == key && row.seasonNumber == 2 && row.episodeNumber == 3)
            #expect(row.parentSeriesStreamID == "P1")
        }
    }

    // MARK: - PW3: Ende einer Serienfolge ohne Abschnittsmarken

    /// B-931: Ohne Zugang zu den Abschnittsmarken ist die Folge trotzdem gebunden; das Ende läuft über das Buch.
    @Test("PW3: das Ende einer Serienfolge ohne Abschnittsmarken stempelt den Abschluss und nutzt das Item des Endes")
    func theEndWithoutSegmentAccessStamps() async throws {
        try await open {
            let source = makeSessionSource(kind: .xtream)
            let harness = try SessionHarness(item: episodeItem(source), source: source)
            try seedSessionSource(source, in: harness.container)
            try seedCatalog(harness.container, source: source, anchor: "P1", kind: .series)
            let (run, engine) = try await started(harness, position: 0, duration: nil)
            engine.emit(.playing)
            engine.playbackTime = nil
            engine.emit(.ended)
            engine.finishStateStream()
            await run.value
            await harness.model.segmentRuntime.progressChain.flush()
            let row = try #require(try rows(harness.container).first { $0.streamID == "501" })
            #expect(row.finished && row.titleKey == key && row.parentSeriesStreamID == "P1")
        }
    }

    // MARK: - PW4: Abschlusssicherung bei Schließen und Verdrängung

    @Test("PW4: die Sicherung beim Schließen stempelt die eigene Zeile")
    func closingProgressStamps() async throws {
        try await open {
            let source = makeSessionSource()
            let harness = try SessionHarness(item: filmItem(source), source: source)
            try seedSessionSource(source, in: harness.container)
            try seedCatalog(harness.container, source: source, anchor: "film-a", kind: .vod)
            let (run, engine) = try await started(harness, position: 777)
            engine.emit(.playing)
            await sessionWaitUntil("Wiedergabe hat begonnen") { harness.model.progressRelease != nil }
            harness.model.handleDisappear(isPiPActive: false)
            await sessionWaitUntil("Sicherung geschrieben") { (try? rows(harness.container).first?.titleKey) == key }
            #expect(try rows(harness.container).first?.positionSeconds == 777)
            engine.finishStateStream()
            await run.value
        }
    }

    @Test("PW4b: die Sicherung bei Verdrängung stempelt die eigene Zeile")
    func displacementProgressStamps() async throws {
        try await open {
            let source = makeSessionSource()
            let harness = try SessionHarness(item: filmItem(source), source: source)
            try seedSessionSource(source, in: harness.container)
            try seedCatalog(harness.container, source: source, anchor: "film-a", kind: .vod)
            let (run, engine) = try await started(harness, position: 555)
            engine.emit(.playing)
            await sessionWaitUntil("Wiedergabe hat begonnen") { harness.model.progressRelease != nil }
            await harness.model.applyDisplacement(
                PlaybackDisplacement(deviceName: "iPad", foreignStartedAt: .now),
                observationID: harness.model.displacementObservationID
            )
            await sessionWaitUntil("Sicherung geschrieben") { (try? rows(harness.container).first?.titleKey) == key }
            engine.finishStateStream()
            await run.value
        }
    }

    // MARK: - FM2: Wiederanlauf am echten Startauslöser

    func seedFinishedFilm(_ container: ModelContainer, source: SourceSnapshot) throws {
        try seedSessionProgress(
            streamID: "film-a", sourceID: source.id, kind: .vod, position: 5900, duration: 6000, finished: true, in: container
        )
    }

    func finished(_ container: ModelContainer, _ id: String = "film-a") throws -> Bool? {
        try rows(container).first { $0.streamID == id }?.finished
    }

    @Test("FM2: der Start eines Films mit Marke und unbekannter Dauer hebt die Marke auf — Basisweg und Titelweg")
    func theStartLiftsTheFilmMarker() async throws {
        for useTitlePath in [false, true] {
            try await open {
                let source = makeSessionSource()
                let control = TitleStandControl(reading: TitleStandReading(title: .own, ownSnapshot: nil))
                let harness = try SessionHarness(
                    item: filmItem(source), source: source, titleResume: useTitlePath ? control.access : nil
                )
                try seedSessionSource(source, in: harness.container)
                try seedFinishedFilm(harness.container, source: source)
                let (run, engine) = try await started(harness, position: 0, duration: nil)
                engine.emit(.playing)
                await sessionWaitUntil("Marke aufgehoben (Titelweg: \(useTitlePath))") {
                    (try? finished(harness.container)) == false
                }
                engine.finishStateStream()
                await run.value
            }
        }
    }

    @Test("FM2b: bei geschlossenem Gate bleibt die Marke stehen, null zusätzliche Zugriffe")
    func withoutAClaimTheMarkerStays() async throws {
        try await closed {
            let source = makeSessionSource()
            let item = sessionItem(streamID: "film-a", kind: .vod, sourceID: source.id, titleKey: key)
            let harness = try SessionHarness(item: item, source: source)
            try seedSessionSource(source, in: harness.container)
            try seedFinishedFilm(harness.container, source: source)
            let (run, engine) = try await started(harness, position: 0, duration: nil)
            engine.emit(.playing)
            await sessionWaitUntil("Wiedergabe hat begonnen") { harness.model.progressTask != nil }
            await sessionDrain()
            #expect(try finished(harness.container) == true)
            #expect(harness.model.handedOverReactivations == 0, "kein Zugriff des Repositories für die Rücknahme")
            engine.finishStateStream()
            await run.value
        }
    }
}
