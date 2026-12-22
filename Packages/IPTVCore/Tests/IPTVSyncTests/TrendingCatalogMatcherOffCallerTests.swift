import Foundation
import SwiftData
import Synchronization
import Testing
import IPTVModels
@testable import IPTVSync

/// Der Trend-Abgleich darf den Hauptthread nicht belegen, auch wenn sein Aufrufer auf dem
/// Hauptakteur lebt (`TrendingRailStore`, Plakat-Kopf). Gemessen wird im Scan selbst: Der
/// Matcher ruft in DEBUG-Bauten je inspizierter Zeile einen instanzbezogenen Rückruf
/// (`rowObserverForTesting`), der auf dem Thread des Scans läuft — Muster
/// `RecentAdditionsScannerBackgroundTests`.
///
/// Bewusst nicht als Test festgehalten: dass der DIREKTE Aufruf vom Hauptakteur auf dem
/// Hauptthread scannt. Das war am 2026-10-07 im iOS-26.5-Simulator so (gemessen mit einer
/// Herzschlag-Task auf dem Hauptakteur bei 40.000 Zeilen: ein Takt direkt, drei aus einer
/// `Task { }` wie im Store, 144.756 abgekoppelt), ist aber Verhalten des Frameworks — eine
/// spätere Fassung, die es besser macht, soll diese Suite nicht rot färben.
@Suite("TrendingCatalogMatcher · abseits des Aufrufers")
@MainActor
struct TrendingCatalogMatcherOffCallerTests {
    private func seeded(rows: Int, sourceKind: SourceKind = .m3uURL) throws -> (ModelContainer, UUID) {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let sourceID = UUID()
        let context = container.mainContext
        let source = Source(kind: sourceKind, displayName: "Test")
        source.id = sourceID
        context.insert(source)
        for index in 0..<rows {
            context.insert(CachedChannel(
                streamID: "v\(index)", name: "Titel Nummer \(index) (2020)", groupTitle: "Filme",
                kind: .vod, sourceID: sourceID
            ))
        }
        try context.save()
        return (container, sourceID)
    }

