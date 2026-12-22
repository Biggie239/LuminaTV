import Foundation
import SwiftData
import Testing
import IPTVModels
@testable import IPTVSync

/// B-939: Leser und Zusammenführung wählen EINE gemeinsame Meta-Zeile je Marker-Art — für Katalog
/// (je `ChannelKind`) und Programmführer gleich. Regel: die jüngste Zeile, die für die Art einen
/// Marker trägt, sonst die jüngste Zeile; bei Gleichstand mit verschiedenen Markern die kleinste
/// Marker-UUID (Hex-Schreibweise). Die Tests nutzen nur die öffentlichen Leser und Schreibwege, damit
/// sie gegen den alten Stand rot laufen können (Rot-Proben im PR).
@Suite struct SourceMetaSelectionTests {
    private let start = Date(timeIntervalSince1970: 1_700_000_000)
    /// Feste Marker: `low` gewinnt jeden Gleichstand gegen `high`.
    private let low = UUID(uuidString: "00000000-0000-0000-0000-00000000000A")!
    private let high = UUID(uuidString: "FFFFFFFF-FFFF-FFFF-FFFF-FFFFFFFFFFFF")!

    private struct Setup {
        let container: ModelContainer
        let cache: ChannelCacheRepository
        let p: UUID
    }

    /// Alles, was ein Leser über die Meta-Zeilen einer Quelle sieht.
    private struct ReaderView: Equatable {
        var generations: [UUID?]
        var usesSortTitle: [Bool]
        var hasTitleKeys: [Bool]
        var hasChannelNumbers: Bool
        var hasSeriesDirectoryKeys: Bool
        var programme: UUID?
    }

    private func makeSetup() throws -> Setup {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let p = UUID()
        try seedSource(sourceID: p, in: container)
        return Setup(container: container, cache: ChannelCacheRepository.make(modelContainer: container), p: p)
    }

    /// Eine Meta-Zeile; `stamped` setzt die Stempel der genannten Katalogarten auf „aktuell".
    private func meta(
        _ s: Setup, at seconds: TimeInterval, live: UUID? = nil, vod: UUID? = nil, series: UUID? = nil,
        programme: UUID? = nil, stamped: Set<ChannelKind> = []
    ) -> CachedSourceMeta {
        let row = CachedSourceMeta(
            sourceID: s.p, lastRefreshedAt: Date(timeIntervalSince1970: seconds), activeProgrammeGeneration: programme
        )
        row.setActiveChannelGeneration(live, for: .live)
        row.setActiveChannelGeneration(vod, for: .vod)
        row.setActiveChannelGeneration(series, for: .series)
        for kind in stamped {
            row.setSortTitleVersion(TitleSanitizer.displayTitleVersion, for: kind)
            row.setTitleKeyVersion(TitleIdentity.ruleVersion, for: kind)
            if kind == .live { row.liveHasChannelNumbers = true }
            if kind == .series { row.seriesDirectoryTitleKeyVersion = TitleIdentity.ruleVersion }
        }
        return row
    }

    private func insert(_ rows: [CachedSourceMeta], in s: Setup) throws {
        let context = ModelContext(s.container)
        for row in rows { context.insert(row) }
        try context.save()
    }

    private func readerView(_ s: Setup, in context: ModelContext? = nil) throws -> ReaderView {
        let context = context ?? ModelContext(s.container)
        let kinds = ChannelKind.allCases
        return ReaderView(
            generations: try kinds.map { try ChannelFetch.activeGeneration(sourceID: s.p, kind: $0, in: context) },
            usesSortTitle: try kinds.map { try ChannelFetch.usesSortTitle(sourceID: s.p, kind: $0, in: context) },
            hasTitleKeys: try kinds.map { try ChannelFetch.hasCurrentTitleKeys(sourceID: s.p, kind: $0, in: context) },
            hasChannelNumbers: try ChannelFetch.sortFlags(sourceID: s.p, kind: .live, in: context).usesChannelNumbers,
            hasSeriesDirectoryKeys: try ChannelFetch.hasCurrentSeriesDirectoryTitleKeys(sourceID: s.p, in: context),
            programme: try ProgrammeFetch.activeGeneration(sourceID: s.p, in: context)
        )
    }

