import Foundation
import SwiftData
import Testing
import IPTVModels
@testable import IPTVSync

/// B-833: Favoriten zuerst und garantiert im Ergebnis — auch hinter dem Deckel. Hält die
/// Zusage fest: Favoriten vorn, der Rest in bisheriger Ordnung, der Deckel gilt INNERHALB
/// (alle passenden Favoriten + Nicht-Favoriten bis `limit` voll).
@MainActor
struct CatalogSearcherFavoritesTests {
    private func makeContainer() throws -> ModelContainer {
        try ModelContainerFactory.makeInMemoryContainer()
    }

    private func insertChannel(
        _ container: ModelContainer, name: String, kind: ChannelKind, sourceID: UUID,
        streamID: String? = nil, group: String? = nil, seriesKey: String? = nil
    ) throws {
        container.mainContext.insert(CachedChannel(
            streamID: streamID ?? name, name: name, groupTitle: group,
            kind: kind, sourceID: sourceID, seriesKey: seriesKey
        ))
        try container.mainContext.save()
    }

    private func insertSeries(
        _ container: ModelContainer, title: String, sourceID: UUID, group: String? = nil, key: String? = nil
    ) throws {
        container.mainContext.insert(CachedSeries(
            sourceID: sourceID, groupTitle: group, seriesKey: key ?? title.lowercased(),
            displayTitle: title, logoURL: nil, episodeCount: 3
        ))
        try container.mainContext.save()
    }

    private func favorite(
        _ container: ModelContainer, streamID: String, kind: ChannelKind, sourceID: UUID
    ) throws {
        container.mainContext.insert(FavoriteChannel(channelStreamID: streamID, sourceID: sourceID, kind: kind))
        try container.mainContext.save()
    }

    private func favoriteSeries(
        _ container: ModelContainer, key: String, group: String?, sourceID: UUID
    ) throws {
        container.mainContext.insert(FavoriteChannel(
            channelStreamID: "", sourceID: sourceID, kind: .series, seriesKey: key, seriesGroupTitle: group
        ))
        try container.mainContext.save()
    }

    private func search(
        _ container: ModelContainer, sources: [UUID], m3u: [UUID] = [], limit: Int, query: String = "treffer"
    ) async throws -> SearchResults {
        try await CatalogSearcher.make(modelContainer: container).search(
            query: query, visibleSourceIDs: sources, m3uSourceIDs: m3u, limitPerKind: limit
        )
    }

    private func fillLive(_ container: ModelContainer, count: Int, sourceID: UUID) throws {
        for index in 0..<count {
            try insertChannel(container, name: String(format: "Treffer %02d", index), kind: .live, sourceID: sourceID)
        }
    }

    @Test func favoritAusserhalbDesDeckelsStehtVorn() async throws {
        let container = try makeContainer()
        let source = UUID()
        try fillLive(container, count: 40, sourceID: source)
        try favorite(container, streamID: "Treffer 39", kind: .live, sourceID: source)

        let results = try await search(container, sources: [source], limit: 5)

        #expect(results.live.count == 5)
        #expect(results.live.first?.name == "Treffer 39")
        #expect(results.live.dropFirst().map(\.name) == ["Treffer 00", "Treffer 01", "Treffer 02", "Treffer 03"])
        #expect(results.favoriteChannelIDs == [results.live[0].id])
    }

    @Test func favoritenVornRestInBisherigerOrdnung() async throws {
        let container = try makeContainer()
        let source = UUID()
        for name in ["Treffer A", "Treffer B", "Treffer C", "Treffer D", "Treffer E"] {
            try insertChannel(container, name: name, kind: .live, sourceID: source)
        }
        try favorite(container, streamID: "Treffer E", kind: .live, sourceID: source)
        try favorite(container, streamID: "Treffer C", kind: .live, sourceID: source)

        let results = try await search(container, sources: [source], limit: 30)

        #expect(results.live.map(\.name) == ["Treffer C", "Treffer E", "Treffer A", "Treffer B", "Treffer D"])
    }