    private func movie(_ title: String, year: Int? = 2009) throws -> TrendingCatalogMatcher.MovieEntry {
        TrendingCatalogMatcher.MovieEntry(
            needles: [try #require(TrendingMatchRule.Needle(rawTitle: title))],
            expectedYear: year, aliasYearFallback: nil
        )
    }

    private func series(_ title: String) throws -> TrendingCatalogMatcher.SeriesEntry {
        TrendingCatalogMatcher.SeriesEntry(needles: [try #require(TrendingMatchRule.Needle(rawTitle: title))])
    }

    // MARK: - Abseits des Hauptthreads

    /// Beobachtungen des Rückrufs: wie viele Zeilen, und ob eine davon auf dem Hauptthread lief.
    private struct Observations {
        var rows = 0
        var ranOnMainThread = false
    }

    /// Sammelt die Beobachtungen thread-sicher; der Rückruf läuft auf dem Thread des Scans.
    private final class Probe: Sendable {
        private let state = Mutex(Observations())

        func observe() {
            state.withLock {
                $0.rows += 1
                if Thread.isMainThread { $0.ranOnMainThread = true }
            }
        }

        var seen: Observations { state.withLock { $0 } }
    }

    @Test func derFilmScanLaeuftAbseitsDesHauptthreads() async throws {
        let (container, sourceID) = try seeded(rows: 5)
        let probe = Probe()

        let results = try await TrendingCatalogMatcher.resolveMoviesOffCallerExecutor(
            modelContainer: container, entries: [try movie("Gesuchter Film", year: 2020)],
            sourceID: sourceID, rowObserver: { probe.observe() }
        )

        let seen = probe.seen
        #expect(results == [TrendingResolution.miss])
        #expect(seen.rows == 5)
        #expect(!seen.ranOnMainThread)
    }

    @Test func derXtreamSerienScanLaeuftAbseitsDesHauptthreads() async throws {
        let (container, sourceID) = try seeded(rows: 0, sourceKind: .xtream)
        let context = container.mainContext
        for index in 0..<3 {
            context.insert(CachedChannel(
                streamID: "s\(index)", name: "Serie \(index)", groupTitle: "Serien",
                kind: .series, sourceID: sourceID
            ))
        }
        try context.save()
        let probe = Probe()

        _ = try await TrendingCatalogMatcher.resolveSeriesOffCallerExecutor(
            modelContainer: container, entries: [try series("Gesuchte Serie")], sourceID: sourceID,
            rowObserver: { probe.observe() }
        )

        let seen = probe.seen
        #expect(seen.rows == 3)
        #expect(!seen.ranOnMainThread)
    }

    @Test func derM3USerienScanLaeuftAbseitsDesHauptthreads() async throws {
        let (container, sourceID) = try seeded(rows: 0, sourceKind: .m3uURL)
        let context = container.mainContext
        for index in 0..<3 {
            context.insert(CachedSeries(
                sourceID: sourceID, groupTitle: "Serien", seriesKey: "k\(index)", displayTitle: "Serie \(index)"
            ))
        }
        try context.save()
        let probe = Probe()

        _ = try await TrendingCatalogMatcher.resolveSeriesOffCallerExecutor(
            modelContainer: container, entries: [try series("Gesuchte Serie")], sourceID: sourceID,
            rowObserver: { probe.observe() }
        )

        let seen = probe.seen
        #expect(seen.rows == 3)
        #expect(!seen.ranOnMainThread)
    }

    // MARK: - Abbruch

    @Test func einBereitsAbgebrochenerAufruferBekommtKeinenScan() async throws {
        let (container, sourceID) = try seeded(rows: 10)
        let entry = try movie("Avatar")

        let caller = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await TrendingCatalogMatcher.resolveMoviesOffCallerExecutor(
                modelContainer: container, entries: [entry], sourceID: sourceID
            )
        }
        let seriesCaller = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await TrendingCatalogMatcher.resolveSeriesOffCallerExecutor(
                modelContainer: container, entries: [try series("Serie")], sourceID: sourceID
            )
        }

        await #expect(throws: CancellationError.self) { try await caller.value }
        await #expect(throws: CancellationError.self) { try await seriesCaller.value }
    }

    /// Was der Rückruf des Abbruch-Tests beobachtet hat.
    private struct GateObservations {
        var inspected = 0
        var ranOnMainThread = false
        var gateTimedOut = false
    }

    /// Der Abbruch des Aufrufers erreicht den laufenden Scan: Die erste Zeile hält an, bis der
    /// Abbruch ausgesprochen ist, die nächste Zeile kommt nicht mehr dran.
    ///
    /// **Der Handshake hat für jeden Fehlerweg einen Ausgang** (Muster
    /// `RecentAdditionsScannerBackgroundTests`): Der Strom endet mit der Aufrufer-Task (früher
    /// Fehler, leerer Scan); auf dem Hauptthread wartet der Rückruf nicht (er sperrte sonst genau
    /// den Thread, der ihn freigeben soll, und vermerkt es stattdessen); das Tor hat eine Frist
    /// als reine Hänger-Sicherung; die Freigabe erfolgt unbedingt.
    private func expectCancellationStopsRunningScan(
        _ start: (@escaping @Sendable () -> Void) -> Task<[TrendingResolution], Error>
    ) async {
        let observations = Mutex(GateObservations())
        let proceed = DispatchSemaphore(value: 0)
        let (firstRow, firstRowReached) = AsyncStream<Void>.makeStream()
        let caller = start {
            let isFirstRow = observations.withLock { state in
                state.inspected += 1
                return state.inspected == 1
            }
            guard isFirstRow else { return }
            guard !Thread.isMainThread else {
                observations.withLock { $0.ranOnMainThread = true }
                firstRowReached.yield()
                return
            }
            firstRowReached.yield()
            if proceed.wait(timeout: .now() + .seconds(30)) == .timedOut {
                observations.withLock { $0.gateTimedOut = true }
            }
        }
        // Der Strom endet auch, wenn die Aufrufer-Task ohne erste Zeile endet.
        let watcher = Task {
            _ = await caller.result
            firstRowReached.finish()
        }

        var reachedFirstRow = false
        for await _ in firstRow {
            reachedFirstRow = true
            break
        }
        caller.cancel()
        proceed.signal()
        let result = await caller.result
        watcher.cancel()
        let seen = observations.withLock { $0 }

        #expect(reachedFirstRow)
        #expect(!seen.ranOnMainThread)
        #expect(!seen.gateTimedOut)
        #expect(throws: CancellationError.self) { try result.get() }
        #expect(seen.inspected == 1)
    }

    @Test func einAbbruchStopptEinenLaufendenFilmScan() async throws {
        let (container, sourceID) = try seeded(rows: 20)
        let entry = try movie("Gesuchter Film", year: 2020)
        await expectCancellationStopsRunningScan { observer in
            Task {
                try await TrendingCatalogMatcher.resolveMoviesOffCallerExecutor(
                    modelContainer: container, entries: [entry], sourceID: sourceID, rowObserver: observer
                )
            }
        }
    }

    @Test func einAbbruchStopptEinenLaufendenM3USerienScan() async throws {
        let (container, sourceID) = try seeded(rows: 0, sourceKind: .m3uURL)
        let context = container.mainContext
        for index in 0..<20 {
            context.insert(CachedSeries(
                sourceID: sourceID, groupTitle: "Serien", seriesKey: "k\(index)", displayTitle: "Serie \(index)"
            ))
        }
        try context.save()
        let entry = try series("Gesuchte Serie")
        await expectCancellationStopsRunningScan { observer in
            Task {
                try await TrendingCatalogMatcher.resolveSeriesOffCallerExecutor(
                    modelContainer: container, entries: [entry], sourceID: sourceID, rowObserver: observer
                )
            }
        }
    }

    // MARK: - Ergebnisgleichheit

    @Test func filmeLiefernDieselbenTrefferWieDerDirekteAufruf() async throws {
        let (container, sourceID) = try seeded(rows: 5)
        let context = container.mainContext
        for (id, name) in [("a1", "DE| Avatar (2009) 4K"), ("a2", "Avatar (2009) FHD"), ("a3", "Avatar FHD")] {
            context.insert(CachedChannel(
                streamID: id, name: name, groupTitle: "Filme", kind: .vod, sourceID: sourceID
            ))
        }
        try context.save()
        let entries = [try movie("Avatar"), try movie("Unbekannt")]

        let direkt = try await TrendingCatalogMatcher.make(modelContainer: container)
            .resolveMovies(entries: entries, sourceID: sourceID)
        let abseits = try await TrendingCatalogMatcher.resolveMoviesOffCallerExecutor(
            modelContainer: container, entries: entries, sourceID: sourceID
        )

        #expect(abseits == direkt)
        #expect(abseits.first != .miss)
        #expect(abseits.last == .miss)
    }

    @Test func xtreamSerienLiefernDieselbenTrefferWieDerDirekteAufruf() async throws {
        let (container, sourceID) = try seeded(rows: 0, sourceKind: .xtream)
        let context = container.mainContext
        context.insert(CachedChannel(
            streamID: "s1", name: "Breaking Bad", groupTitle: "Serien", kind: .series, sourceID: sourceID
        ))
        try context.save()
        let entries = [try series("Breaking Bad"), try series("Unbekannt")]

        let direkt = try await TrendingCatalogMatcher.make(modelContainer: container)
            .resolveSeries(entries: entries, sourceID: sourceID)
        let abseits = try await TrendingCatalogMatcher.resolveSeriesOffCallerExecutor(
            modelContainer: container, entries: entries, sourceID: sourceID
        )

        #expect(abseits == direkt)
        guard case .xtreamSeries = abseits[0] else {
            Issue.record("Erster Treffer ist keine Xtream-Serie")
            return
        }
    }

    @Test func m3uSerienLiefernDieselbenTrefferWieDerDirekteAufruf() async throws {
        let (container, sourceID) = try seeded(rows: 0, sourceKind: .m3uURL)
        let context = container.mainContext
        context.insert(CachedSeries(
            sourceID: sourceID, groupTitle: "Serien", seriesKey: "breaking-bad", displayTitle: "Breaking Bad"
        ))
        try context.save()
        let entries = [try series("Breaking Bad"), try series("Unbekannt")]

        let direkt = try await TrendingCatalogMatcher.make(modelContainer: container)
            .resolveSeries(entries: entries, sourceID: sourceID)
        let abseits = try await TrendingCatalogMatcher.resolveSeriesOffCallerExecutor(
            modelContainer: container, entries: entries, sourceID: sourceID
        )

        #expect(abseits == direkt)
        guard case .m3uSeries = abseits[0] else {
            Issue.record("Erster Treffer ist keine M3U-Serie")
            return
        }
    }
}
