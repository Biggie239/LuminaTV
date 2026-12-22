import Foundation
import SwiftData
import Testing
import IPTVModels
@testable import IPTVSync

/// `TrendingCatalogMatcher` (B-780, Plan Abschnitt 2) — Katalog-Scan, Kennwort-Vorfilter,
/// Film-Jahresregel, Serien-Regel, Sichtbarkeit VOR dem Deckel, Stapel-Abgleich.
/// Gemeinsamer Aufbau der Matcher-Suiten — eine Stelle, damit die Suiten unten nicht zwei leicht
/// verschiedene Testwelten aufbauen.
@MainActor
private struct MatcherBed {
    func makeContainer() throws -> ModelContainer {
        try ModelContainerFactory.makeInMemoryContainer()
    }

    func insertChannel(
        _ container: ModelContainer, streamID: String, name: String, kind: ChannelKind,
        sourceID: UUID, group: String? = nil, generation: UUID? = nil
    ) throws {
        let context = container.mainContext
        context.insert(CachedChannel(
            streamID: streamID, name: name, groupTitle: group, kind: kind, sourceID: sourceID,
            generation: generation
        ))
        try context.save()
    }

    func insertSeries(
        _ container: ModelContainer, seriesKey: String, title: String, sourceID: UUID,
        group: String? = nil
    ) throws {
        let context = container.mainContext
        context.insert(CachedSeries(
            sourceID: sourceID, groupTitle: group, seriesKey: seriesKey, displayTitle: title
        ))
        try context.save()
    }

    func insertSource(_ container: ModelContainer, id: UUID, kind: SourceKind) throws {
        let context = container.mainContext
        let source = Source(kind: kind, displayName: "Test")
        source.id = id
        context.insert(source)
        try context.save()
    }

    func needle(_ title: String) throws -> TrendingMatchRule.Needle {
        try #require(TrendingMatchRule.Needle(rawTitle: title))
    }
}

@Suite("TrendingCatalogMatcher")
@MainActor
struct TrendingCatalogMatcherTests {
    private let bed = MatcherBed()
    // MARK: - Filme

    /// Zwei Fassungen desselben Films (beide mit Jahr) ergeben ZWEI Treffer; eine dritte Zeile
    /// ohne jedes Jahr bleibt trotz passendem Titel eine Lücke (Plan-Entscheidung 1).
    @Test func filmTreffernurMitJahrUndZweiFassungenWerdenBeideGefunden() async throws {
        let container = try bed.makeContainer()
        let sourceID = UUID()
        try bed.insertChannel(container, streamID: "v1", name: "DE| Avatar (2009) 4K", kind: .vod, sourceID: sourceID)
        try bed.insertChannel(container, streamID: "v2", name: "Avatar (2009) FHD", kind: .vod, sourceID: sourceID)
        try bed.insertChannel(container, streamID: "v3", name: "Avatar FHD", kind: .vod, sourceID: sourceID)

        let matcher = TrendingCatalogMatcher.make(modelContainer: container)
        let entry = TrendingCatalogMatcher.MovieEntry(
            needles: [try bed.needle("Avatar")], expectedYear: 2009, aliasYearFallback: nil
        )
        let result = try await matcher.resolveMovie(entry: entry, sourceID: sourceID)

        guard case let .movie(snapshots) = result else {
            Issue.record("Erwartete .movie, bekam \(result)")
            return
        }
        #expect(Set(snapshots.map(\.streamID)) == ["v1", "v2"])
    }

    /// Eigener, sprechender Test für Plan-Entscheidung 1: ein Film ohne jedes Jahr — weder im
    /// Katalognamen noch über den Alias-Rückfall — bleibt eine Lücke, auch wenn der Titel passt.
    @Test func filmOhneJedesJahrBleibtEineLuecke() async throws {
        let container = try bed.makeContainer()
        let sourceID = UUID()
        try bed.insertChannel(container, streamID: "v1", name: "Avatar FHD", kind: .vod, sourceID: sourceID)

        let matcher = TrendingCatalogMatcher.make(modelContainer: container)
        let entry = TrendingCatalogMatcher.MovieEntry(
            needles: [try bed.needle("Avatar")], expectedYear: 2009, aliasYearFallback: nil
        )
        let result = try await matcher.resolveMovie(entry: entry, sourceID: sourceID)

        #expect(result == .miss)
    }