    @Test func deckelGiltInnerhalb() async throws {
        let container = try makeContainer()
        let source = UUID()
        try fillLive(container, count: 10, sourceID: source)
        try favorite(container, streamID: "Treffer 09", kind: .live, sourceID: source)

        let knapp = try await search(container, sources: [source], limit: 3)
        #expect(knapp.live.map(\.name) == ["Treffer 09", "Treffer 00", "Treffer 01"])

        for index in [5, 6, 7] {
            try favorite(container, streamID: String(format: "Treffer %02d", index), kind: .live, sourceID: source)
        }
        let ueberfuellt = try await search(container, sources: [source], limit: 2)
        #expect(ueberfuellt.live.count == 4, "Favoriten sind garantiert, Nicht-Favoriten bekommen nichts mehr")
        #expect(ueberfuellt.live.map(\.name) == ["Treffer 05", "Treffer 06", "Treffer 07", "Treffer 09"])
    }

    @Test func favoritInAusgeblendeterKategorieFehlt() async throws {
        let container = try makeContainer()
        let source = UUID()
        try insertChannel(container, name: "Treffer Versteckt", kind: .live, sourceID: source, group: "Weg")
        try insertChannel(container, name: "Treffer Offen", kind: .live, sourceID: source, group: "Da")
        container.mainContext.insert(HiddenGroup(sourceID: source, kind: .live, groupTitle: "Weg"))
        try favorite(container, streamID: "Treffer Versteckt", kind: .live, sourceID: source)
        try container.mainContext.save()

        let results = try await search(container, sources: [source], limit: 5)

        #expect(results.live.map(\.name) == ["Treffer Offen"])
        #expect(results.favoriteChannelIDs.isEmpty)
    }

    @Test func favoritUnsichtbarerQuelleFehlt() async throws {
        let container = try makeContainer()
        let visible = UUID()
        let foreign = UUID()
        try insertChannel(container, name: "Treffer Sichtbar", kind: .live, sourceID: visible)
        try insertChannel(container, name: "Treffer Fremd", kind: .live, sourceID: foreign)
        try favorite(container, streamID: "Treffer Fremd", kind: .live, sourceID: foreign)

        let results = try await search(container, sources: [visible], limit: 5)

        #expect(results.live.map(\.name) == ["Treffer Sichtbar"])
        #expect(results.favoriteChannelIDs.isEmpty)
    }

    @Test func favoritOhneSuchtreffer() async throws {
        let container = try makeContainer()
        let source = UUID()
        try insertChannel(container, name: "Treffer Eins", kind: .live, sourceID: source)
        try insertChannel(container, name: "Ganz anders", kind: .live, sourceID: source)
        try favorite(container, streamID: "Ganz anders", kind: .live, sourceID: source)

        let results = try await search(container, sources: [source], limit: 5)

        #expect(results.live.map(\.name) == ["Treffer Eins"])
    }

    @Test func gruppenTreffereinesFavoritenIstCaseInsensitiv() async throws {
        let container = try makeContainer()
        let source = UUID()
        for index in 0..<10 {
            try insertChannel(
                container, name: String(format: "Kanal %02d", index), kind: .live, sourceID: source, group: "Sport"
            )
        }
        try insertChannel(container, name: "Zzz Letzter", kind: .live, sourceID: source, group: "SPORT Extra")
        try favorite(container, streamID: "Zzz Letzter", kind: .live, sourceID: source)

        let results = try await search(container, sources: [source], limit: 3, query: "sport")

        #expect(results.live.first?.name == "Zzz Letzter")
        #expect(results.live.count == 3)
    }

    @Test func favoritImFensterErscheintNurEinmal() async throws {
        let container = try makeContainer()
        let source = UUID()
        try fillLive(container, count: 4, sourceID: source)
        try favorite(container, streamID: "Treffer 01", kind: .live, sourceID: source)

        let results = try await search(container, sources: [source], limit: 30)

        #expect(results.live.map(\.name) == ["Treffer 01", "Treffer 00", "Treffer 02", "Treffer 03"])
    }

    @Test func cloudKitDoubletteErscheintNurEinmal() async throws {
        let container = try makeContainer()
        let source = UUID()
        try fillLive(container, count: 4, sourceID: source)
        try favorite(container, streamID: "Treffer 03", kind: .live, sourceID: source)
        try favorite(container, streamID: "Treffer 03", kind: .live, sourceID: source)

        let results = try await search(container, sources: [source], limit: 2)

        #expect(results.live.map(\.name) == ["Treffer 03", "Treffer 00"])
        #expect(results.live.filter { $0.name == "Treffer 03" }.count == 1)
    }

