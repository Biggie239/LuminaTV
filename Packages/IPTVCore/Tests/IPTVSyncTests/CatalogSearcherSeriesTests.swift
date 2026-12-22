import Foundation
import SwiftData
import Testing
import IPTVModels
@testable import IPTVSync

/// B-585: M3U-Serien erscheinen in der Suche als Verzeichnis-Treffer statt als Einzelepisoden —
/// plus die zugehörigen Deckel- und Sichtbarkeitsregeln.
/// Aus `CatalogSearcherTests.swift` ausgelagert (dort riss der Struct-Body die SwiftLint-Grenze);
/// die Helfer sind bewusst eigenständig, damit beide Suiten unabhängig lesbar bleiben.
@MainActor
struct CatalogSearcherSeriesTests {
    private func makeContainer() throws -> ModelContainer {
        try ModelContainerFactory.makeInMemoryContainer()
    }

    /// `seriesKey` entscheidet, ob eine M3U-`.series`-Zeile vom Verzeichnis vertreten wird.
    private func insertChannel(
        _ container: ModelContainer, name: String, kind: ChannelKind,
        sourceID: UUID, group: String? = nil, seriesKey: String? = nil
    ) throws {
        let context = container.mainContext
        context.insert(CachedChannel(
            streamID: UUID().uuidString, name: name, groupTitle: group,
            kind: kind, sourceID: sourceID, seriesKey: seriesKey
        ))
        try context.save()
    }

    @MainActor
    private func insertSeries(
        _ container: ModelContainer, title: String, sourceID: UUID,
        group: String? = nil, key: String? = nil, episodeCount: Int = 3
    ) throws {
        let context = container.mainContext
        context.insert(CachedSeries(
            sourceID: sourceID, groupTitle: group, seriesKey: key ?? title.lowercased(),
            displayTitle: title, logoURL: nil, episodeCount: episodeCount
        ))
        try context.save()
    }

    @Test func m3uSerienTreffenDasVerzeichnisStattDerEpisoden() async throws {
        let container = try makeContainer()
        let sourceID = UUID()
        // Drei Episoden derselben Serie plus der zugehörige Verzeichnis-Eintrag.
        try insertChannel(container, name: "4 Blocks S01 E01", kind: .series, sourceID: sourceID, seriesKey: "4 blocks")
        try insertChannel(container, name: "4 Blocks S01 E02", kind: .series, sourceID: sourceID, seriesKey: "4 blocks")
        try insertChannel(container, name: "4 Blocks S01 E03", kind: .series, sourceID: sourceID, seriesKey: "4 blocks")
        try insertSeries(container, title: "4 Blocks", sourceID: sourceID)

        let searcher = CatalogSearcher.make(modelContainer: container)
        let results = try await searcher.search(
            query: "blocks", visibleSourceIDs: [sourceID], m3uSourceIDs: [sourceID]
        )

        #expect(results.series.isEmpty, "Episoden dürfen nicht mehr einzeln erscheinen")
        #expect(results.m3uSeries.map(\.displayTitle) == ["4 Blocks"])
    }

    @Test func xtreamSerienBleibenKanalTreffer() async throws {
        let container = try makeContainer()
        let sourceID = UUID()
        try insertChannel(container, name: "4 Blocks", kind: .series, sourceID: sourceID)

        let searcher = CatalogSearcher.make(modelContainer: container)
        // Quelle NICHT als M3U markiert — bei Xtream ist die Zeile bereits die Serie.
        let results = try await searcher.search(query: "blocks", visibleSourceIDs: [sourceID])

        #expect(results.series.map(\.name) == ["4 Blocks"])
        #expect(results.m3uSeries.isEmpty)
    }

    @Test func gemischteQuellenTrennenIhreSerienWege() async throws {
        let container = try makeContainer()
        let m3uSourceID = UUID()
        let xtreamSourceID = UUID()
        try insertChannel(container, name: "Tatort S01 E01", kind: .series, sourceID: m3uSourceID, seriesKey: "tatort")
        try insertSeries(container, title: "Tatort", sourceID: m3uSourceID)
        try insertChannel(container, name: "Tatort", kind: .series, sourceID: xtreamSourceID)

        let searcher = CatalogSearcher.make(modelContainer: container)
        let results = try await searcher.search(
            query: "tatort",
            visibleSourceIDs: [m3uSourceID, xtreamSourceID],
            m3uSourceIDs: [m3uSourceID]
        )

        #expect(results.series.map(\.sourceID) == [xtreamSourceID])
        #expect(results.m3uSeries.map(\.sourceID) == [m3uSourceID])
    }

    @Test func serienVerzeichnisAchtetAufUnsichtbareQuellen() async throws {
        let container = try makeContainer()
        let hiddenSourceID = UUID()
        let visibleSourceID = UUID()
        try insertSeries(container, title: "Verborgene Serie", sourceID: hiddenSourceID)

        let searcher = CatalogSearcher.make(modelContainer: container)
        let results = try await searcher.search(
            query: "serie",
            visibleSourceIDs: [visibleSourceID],
            m3uSourceIDs: [hiddenSourceID, visibleSourceID]
        )

        #expect(results.m3uSeries.isEmpty)
    }

