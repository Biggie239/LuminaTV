import Foundation
import SwiftData
import Testing
import IPTVModels
@testable import IPTVSync

/// B-908 P6-1, Plan §30.d SU9 bis SU13 und SU15: Seiten, Stempel, M3U-Verzeichnis, Arten und Abbruch der Suche in
/// Betriebsart. Alle Fixtures sind erfunden.
@MainActor
struct CatalogSearcherTitlesRunTests {
    private let world: TitleListWorld

    init() throws { world = try TitleListWorld() }

    private func streams(_ results: SearchResults) -> [String] { results.movies.map(\.streamID) }

    // MARK: - SU9

    /// SU9: Je Seite höchstens zwei Ankerabrufe. 128 verschiedene Streams sind zwei Seiten zu 64, je 50 + 14 Kennungen.
    /// Rot, wenn ohne Blöcke oder je Zeile aufgelöst wird.
    @Test func su9JeSeiteHoechstensZweiAnkerabrufe() async throws {
        for index in 0..<128 {
            world.version("s\(index)", String(format: "%03d", index), key: "t:\(index)", order: index)
        }
        let fetches = TitleListCounter()
        let results = try await world.search(limit: 200, probe: world.countingProbe(fetches))
        #expect(results.movies.count == 128)
        #expect(fetches.value == 4, "zwei Seiten, je zwei Blöcke")
    }

    /// SU9: Eine Zeile mit roher Kennung K, deren Stream eine zweite Zeile mit anderer Kennung hat, bündelt nicht.
    /// Rot, wenn die rohe `row.titleKey` benutzt wird.
    @Test func su9RoheKennungOhneEindeutigenAnkerBuendeltNicht() async throws {
        world.row("m", name: "Testfilm Alpha", group: "A", key: "t:1", order: 1)
        world.row("m", name: "Testfilm Alpha B", group: "B", key: "t:2", order: 2)
        world.row("n", name: "Testfilm Beta", group: "A", key: "t:1", order: 3)
        let results = try await world.search()
        #expect(results.movies.count == 3, "M zweimal als eigene Karte, N als eigene Karte")
    }

    // MARK: - SU10, SU11

    /// SU10: Stempel nicht aktuell: ungebündelt, null Ankerabrufe. Rot, wenn der Stempel ignoriert wird.
    @Test func su10NichtAktuellerStempelUngebuendeltOhneAnkerabruf() async throws {
        world.version("a", "Alpha")
        world.version("b", "Beta")
        try world.setStamp(0)
        let fetches = TitleListCounter()
        let results = try await world.search(probe: world.countingProbe(fetches))
        #expect(streams(results) == ["a", "b"])
        #expect(fetches.value == 0)
    }

    /// SU11: Der Stempel wechselt im Lauf: ungebündeltes Ergebnis wie die Basis, **kein Wurf**. Rot, wenn die zweite
    /// Lesung entfernt wird: Dann stünde nur eine Karte da.
    @Test func su11StempelWechseltImLaufErgebnisWieBasisKeinWurf() async throws {
        world.version("a", "Alpha")
        world.version("b", "Beta")
        try world.save()
        let results = try await world.search(probe: world.flipStampOnFirstFetch(to: 0))
        #expect(streams(results) == ["a", "b"])
    }

    // MARK: - SU12 (M3U-Verzeichnis)

    /// SU12: Zwei Verzeichniszeilen gleicher Kennung sind eine Karte; eine leere Kennung bildet nie eine Identität.
    /// Rot, wenn die leere Kennung als Schlüssel gilt.
    @Test func su12VerzeichnisBuendeltUeberDieKennungLeerNie() async throws {
        world.dir("s1", title: "Testserie Alpha", key: "t:1", order: 1)
        world.dir("s2", title: "Testserie Beta", key: "t:1", order: 2)
        world.dir("s3", title: "Testserie Gamma", key: "", order: 3)
        world.dir("s4", title: "Testserie Delta", key: "", order: 4)
        let results = try await world.search("testserie", kinds: [.series], m3uSources: [world.source])
        #expect(results.m3uSeries.map(\.seriesKey) == ["s1", "s4", "s3"], "Alpha, Delta, Gamma; s2 (Beta) ist unterdrückt")
    }