    @Test func artTrenntFavoriten() async throws {
        let container = try makeContainer()
        let source = UUID()
        try insertChannel(container, name: "Treffer Live", kind: .live, sourceID: source, streamID: "42")
        try insertChannel(container, name: "Treffer Film", kind: .vod, sourceID: source, streamID: "42")
        try favorite(container, streamID: "42", kind: .vod, sourceID: source)

        let results = try await search(container, sources: [source], limit: 5)

        #expect(results.favoriteChannelIDs == [results.movies[0].id])
        #expect(!results.favoriteChannelIDs.contains(results.live[0].id))
    }

    @Test func m3uSerienfavoritAusserhalbDesDeckelsErscheint() async throws {
        let container = try makeContainer()
        let source = UUID()
        for index in 0..<10 {
            try insertSeries(container, title: String(format: "Treffer %02d", index), sourceID: source, group: "G")
        }
        try favoriteSeries(container, key: "treffer 09", group: "G", sourceID: source)

        let results = try await search(container, sources: [source], m3u: [source], limit: 3)

        #expect(results.m3uSeries.map(\.displayTitle) == ["Treffer 09", "Treffer 00", "Treffer 01"])
        #expect(results.favoriteSeriesIDs == [results.m3uSeries[0].id])
    }

    @Test func leergruppeFaltetAufBeidenSeiten() async throws {
        let container = try makeContainer()
        let source = UUID()
        try insertSeries(container, title: "Treffer Nil", sourceID: source, group: nil, key: "nil-serie")
        try insertSeries(container, title: "Treffer Leer", sourceID: source, group: "", key: "leer-serie")
        try favoriteSeries(container, key: "nil-serie", group: "", sourceID: source)
        try favoriteSeries(container, key: "leer-serie", group: nil, sourceID: source)

        let results = try await search(container, sources: [source], m3u: [source], limit: 5)

        #expect(results.m3uSeries.count == 2)
        #expect(results.favoriteSeriesIDs == Set(results.m3uSeries.map(\.id)))
    }

    @Test func andereGruppeZaehltNicht() async throws {
        let container = try makeContainer()
        let source = UUID()
        try insertSeries(container, title: "Treffer EN", sourceID: source, group: "EN", key: "show")
        try favoriteSeries(container, key: "show", group: "DE", sourceID: source)

        let results = try await search(container, sources: [source], m3u: [source], limit: 5)

        #expect(results.m3uSeries.count == 1)
        #expect(results.favoriteSeriesIDs.isEmpty)
    }

    @Test func episodenFavoritWirdNichtZurEinzelzeile() async throws {
        let container = try makeContainer()
        let source = UUID()
        try insertChannel(
            container, name: "Treffer S01E01", kind: .series, sourceID: source,
            streamID: "ep1", group: "G", seriesKey: "treffer"
        )
        try insertSeries(container, title: "Treffer", sourceID: source, group: "G", key: "treffer")
        // Alt-Form: Episoden-streamID MIT seriesKey — gehört zur Serien-Identität, nicht zum Kanal.
        container.mainContext.insert(FavoriteChannel(
            channelStreamID: "ep1", sourceID: source, kind: .series, seriesKey: "treffer", seriesGroupTitle: "G"
        ))
        try container.mainContext.save()

        let results = try await search(container, sources: [source], m3u: [source], limit: 5)

        #expect(results.series.isEmpty)
        #expect(results.m3uSeries.count == 1)
        #expect(results.favoriteChannelIDs.isEmpty)
        #expect(results.favoriteSeriesIDs == [results.m3uSeries[0].id])
    }

    @Test func xtreamSerienfavoritStehtVorn() async throws {
        let container = try makeContainer()
        let source = UUID()
        for index in 0..<8 {
            try insertChannel(container, name: String(format: "Treffer %02d", index), kind: .series, sourceID: source)
        }
        try favorite(container, streamID: "Treffer 07", kind: .series, sourceID: source)

        let results = try await search(container, sources: [source], limit: 3)

        #expect(results.series.map(\.name) == ["Treffer 07", "Treffer 00", "Treffer 01"])
        #expect(results.favoriteChannelIDs == [results.series[0].id])
    }