    /// Der Alias-Rückfall (Befund A) rettet genau diesen Fall: derselbe Titel ohne Jahr im
    /// Katalognamen trifft, wenn ein Alias-Jahr mitkommt.
    @Test func aliasJahrRettetEinenTitelOhneEigenesJahr() async throws {
        let container = try bed.makeContainer()
        let sourceID = UUID()
        try bed.insertChannel(container, streamID: "v1", name: "Avatar FHD", kind: .vod, sourceID: sourceID)

        let matcher = TrendingCatalogMatcher.make(modelContainer: container)
        let entry = TrendingCatalogMatcher.MovieEntry(
            needles: [try bed.needle("Avatar")], expectedYear: 2009, aliasYearFallback: 2009
        )
        let result = try await matcher.resolveMovie(entry: entry, sourceID: sourceID)

        guard case let .movie(snapshots) = result else {
            Issue.record("Erwartete .movie, bekam \(result)")
            return
        }
        #expect(snapshots.map(\.streamID) == ["v1"])
    }

    /// Ein Qualitäts-Tag MITTEN im Titel darf den Kennwort-Vorfilter nicht aushebeln.
    @Test func qualitaetsTagMittenImTitelTrifftUeberDenKennwortVorfilter() async throws {
        let container = try bed.makeContainer()
        let sourceID = UUID()
        try bed.insertChannel(
            container, streamID: "v1", name: "Avatar 4K The Way of Water (2022)", kind: .vod,
            sourceID: sourceID
        )

        let matcher = TrendingCatalogMatcher.make(modelContainer: container)
        let entry = TrendingCatalogMatcher.MovieEntry(
            needles: [try bed.needle("Avatar The Way of Water")], expectedYear: 2022, aliasYearFallback: nil
        )
        let result = try await matcher.resolveMovie(entry: entry, sourceID: sourceID)

        guard case let .movie(snapshots) = result else {
            Issue.record("Erwartete .movie, bekam \(result)")
            return
        }
        #expect(snapshots.map(\.streamID) == ["v1"])
    }

    /// Entscheidung 2 des Entwurfs: Der Originaltitel trifft, wenn der lokalisierte Titel nicht
    /// passt.
    @Test func originaltitelTrifftWennDerLokalisierteTitelNichtPasst() async throws {
        let container = try bed.makeContainer()
        let sourceID = UUID()
        try bed.insertChannel(container, streamID: "v1", name: "Vácuo (2024)", kind: .vod, sourceID: sourceID)

        let matcher = TrendingCatalogMatcher.make(modelContainer: container)
        let entry = TrendingCatalogMatcher.MovieEntry(
            needles: [try bed.needle("Vazio"), try bed.needle("Vácuo")], expectedYear: 2024, aliasYearFallback: nil
        )
        let result = try await matcher.resolveMovie(entry: entry, sourceID: sourceID)

        guard case let .movie(snapshots) = result else {
            Issue.record("Erwartete .movie, bekam \(result)")
            return
        }
        #expect(snapshots.map(\.streamID) == ["v1"])
    }

    /// Eine Zeile fremder Generation und eine Promo-Zeile (`####`) bleiben draußen, obwohl Titel
    /// UND Jahr sonst passen würden.
    @Test func fremdeGenerationUndPromoZeileBleibenDraussen() async throws {
        let container = try bed.makeContainer()
        let sourceID = UUID()
        try bed.insertChannel(container, streamID: "v1", name: "Avatar (2009)", kind: .vod, sourceID: sourceID)
        try bed.insertChannel(
            container, streamID: "v2", name: "Avatar (2009)", kind: .vod, sourceID: sourceID,
            generation: UUID()
        )
        try bed.insertChannel(
            container, streamID: "v3", name: "#### Avatar (2009) ####", kind: .vod, sourceID: sourceID
        )
        try bed.insertChannel(
            container, streamID: "v4", name: "Avatar (2009)", kind: .vod, sourceID: sourceID,
            group: "## Versteckt"
        )

        let matcher = TrendingCatalogMatcher.make(modelContainer: container)
        let entry = TrendingCatalogMatcher.MovieEntry(
            needles: [try bed.needle("Avatar")], expectedYear: 2009, aliasYearFallback: nil
        )
        let result = try await matcher.resolveMovie(entry: entry, sourceID: sourceID)

        guard case let .movie(snapshots) = result else {
            Issue.record("Erwartete .movie, bekam \(result)")
            return
        }
        #expect(snapshots.map(\.streamID) == ["v1"])
    }