    /// Das Verzeichnis folgt dem Verzeichnis-Stempel und den Favoriten (K11) wie die Kanäle.
    @Test func su12VerzeichnisStempelUndFavoriten() async throws {
        world.dir("s1", title: "Testserie Alpha", key: "t:1", order: 1)
        world.dir("s2", title: "Testserie Beta", key: "t:1", order: 2)
        world.container.mainContext.insert(FavoriteChannel(
            channelStreamID: "", sourceID: world.source, kind: .series, seriesKey: "s2", seriesGroupTitle: "G"
        ))
        let bundled = try await world.search("testserie", kinds: [.series], m3uSources: [world.source])
        #expect(bundled.m3uSeries.map(\.seriesKey) == ["s2"], "der Favorit vertritt den Titel")
        #expect(bundled.favoriteSeriesIDs == Set(bundled.m3uSeries.map(\.id)))
        let meta = try #require(try world.container.mainContext.fetch(FetchDescriptor<CachedSourceMeta>()).first)
        meta.seriesDirectoryTitleKeyVersion = 0
        let stale = try await world.search("testserie", kinds: [.series], m3uSources: [world.source])
        #expect(stale.m3uSeries.map(\.seriesKey) == ["s2", "s1"], "Stempel nicht aktuell: Basis, Favorit vorn")
    }

    /// SU12: Verzeichnis-Stempel nicht aktuell: Basisdurchlauf ohne Zeilenlauf des gebündelten Wegs. Rot, wenn die
    /// erste Stempel-Lesung fehlt (das Fenster öffnete sich trotzdem).
    @Test func su12VerzeichnisNichtAktuellerStempelKeinGebuendelterDurchlauf() async throws {
        world.dir("s1", title: "Testserie Alpha", key: "t:1", order: 1)
        world.dir("s2", title: "Testserie Beta", key: "t:1", order: 2)
        try world.save()
        TitleListWorld.setDirectoryStamp(0, container: world.container)
        let fetches = TitleListCounter()
        let results = try await world.search(
            "testserie", kinds: [.series], m3uSources: [world.source], probe: world.windowProbe(fetches)
        )
        #expect(results.m3uSeries.map(\.seriesKey) == ["s1", "s2"])
        #expect(fetches.value == 0)
    }

    /// SU12: Der Verzeichnis-Stempel wechselt im Lauf: Ergebnis wie die Basis, kein Wurf. Rot, wenn die zweite
    /// Stempel-Lesung fehlt (dann stünde nur eine Karte da).
    @Test func su12VerzeichnisStempelWechseltImLaufErgebnisWieBasis() async throws {
        world.dir("s1", title: "Testserie Alpha", key: "t:1", order: 1)
        world.dir("s2", title: "Testserie Beta", key: "t:1", order: 2)
        try world.save()
        let results = try await world.search(
            "testserie", kinds: [.series], m3uSources: [world.source], probe: world.flipDirectoryStampOnFirstFetch(to: 0)
        )
        #expect(results.m3uSeries.map(\.seriesKey) == ["s1", "s2"])
    }

    // MARK: - SU13

    /// SU13: Live und M3U-Waisen werden nie gebündelt, und es gibt keinen Ankerabruf. Rot, wenn die Art nicht
    /// geprüft wird.
    @Test func su13LiveUndM3UWaisenNieGebuendelt() async throws {
        world.row("l1", name: "Testsender Alpha", key: "t:1", kind: .live, order: 1)
        world.row("l2", name: "Testsender Beta", key: "t:1", kind: .live, order: 2)
        world.row("o1", name: "Testsender Gamma", key: "t:2", kind: .series, order: 3)
        world.row("o2", name: "Testsender Delta", key: "t:2", kind: .series, order: 4)
        let fetches = TitleListCounter()
        let results = try await world.search(
            "testsender", kinds: [.live, .series], m3uSources: [world.source], probe: world.countingProbe(fetches)
        )
        #expect(results.live.map(\.streamID) == ["l1", "l2"])
        #expect(Set(results.series.map(\.streamID)) == ["o1", "o2"])
        #expect(fetches.value == 0)
    }

    /// Xtream-Serien (Art `.series`, keine M3U-Quelle) bündeln wie Filme.
    @Test func xtreamSerienBuendelnWieFilme() async throws {
        world.row("a", name: "Testserie Alpha", key: "t:1", kind: .series, order: 1)
        world.row("b", name: "Testserie Beta", key: "t:1", kind: .series, order: 2)
        let results = try await world.search("testserie", kinds: [.series])
        #expect(results.series.map(\.streamID) == ["a"])
    }

    // MARK: - SU15