    @Test func gemeinsamerSerienDeckelBehaeltFavoritenBeiderStroeme() async throws {
        let container = try makeContainer()
        let source = UUID()
        for index in 0..<4 {
            try insertChannel(
                container, name: String(format: "Treffer A%02d", index), kind: .series, sourceID: source
            )
            try insertSeries(container, title: String(format: "Treffer B%02d", index), sourceID: source, group: "G")
        }
        try insertChannel(container, name: "Treffer Zzz Waise", kind: .series, sourceID: source)
        try insertSeries(container, title: "Treffer Zzz Serie", sourceID: source, group: "G")
        try favorite(container, streamID: "Treffer Zzz Waise", kind: .series, sourceID: source)
        try favoriteSeries(container, key: "treffer zzz serie", group: "G", sourceID: source)

        let results = try await search(container, sources: [source], m3u: [source], limit: 3)

        #expect(results.series.count + results.m3uSeries.count == 3)
        #expect(results.series.first?.name == "Treffer Zzz Waise")
        #expect(results.m3uSeries.first?.displayTitle == "Treffer Zzz Serie")
        #expect(results.favoriteChannelIDs == [results.series[0].id])
        #expect(results.favoriteSeriesIDs == [results.m3uSeries[0].id])
    }
}

// MARK: - Lesefehler

// Eigene Extension (SwiftLint `type_body_length`); `private`-Helfer bleiben dateiweit sichtbar.
extension CatalogSearcherFavoritesTests {

    private struct ReadFailure: Error {}

    /// Zählt die Abfragen und lässt genau die `failingCall`-te scheitern; die übrigen liefern keine
    /// Zeilen. Mehr braucht es nicht: Geprüft wird nur, dass der Fehler die Suche erreicht.
    private final class FailingFetch: @unchecked Sendable {
        private var calls = 0
        let failingCall: Int
        init(failingCall: Int) { self.failingCall = failingCall }
        func run(_ descriptor: FetchDescriptor<CachedChannel>) throws -> [CachedChannel] {
            calls += 1
            if calls == failingCall { throw ReadFailure() }
            return []
        }
    }

    private func searchWithFailingFavorites(
        _ container: ModelContainer, source: UUID, failing: FailingFetch
    ) async throws -> SearchResults {
        try await CatalogSearcher.make(modelContainer: container).search(
            query: "treffer", visibleSourceIDs: [source], limitPerKind: 5,
            rawScanCap: CatalogSearcher.defaultRawScanCap,
            favoriteChannelFetch: { try failing.run($0) }
        )
    }

    /// Ein gescheiterter Favoriten-Lookup darf nicht als „kein Favorit" gelten — sonst käme das
    /// gedeckelte Fenster ohne den garantierten Favoriten als vollständiges Ergebnis zurück.
    @Test func lesefehlerDerFavoritenWirftStattTeilergebnis() async throws {
        let container = try makeContainer()
        let source = UUID()
        try fillLive(container, count: 40, sourceID: source)
        try favorite(container, streamID: "Treffer 39", kind: .live, sourceID: source)

        await #expect(throws: ReadFailure.self) {
            _ = try await searchWithFailingFavorites(container, source: source, failing: FailingFetch(failingCall: 1))
        }
    }

    /// Mehr als ein Teilstück (500 Kennungen je Abfrage): Scheitert erst das zweite, gilt das
    /// Ergebnis ebenfalls nicht als vollständig.
    @Test func lesefehlerImSpaeterenTeilstueckWirftAuch() async throws {
        let container = try makeContainer()
        let source = UUID()
        try fillLive(container, count: 3, sourceID: source)
        for index in 0..<600 {
            container.mainContext.insert(FavoriteChannel(channelStreamID: "fav-\(index)", sourceID: source, kind: .live))
        }
        try container.mainContext.save()

        await #expect(throws: ReadFailure.self) {
            _ = try await searchWithFailingFavorites(container, source: source, failing: FailingFetch(failingCall: 2))
        }
    }
}