    /// Das Not-Ventil ist bewusst eine Trunkierung: Steht der Treffer alphabetisch HINTER dem
    /// `scanCap`, fehlt er — genau das belegt dieser Test (Muster
    /// `CatalogSearcherLimitsTests.notVentilTrunkiertBewusst`).
    @Test func scanCapTrunkiertSichtbar() async throws {
        let container = try bed.makeContainer()
        let sourceID = UUID()
        for index in 0..<20 {
            try bed.insertChannel(
                container, streamID: String(format: "a%04d", index), name: "Ganz anderer Titel \(index)",
                kind: .vod, sourceID: sourceID
            )
        }
        // Alphabetisch NACH den 20 Füll-Zeilen — der Scan bricht laut `streamID`-Sortierung vorher ab.
        try bed.insertChannel(container, streamID: "z-treffer", name: "Avatar (2009)", kind: .vod, sourceID: sourceID)

        let matcher = TrendingCatalogMatcher.make(modelContainer: container)
        let entry = TrendingCatalogMatcher.MovieEntry(
            needles: [try bed.needle("Avatar")], expectedYear: 2009, aliasYearFallback: nil
        )
        let truncated = try await matcher.resolveMovie(entry: entry, sourceID: sourceID, scanCap: 10)

        #expect(truncated == .miss)
    }

    // MARK: - Serien

    @Test func xtreamSerieOhneJahrTrifftExakt() async throws {
        let container = try bed.makeContainer()
        let sourceID = UUID()
        try bed.insertSource(container, id: sourceID, kind: .xtream)
        try bed.insertChannel(container, streamID: "s1", name: "Avatar", kind: .series, sourceID: sourceID)
        try bed.insertChannel(
            container, streamID: "s2", name: "Avatar: The Last Airbender", kind: .series, sourceID: sourceID
        )

        let matcher = TrendingCatalogMatcher.make(modelContainer: container)
        let entry = TrendingCatalogMatcher.SeriesEntry(needles: [try bed.needle("Avatar")])
        let result = try await matcher.resolveSeries(entry: entry, sourceID: sourceID)

        guard case let .xtreamSeries(snapshots) = result else {
            Issue.record("Erwartete .xtreamSeries, bekam \(result)")
            return
        }
        #expect(snapshots.map(\.streamID) == ["s1"])
    }

    @Test func m3uSerieAusDemVerzeichnisTrifftExakt() async throws {
        let container = try bed.makeContainer()
        let sourceID = UUID()
        try bed.insertSource(container, id: sourceID, kind: .m3uURL)
        try bed.insertSeries(container, seriesKey: "avatar-key", title: "Avatar", sourceID: sourceID)
        try bed.insertSeries(
            container, seriesKey: "airbender-key", title: "Avatar: The Last Airbender", sourceID: sourceID
        )

        let matcher = TrendingCatalogMatcher.make(modelContainer: container)
        let entry = TrendingCatalogMatcher.SeriesEntry(needles: [try bed.needle("Avatar")])
        let result = try await matcher.resolveSeries(entry: entry, sourceID: sourceID)

        guard case let .m3uSeries(snapshots) = result else {
            Issue.record("Erwartete .m3uSeries, bekam \(result)")
            return
        }
        #expect(snapshots.map(\.seriesKey) == ["avatar-key"])
    }
}

/// B-780/B-782 — Der Stapel-Abgleich (ein Scan je Aufruf) und die Generation, gegen die gelesen
/// wird. Eigene Suite, damit die Suite oben unter dem Datei-Gate bleibt.
@Suite("TrendingCatalogMatcher · Stapel und Generation")
@MainActor
struct TrendingCatalogMatcherBatchTests {
    private let bed = MatcherBed()

    // MARK: - Stapel-Abgleich

    /// Ein Stapel von N Trend-Filmen derselben Quelle löst genau EINEN Tabellen-Scan aus (Plan,
    /// Befund B) — nicht mehr über einen dauerhaften Roh-Zeilen-Speicher,
    /// sondern weil `resolveMovies(entries:)` den gesamten Stapel in einem Aufruf abarbeitet.
    @Test func einStapelVonEintraegenLoestGenauEinenScanAus() async throws {
        let container = try bed.makeContainer()
        let sourceID = UUID()
        try bed.insertChannel(container, streamID: "v1", name: "Avatar (2009)", kind: .vod, sourceID: sourceID)
        try bed.insertChannel(container, streamID: "v2", name: "Titanic (1997)", kind: .vod, sourceID: sourceID)

        let matcher = TrendingCatalogMatcher.make(modelContainer: container)
        let avatarEntry = TrendingCatalogMatcher.MovieEntry(
            needles: [try bed.needle("Avatar")], expectedYear: 2009, aliasYearFallback: nil
        )
        let titanicEntry = TrendingCatalogMatcher.MovieEntry(
            needles: [try bed.needle("Titanic")], expectedYear: 1997, aliasYearFallback: nil
        )

        _ = try await matcher.resolveMovies(entries: [avatarEntry, titanicEntry], sourceID: sourceID)

        #expect(await matcher.scanCountForTesting == 1)
    }