    private func metaRowCount(_ s: Setup) throws -> Int {
        let p = s.p
        return try ModelContext(s.container).fetchCount(
            FetchDescriptor<CachedSourceMeta>(predicate: #Predicate { $0.sourceID == p })
        )
    }

    private func nowTitle(_ s: Setup) async throws -> String? {
        try await ProgrammeStore(modelContainer: s.container)
            .nowNext(tvgID: "tvg-1", sourceID: s.p, at: start.addingTimeInterval(300)).now?.title
    }

    /// „Alt" im gemeinsamen Altpool, „Neu" unter `generation` der Quelle.
    private func insertProgrammes(_ s: Setup, generation: UUID) throws {
        let context = ModelContext(s.container)
        context.insert(CachedProgramme(
            channelTvgID: "tvg-1", title: "Alt", start: start, stop: start.addingTimeInterval(900), sourceID: nil
        ))
        context.insert(CachedProgramme(
            channelTvgID: "tvg-1", title: "Neu", start: start, stop: start.addingTimeInterval(900),
            sourceID: s.p, generation: generation
        ))
        try context.save()
    }

    // MARK: - Katalog: die künstliche Lage aus `aWriteConsolidatesCatalogGenerationMarkers`

    /// Die drei Marker liegen auf drei verschiedenen älteren Zeilen, die jüngste trägt keinen. Der
    /// Leser zeigt jeden Katalog **ohne vorherige Zusammenführung**, ohne den Kontext zu verändern —
    /// und danach (nach der Zusammenführung) dasselbe.
    ///
    /// Rot-Probe: gegen den alten Leser (`fetchLimit 1`, jüngste Zeile) liefert jede Art `nil` und
    /// jeden Stempel `false`.
    @Test func theCatalogReaderFollowsTheMarkerRowsWithoutConsolidating() async throws {
        let s = try makeSetup()
        let (live, vod, series) = (UUID(), UUID(), UUID())
        try insert([
            meta(s, at: 3_000),
            meta(s, at: 2_000, live: live, stamped: [.live]),
            meta(s, at: 1_000, vod: vod, stamped: [.vod]),
            meta(s, at: 500, series: series, stamped: [.series])
        ], in: s)

        let context = ModelContext(s.container)
        let before = try readerView(s, in: context)

        #expect(before.generations == [live, vod, series])
        #expect(before.usesSortTitle == [true, true, true], "Stempel aus derselben Zeile wie der Marker der Art")
        #expect(before.hasTitleKeys == [false, true, true], "Live trägt nie eine Titel-Kennung")
        #expect(before.hasChannelNumbers, "Nummern-Flagge von der Live-Zeile")
        #expect(before.hasSeriesDirectoryKeys, "Serienverzeichnis von der Serien-Zeile")
        #expect(!context.hasChanges, "die Lesung hinterlässt keine ungespeicherten Änderungen")
        #expect(try metaRowCount(s) == 4, "nichts zusammengeführt oder gelöscht")

        try await s.cache.markRefreshed(sourceID: s.p, at: Date(timeIntervalSince1970: 4_000))

        #expect(try metaRowCount(s) == 1)
        #expect(try readerView(s) == before, "nach der Zusammenführung sieht der Leser dasselbe")
    }

    /// Der Stempel kommt aus der Zeile des Markers — nicht aus der jüngsten. Die jüngste ist gestempelt,
    /// die Marker-Zeile nicht: Sortiert werden darf nicht nach dem Sortiertitel (B-724-Regel „eine Zeile").
    ///
    /// Rot-Probe: der alte Leser nähme die jüngste Zeile (`usesSortTitle == true`, Marker `nil`).
    @Test func stampAndMarkerComeFromTheSameRow() async throws {
        let s = try makeSetup()
        let live = UUID()
        try insert([
            meta(s, at: 3_000, stamped: [.live]),
            meta(s, at: 1_000, live: live)
        ], in: s)

        let before = try readerView(s)
        #expect(before.generations[0] == live)
        #expect(before.usesSortTitle[0] == false)
        #expect(before.hasChannelNumbers == false)

        try await s.cache.markRefreshed(sourceID: s.p)

        #expect(try readerView(s) == before, "die Zusammenführung bringt Marker und Stempel gemeinsam mit")
    }

    // MARK: - Programmführer: dieselbe Lage

    /// Marker auf der älteren Zeile, jüngste ohne Marker. Der Leser zeigt die eigene Generation statt
    /// des Altpools (ohne Zusammenführung), und die Zusammenführung behält den Marker samt Herkunft.
    ///
    /// Rot-Probe: gegen den alten Leser liest die Playlist den Altpool („Alt").
    @Test func theProgrammeReaderShowsTheOwnGenerationInsteadOfTheLegacyPool() async throws {
        let s = try makeSetup()
        let generation = UUID()
        let older = meta(s, at: 1_000, programme: generation)
        older.epgOriginRaw = "custom"
        try insert([meta(s, at: 2_000), older], in: s)
        try insertProgrammes(s, generation: generation)

        let context = ModelContext(s.container)
        #expect(try ProgrammeFetch.activeGeneration(sourceID: s.p, in: context) == generation)
        #expect(!context.hasChanges)
        #expect(try await nowTitle(s) == "Neu")
        #expect(try metaRowCount(s) == 2, "ohne Zusammenführung gelesen")

        try await s.cache.markRefreshed(sourceID: s.p)

        #expect(try metaRowCount(s) == 1)
        #expect(try ProgrammeFetch.activeGeneration(sourceID: s.p, in: ModelContext(s.container)) == generation)
        #expect(try await nowTitle(s) == "Neu")
        let survivor = try #require(try ModelContext(s.container).fetch(FetchDescriptor<CachedSourceMeta>()).first)
        #expect(survivor.epgOriginRaw == "custom", "die Herkunft wandert mit dem Marker")
    }

    // MARK: - Gleichstand

    /// Gleich junge Zeilen, der Marker steht nur auf einer. In **beiden** Einfügefolgen finden Leser und
    /// Zusammenführung ihn (Katalog und Programmführer).
    ///
    /// Rot-Probe: der alte Leser wählte bei gleichem Zeitstempel je nach Zeilenreihenfolge die Zeile
    /// ohne Marker (`nil`) — in mindestens einer der beiden Folgen.
    @Test(arguments: [true, false])
    func aTieWithTheMarkerOnOneRowAlwaysFindsIt(markerRowFirst: Bool) async throws {
        let s = try makeSetup()
        let withMarker = meta(s, at: 2_000, live: low, programme: low, stamped: [.live])
        let without = meta(s, at: 2_000)
        try insert(markerRowFirst ? [withMarker, without] : [without, withMarker], in: s)
        try insertProgrammes(s, generation: low)

        let before = try readerView(s)
        #expect(before.generations[0] == low)
        #expect(before.programme == low)
        #expect(before.usesSortTitle[0])
        #expect(try await nowTitle(s) == "Neu")

        try await s.cache.markRefreshed(sourceID: s.p, at: Date(timeIntervalSince1970: 3_000))

        #expect(try metaRowCount(s) == 1)
        #expect(try readerView(s) == before)
        #expect(try await nowTitle(s) == "Neu")
    }

    /// Gleichstand mit zwei verschiedenen Markern: deterministisch (kleinste UUID), in beiden
    /// Einfügefolgen identisch, Leser vor und nach der Zusammenführung gleich — samt Stempeln der
    /// gewählten Zeile.
    ///
    /// Rot-Probe: der alte Leser nahm die erste Zeile des Fetch, also je Einfügefolge einen anderen
    /// Marker; die Zusammenführung behielt je Folge einen anderen EPG-Marker.
    @Test(arguments: [true, false])
    func aTieWithTwoDifferentMarkersIsDeterministic(lowRowFirst: Bool) async throws {
        let s = try makeSetup()
        let lowRow = meta(s, at: 2_000, live: low, vod: low, series: low, programme: low, stamped: [.live])
        let highRow = meta(s, at: 2_000, live: high, vod: high, series: high, programme: high, stamped: [.vod])
        try insert(lowRowFirst ? [lowRow, highRow] : [highRow, lowRow], in: s)

        let before = try readerView(s)
        #expect(before.generations == [low, low, low], "die kleinste Marker-UUID gewinnt")
        #expect(before.programme == low)
        #expect(before.usesSortTitle == [true, false, false], "Stempel der gewählten Zeile")

        try await s.cache.markRefreshed(sourceID: s.p, at: Date(timeIntervalSince1970: 3_000))

        #expect(try metaRowCount(s) == 1)
        #expect(try readerView(s) == before, "Leser vor = Leser nach der Zusammenführung")
    }

    /// Verschiedene Arten dürfen verschiedene Zeilen wählen: Hier gewinnt für Live die eine, für Filme
    /// die andere Zeile, und die Zusammenführung bildet beide auf den Überlebenden ab.
    @Test func differentKindsMayChooseDifferentRows() async throws {
        let s = try makeSetup()
        try insert([
            meta(s, at: 2_000, live: high, vod: low),
            meta(s, at: 2_000, live: low, vod: high)
        ], in: s)

        let before = try readerView(s)
        #expect(before.generations == [low, low, nil])

        try await s.cache.markRefreshed(sourceID: s.p)

        #expect(try readerView(s) == before)
    }

    // MARK: - Katalog-Umschwenk bei EPG-Gleichstand

    /// Ein Katalog-Umschwenk darf die EPG-Auswahl nicht verändern: Bei EPG-Gleichstand (Marker nur auf
    /// einer Zeile) blieb früher je nach Überlebender der EPG-Marker erhalten oder nicht.
    ///
    /// Rot-Probe: der alte `collapsingTies: true`-Weg übernahm die Werte der zufälligen Überlebenden
    /// und verwarf den EPG-Marker in einer der beiden Einfügefolgen.
    @Test(arguments: [true, false])
    func aCatalogSwapDuringAnEPGTieKeepsTheEPGSelection(markerRowFirst: Bool) async throws {
        let s = try makeSetup()
        let withMarker = meta(s, at: 2_000, programme: low)
        let without = meta(s, at: 2_000)
        try insert(markerRowFirst ? [withMarker, without] : [without, withMarker], in: s)
        try insertProgrammes(s, generation: low)
        #expect(try await nowTitle(s) == "Neu")
        let sourceID = s.p

        try await s.cache.swapForTest(sourceID: sourceID, scopedKind: .live) { staging, context in
            context.insert(CachedChannel(
                streamID: "neu", name: "Neu", groupTitle: "G", kind: .live, sourceID: sourceID,
                importOrder: 0, generation: staging
            ))
        }

        #expect(try metaRowCount(s) == 1)
        #expect(try ProgrammeFetch.activeGeneration(sourceID: s.p, in: ModelContext(s.container)) == low)
        #expect(try await nowTitle(s) == "Neu")
        #expect(try ChannelFetch.activeGeneration(sourceID: s.p, kind: .live, in: ModelContext(s.container)) != nil)
    }

    // MARK: - Ungültig machen

    /// `invalidateCatalogMarkers` setzt **alle** Zeilen auf `nil`: Würde eine Zeile übrig bleiben, griffe
    /// die Auswahl auf deren Marker zurück und die Löschung ließe den Katalog sichtbar.
    @Test func invalidatingTheMarkersClearsEveryRow() async throws {
        let s = try makeSetup()
        try insert([
            meta(s, at: 3_000),
            meta(s, at: 2_000, live: UUID(), stamped: [.live]),
            meta(s, at: 1_000, vod: UUID(), series: UUID(), stamped: [.vod])
        ], in: s)
        #expect(try readerView(s).generations.compactMap { $0 }.count == 3)

        try await s.cache.invalidateCatalogMarkers(sourceID: s.p)

        #expect(try readerView(s).generations == [nil, nil, nil])
    }

    // MARK: - Gleichstand mit gleichem Marker, verschiedene Stempel

    /// Zwei gleich junge Zeilen mit demselben Marker, aber verschiedenen Stempeln: Aus beliebig vielen
    /// frischen Kontexten und in beiden Einfügefolgen wählt der Leser dieselbe Zeile (typisierte Ordnung
    /// der `persistentModelID`), und die Zusammenführung erhält diesen Stempel.
    @Test(arguments: [true, false])
    func aTieWithTheSameMarkerPicksTheSameStampInFreshContexts(stampedFirst: Bool) async throws {
        let s = try makeSetup()
        let stamped = meta(s, at: 2_000, live: low, stamped: [.live])
        let plain = meta(s, at: 2_000, live: low)
        try insert(stampedFirst ? [stamped, plain] : [plain, stamped], in: s)

        let first = try readerView(s)
        for _ in 0..<3 { #expect(try readerView(s) == first, "stabil über frische Kontexte") }
        #expect(first.generations[0] == low)

        try await s.cache.markRefreshed(sourceID: s.p)

        #expect(try metaRowCount(s) == 1)
        #expect(try readerView(s) == first, "die Zusammenführung erhält den gewählten Stempel")
    }
}