    /// Die Suche nach einem KATEGORIE-Namen ist bestehendes Verhalten und
    /// darf für M3U-Serien nicht verschwinden, nur weil die Episoden-Zeilen unterdrückt werden.
    @Test func serienVerzeichnisFindetAuchUeberDieGruppe() async throws {
        let container = try makeContainer()
        let sourceID = UUID()
        try insertSeries(container, title: "4 Blocks", sourceID: sourceID, group: "SERIE DE")

        let searcher = CatalogSearcher.make(modelContainer: container)
        // „serie" steckt NICHT im Serientitel, nur im Gruppentitel.
        let results = try await searcher.search(
            query: "serie de", visibleSourceIDs: [sourceID], m3uSourceIDs: [sourceID]
        )

        #expect(results.m3uSeries.map(\.displayTitle) == ["4 Blocks"])
    }

    /// Gruppierbare M3U-Episoden (mit `seriesKey`) kommen ausschließlich aus dem Verzeichnis.
    @Test func gruppierbareEpisodenErscheinenNichtEinzeln() async throws {
        let container = try makeContainer()
        let sourceID = UUID()
        for index in 0..<4 {
            try insertChannel(container, name: "Treffer live \(index)", kind: .live, sourceID: sourceID)
            try insertChannel(container, name: "Treffer film \(index)", kind: .vod, sourceID: sourceID)
            try insertChannel(
                container, name: "Treffer serie S01 E0\(index)", kind: .series,
                sourceID: sourceID, seriesKey: "treffer serie"
            )
        }

        let searcher = CatalogSearcher.make(modelContainer: container)
        let results = try await searcher.search(
            query: "treffer", visibleSourceIDs: [sourceID], m3uSourceIDs: [sourceID], limitPerKind: 2
        )

        #expect(results.live.count == 2)
        #expect(results.movies.count == 2)
        #expect(results.series.isEmpty)
    }

    /// Eine M3U-`.series`-Zeile OHNE `seriesKey` steht in
    /// keinem Verzeichnis — sie darf deshalb NICHT unterdrückt werden, sonst verschwindet ein bis
    /// dahin auffindbarer, direkt abspielbarer Eintrag ersatzlos (Klasse B-410 Teil 2).
    @Test func nichtGruppierbareEpisodeBleibtAuffindbar() async throws {
        let container = try makeContainer()
        let sourceID = UUID()
        try insertChannel(
            container, name: "Waisen-Episode", kind: .series, sourceID: sourceID, seriesKey: nil
        )

        let searcher = CatalogSearcher.make(modelContainer: container)
        let results = try await searcher.search(
            query: "waisen", visibleSourceIDs: [sourceID], m3uSourceIDs: [sourceID]
        )

        #expect(results.series.map(\.name) == ["Waisen-Episode"])
        #expect(results.m3uSeries.isEmpty)
    }

    /// Gegenprobe: Ist eine Xtream-Quelle mit sichtbar, MUSS der Serien-Eimer weiterhin gefüllt
    /// werden — der Früh-Ausstieg darf ihn nicht vorzeitig für erledigt erklären.
    @Test func gemischteQuellenFuellenDenSerienEimerWeiterhin() async throws {
        let container = try makeContainer()
        let m3uSourceID = UUID()
        let xtreamSourceID = UUID()
        for index in 0..<4 {
            try insertChannel(container, name: "Treffer live \(index)", kind: .live, sourceID: m3uSourceID)
            try insertChannel(container, name: "Treffer film \(index)", kind: .vod, sourceID: m3uSourceID)
            try insertChannel(container, name: "Treffer serie \(index)", kind: .series, sourceID: xtreamSourceID)
        }

        let searcher = CatalogSearcher.make(modelContainer: container)
        let results = try await searcher.search(
            query: "treffer",
            visibleSourceIDs: [m3uSourceID, xtreamSourceID],
            m3uSourceIDs: [m3uSourceID],
            limitPerKind: 2
        )

        #expect(results.series.count == 2)
    }

    /// Der Produktentscheid nimmt das bewusst in Kauf: Episoden-spezifische Begriffe finden nichts
    /// mehr, weil nur noch Serientitel und Gruppe durchsucht werden.
    @Test func episodenSpezifischeBegriffeFindenNichtsMehr() async throws {
        let container = try makeContainer()
        let sourceID = UUID()
        try insertChannel(container, name: "4 Blocks S01 E05", kind: .series, sourceID: sourceID, seriesKey: "4 blocks")
        try insertSeries(container, title: "4 Blocks", sourceID: sourceID)

        let searcher = CatalogSearcher.make(modelContainer: container)
        let results = try await searcher.search(
            query: "E05", visibleSourceIDs: [sourceID], m3uSourceIDs: [sourceID]
        )

        #expect(results.isEmpty)
    }
}