    /// SU15: Ein Abbruch mitten im Lauf wirft, es gibt kein Teilergebnis. Der Haken bricht die Task nach dem ersten
    /// Ankerabruf der ersten Seite ab; die nächste Zeile wirft. Die Suche läuft in einer **eigenen** Task: Würde der
    /// Haken die Task des Tests abbrechen, meldet Swift Testing den Test als übersprungen statt bestanden.
    @Test func su15AbbruchMitteImLaufWirftKeinTeilergebnis() async throws {
        for index in 0..<70 { world.version("s\(index)", String(format: "%03d", index), key: "t:\(index)", order: index) }
        try world.save()
        let probe = TitleListAnchors.Probe(read: { withUnsafeCurrentTask { $0?.cancel() } })
        let search = Task { try await world.search(limit: 200, probe: probe) }
        let outcome = await search.result
        #expect(throws: CancellationError.self) { try outcome.get() }
    }
}

// MARK: - SU14 (Lesemarke)

extension CatalogSearcherTitlesRunTests {
    /// SU14: `hiddenMark` ist die Menge, die der Lauf las. Ein Haken in der Marker-Lesung der Klammer blendet nach
    /// dieser Lesung eine weitere Kategorie aus (eigener Kontext). Rot, wenn die Marke aus einer zweiten Lesung stammt:
    /// Dann enthielte sie „Neu“.
    @Test func su14DieMarkeIstDieMengeDieDerLaufLas() async throws {
        world.version("a", "Alpha", group: "G")
        world.hide("Weg")
        try world.save()
        let container = world.container
        let source = world.source
        let inserted = TitleListCounter()
        let reader: ChannelFetch.GenerationReader = { [generation = world.generation] _, _ in
            if inserted.value == 0 {
                inserted.hit()
                let context = ModelContext(container)
                context.insert(HiddenGroup(sourceID: source, kind: .vod, groupTitle: "Neu"))
                try? context.save()
            }
            return generation
        }
        let searcher = CatalogSearcher.make(modelContainer: container)
        let results = try await searcher.search(
            query: "testfilm", visibleSourceIDs: [source], kinds: [.vod], rawScanCap: CatalogSearcher.defaultRawScanCap,
            generationReader: reader, titleMode: TitleListWorld.grouping
        )
        #expect(inserted.value == 1, "der Haken hat die zweite Ausblendung wirklich gespeichert")
        #expect(results.hiddenMark == [HiddenGroupKey(sourceID: source, kind: .vod, groupTitle: "Weg")])
        let fresh = try TitleListHiddenMark.read(in: ModelContext(container), sourceIDs: [source])
        #expect(fresh.count == 2, "Gegenprobe: eine frische Lesung sieht beide")
        #expect(results.hiddenMark != fresh, "der Vergleich an der Wirkstelle würde die Abweichung erkennen")
    }

    @Test func su14OhneBetriebsartKeineMarke() async throws {
        world.version("a", "Alpha")
        world.hide("Weg")
        #expect(try await world.search(mode: nil).hiddenMark == nil)
        #expect(try await world.search(mode: TitleListWorld.grouping).hiddenMark?.count == 1)
        #expect(SearchResults.empty.hiddenMark == nil)
    }
}

// MARK: - F1 (frühe Rückwege), F2 (Favoriten im Stempelfenster), F5 (eine Form von „aus“)

extension CatalogSearcherTitlesRunTests {
    private func searchDirect(
        _ query: String = "testfilm", sources: [UUID]? = nil, limit: Int = 30, mode: TitleListMode?,
        locks: ContentLockSnapshot = .off
    ) async throws -> SearchResults {
        try world.save()
        let searcher = CatalogSearcher.make(modelContainer: world.container)
        return try await searcher.search(
            query: query, visibleSourceIDs: sources ?? [world.source], limitPerKind: limit, kinds: [.vod],
            locks: locks, titleMode: mode
        )
    }