    /// EIN Aufruf mit einem Stapel von drei Filmen liefert je Eintrag das richtige Ergebnis in
    /// Aufruf-Reihenfolge: Treffer, Mehrfachtreffer (zwei Fassungen) und eine Lücke — genau der
    /// Fall, den der Stapel-Umbau beim ersten Aufruf schon richtig treffen muss.
    @Test func stapelMitMehrerenEintraegenLiefertJeEintragDasRichtigeErgebnis() async throws {
        let container = try bed.makeContainer()
        let sourceID = UUID()
        try bed.insertChannel(container, streamID: "v1", name: "Avatar (2009)", kind: .vod, sourceID: sourceID)
        try bed.insertChannel(container, streamID: "v2", name: "Titanic (1997) 4K", kind: .vod, sourceID: sourceID)
        try bed.insertChannel(container, streamID: "v3", name: "Titanic (1997) FHD", kind: .vod, sourceID: sourceID)

        let matcher = TrendingCatalogMatcher.make(modelContainer: container)
        let avatarEntry = TrendingCatalogMatcher.MovieEntry(
            needles: [try bed.needle("Avatar")], expectedYear: 2009, aliasYearFallback: nil
        )
        let titanicEntry = TrendingCatalogMatcher.MovieEntry(
            needles: [try bed.needle("Titanic")], expectedYear: 1997, aliasYearFallback: nil
        )
        let missingEntry = TrendingCatalogMatcher.MovieEntry(
            needles: [try bed.needle("Unbekannter Film")], expectedYear: 2020, aliasYearFallback: nil
        )

        let results = try await matcher.resolveMovies(
            entries: [avatarEntry, titanicEntry, missingEntry], sourceID: sourceID
        )

        #expect(results.count == 3)
        guard case let .movie(avatarSnapshots) = results[0] else {
            Issue.record("Erwartete .movie für Avatar, bekam \(results[0])")
            return
        }
        #expect(avatarSnapshots.map(\.streamID) == ["v1"])

        guard case let .movie(titanicSnapshots) = results[1] else {
            Issue.record("Erwartete .movie für Titanic, bekam \(results[1])")
            return
        }
        #expect(Set(titanicSnapshots.map(\.streamID)) == ["v2", "v3"])

        #expect(results[2] == .miss)
        #expect(await matcher.scanCountForTesting == 1)
    }

    // MARK: - Generation

    /// **Scan, Abgleich und Materialisierung lesen DIESELBE Generation** (B-782).
    /// Dieselbe Stream-Identität liegt in zwei Generationen; zurückkommen muss die Zeile
    /// der sichtbaren. Vor dem Umbau lagen Scan und Materialisierung in zwei getrennten Klammern —
    /// die Reihenfolge stammte dann aus dem einen, der Inhalt aus dem anderen Bestand.
    @Test func trefferKommenAusDerGescanntenGeneration() async throws {
        let container = try bed.makeContainer()
        let sourceID = UUID()
        let sichtbar = UUID()
        try bed.insertSource(container, id: sourceID, kind: .xtream)
        try bed.insertChannel(
            container, streamID: "v1", name: "Avatar (2009) ALT", kind: .vod, sourceID: sourceID,
            generation: UUID()
        )
        try bed.insertChannel(
            container, streamID: "v1", name: "Avatar (2009) SICHTBAR", kind: .vod,
            sourceID: sourceID, generation: sichtbar
        )
        let context = container.mainContext
        let meta = CachedSourceMeta(sourceID: sourceID, lastRefreshedAt: .now)
        meta.setActiveChannelGeneration(sichtbar, for: .vod)
        context.insert(meta)
        try context.save()

        let matcher = TrendingCatalogMatcher.make(modelContainer: container)
        let entry = TrendingCatalogMatcher.MovieEntry(
            needles: [try bed.needle("Avatar")], expectedYear: 2009, aliasYearFallback: nil
        )
        let result = try await matcher.resolveMovie(entry: entry, sourceID: sourceID)

        guard case let .movie(snapshots) = result else {
            Issue.record("Erwartete .movie, bekam \(result)")
            return
        }
        #expect(snapshots.map(\.name) == ["Avatar (2009) SICHTBAR"])
        #expect(await matcher.scanCountForTesting == 1)
    }
}