    /// F1: Jeder Rückweg von `search` in Betriebsart trägt die Lesemarke: zu kurze Anfrage, keine Quelle,
    /// `limitPerKind <= 0` und der volle Lauf. Nur „alles gesperrt“ bleibt ohne Marke (null Abfragen, B-876). Ohne
    /// Betriebsart gibt es nirgends eine. Rot, wenn ein früher Rückweg `.empty` liefert.
    @Test func f1AlleRueckwegeVonSearchTragenDieLesemarke() async throws {
        world.version("a", "Alpha")
        world.hide("Weg")
        try world.save()
        let marked = try TitleListHiddenMark.read(in: ModelContext(world.container), sourceIDs: [world.source])
        #expect(marked.count == 1)
        let grouping = TitleListWorld.grouping
        let short = try await searchDirect("a", mode: grouping)
        let noSources = try await searchDirect(sources: [], mode: grouping)
        let noLimit = try await searchDirect(limit: 0, mode: grouping)
        let full = try await searchDirect(mode: grouping)
        #expect(short.isEmpty && short.hiddenMark == marked, "zu kurze Anfrage")
        #expect(noSources.isEmpty && noSources.hiddenMark == [], "keine Quelle: die leere Menge, nicht nil")
        #expect(noLimit.isEmpty && noLimit.hiddenMark == marked, "limitPerKind 0")
        #expect(full.hiddenMark == marked && !full.isEmpty, "voller Lauf")
        let everything = try await searchDirect(mode: grouping, locks: .lockEverything)
        #expect(everything.isEmpty && everything.hiddenMark == nil, "alles gesperrt: keine Abfrage, keine Marke")
        for mode in [nil, TitleListWorld.ungrouped] {
            #expect(try await searchDirect("a", mode: mode).hiddenMark == nil)
            #expect(try await searchDirect(sources: [], mode: mode).hiddenMark == nil)
            #expect(try await searchDirect(limit: 0, mode: mode).hiddenMark == nil)
            #expect(try await searchDirect(mode: mode).hiddenMark == nil)
        }
    }

    /// F2: Die Favoriten des Verzeichnisses werden **nach** der ersten Stempel-Lesung gelesen. Ein Haken zwischen
    /// beiden schreibt die Kennung des Favoriten um (wie eine Heilung): Der Vorlauf sieht die neue Kennung, und die
    /// gleiche Kennung unterdrückt die zweite Fassung. Rot, wenn die Favoriten vor dem Stempel gelesen werden: Dann
    /// trägt der Vorlauf die alte Kennung und beide Karten stehen da.
    @Test func su12VerzeichnisFavoritenLiegenImStempelFenster() async throws {
        world.dir("s1", title: "Testserie Alpha", key: "t:1", order: 1)
        world.dir("s2", title: "Testserie Beta", key: "t:2", order: 2)
        world.container.mainContext.insert(FavoriteChannel(
            channelStreamID: "", sourceID: world.source, kind: .series, seriesKey: "s1", seriesGroupTitle: "G"
        ))
        try world.save()
        let container = world.container
        let rewrite = world.onFirstFetch { TitleListWorld.setDirectoryKey("s1", to: "t:2", container: container) }
        let results = try await world.search(
            "testserie", kinds: [.series], m3uSources: [world.source], probe: rewrite
        )
        #expect(results.m3uSeries.map(\.seriesKey) == ["s1"], "s2 trägt jetzt dieselbe Kennung wie der Favorit")
    }

    /// F5: „Aus“ hat eine Form. Ein Modus mit `isGrouping == false` ist dasselbe wie kein Modus, für Filme, Xtream-
    /// Serien und das M3U-Verzeichnis: dasselbe Ergebnis **einschließlich** der Lesemarke, keine zusätzliche Abfrage.
    /// Rot, wenn die Formen verschieden behandelt werden.
    @Test func su1EineFormVonAusFuerSerienUndVerzeichnis() async throws {
        world.version("a", "Alpha")
        world.version("b", "Beta")
        world.row("sa", name: "Testfilm Serie A", key: "t:2", kind: .series, order: 3)
        world.row("sb", name: "Testfilm Serie B", key: "t:2", kind: .series, order: 4)
        world.hide("Weg")
        let fetches = TitleListCounter()
        let none = try await world.search(mode: nil, kinds: [.vod, .series], probe: world.countingProbe(fetches))
        let off = try await world.search(
            mode: TitleListWorld.ungrouped, kinds: [.vod, .series], probe: world.countingProbe(fetches)
        )
        #expect(none.movies.count == 2 && none.series.count == 2, "ungebündelt wie die Basis")
        #expect(none == off)
        #expect(none.hiddenMark == nil)
        world.dir("d1", title: "Testfilm Dir A", key: "t:3", order: 1)
        world.dir("d2", title: "Testfilm Dir B", key: "t:3", order: 2)
        let noneDir = try await world.search(
            mode: nil, kinds: [.series], m3uSources: [world.source], probe: world.countingProbe(fetches)
        )
        let offDir = try await world.search(
            mode: TitleListWorld.ungrouped, kinds: [.series], m3uSources: [world.source],
            probe: world.countingProbe(fetches)
        )
        #expect(noneDir.m3uSeries.count == 2)
        #expect(noneDir == offDir)
        #expect(fetches.value == 0)
    }
}
