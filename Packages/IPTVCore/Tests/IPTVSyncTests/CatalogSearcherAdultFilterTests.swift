import Foundation
import SwiftData
import Testing
import IPTVModels
@testable import IPTVSync

/// B-838: Suchfilter „Erwachseneninhalte ausblenden". Gefiltert wird je Kategorie (Quelle × Art ×
/// Gruppentitel) über die Gruppenzeilen — kein Kennzeichen pro Titel. Der Filter wirkt nur in der
/// Suche und nur, wenn `excludesAdultGroups` gesetzt ist.
@MainActor
struct CatalogSearcherAdultFilterTests {
    private func makeContainer() throws -> ModelContainer {
        try ModelContainerFactory.makeInMemoryContainer()
    }

    private func insertChannel(
        _ container: ModelContainer, name: String, kind: ChannelKind, sourceID: UUID, group: String?
    ) {
        container.mainContext.insert(CachedChannel(
            streamID: name, name: name, groupTitle: group, kind: kind, sourceID: sourceID
        ))
    }

    private func insertGroup(
        _ container: ModelContainer, sourceID: UUID, kind: ChannelKind, title: String?,
        count: Int = 10, adult: Int = 0
    ) {
        container.mainContext.insert(CachedChannelGroup(
            sourceID: sourceID, kind: kind, groupTitle: title, channelCount: count, adultChannelCount: adult
        ))
    }

    private func insertSeries(_ container: ModelContainer, title: String, sourceID: UUID, group: String?) {
        container.mainContext.insert(CachedSeries(
            sourceID: sourceID, groupTitle: group, seriesKey: title.lowercased(),
            displayTitle: title, logoURL: nil, episodeCount: 3
        ))
    }

    private func favorite(_ container: ModelContainer, streamID: String, kind: ChannelKind, sourceID: UUID) {
        container.mainContext.insert(FavoriteChannel(channelStreamID: streamID, sourceID: sourceID, kind: kind))
    }

    private func search(
        _ container: ModelContainer, sources: [UUID], m3u: [UUID] = [], query: String = "treffer",
        excludesAdult: Bool
    ) async throws -> SearchResults {
        try container.mainContext.save()
        return try await CatalogSearcher.make(modelContainer: container).search(
            query: query, visibleSourceIDs: sources, m3uSourceIDs: m3u, limitPerKind: 30,
            excludesAdultGroups: excludesAdult
        )
    }

    // MARK: - Erkennung

    @Test func anbieterMehrheitUndNameFallenHeraus() async throws {
        let container = try makeContainer()
        let source = UUID()
        insertChannel(container, name: "Treffer Mehrheit", kind: .vod, sourceID: source, group: "Spezial")
        insertChannel(container, name: "Treffer Name", kind: .vod, sourceID: source, group: "XXX Movies")
        insertChannel(container, name: "Treffer Normal", kind: .vod, sourceID: source, group: "Kino")
        insertGroup(container, sourceID: source, kind: .vod, title: "Spezial", count: 10, adult: 8)
        insertGroup(container, sourceID: source, kind: .vod, title: "XXX Movies", count: 10, adult: 0)
        insertGroup(container, sourceID: source, kind: .vod, title: "Kino", count: 10, adult: 0)

        let filtered = try await search(container, sources: [source], excludesAdult: true)
        #expect(filtered.movies.map(\.name) == ["Treffer Normal"])

        let unfiltered = try await search(container, sources: [source], excludesAdult: false)
        #expect(Set(unfiltered.movies.map(\.name)) == ["Treffer Mehrheit", "Treffer Name", "Treffer Normal"])
    }

    @Test func minderheitImAnbieterKennzeichenBlendetNichtAus() async throws {
        let container = try makeContainer()
        let source = UUID()
        insertChannel(container, name: "Treffer Kino", kind: .vod, sourceID: source, group: "Kino")
        insertGroup(container, sourceID: source, kind: .vod, title: "Kino", count: 10, adult: 5)

        let results = try await search(container, sources: [source], excludesAdult: true)

        #expect(results.movies.map(\.name) == ["Treffer Kino"], "Genau die Hälfte ist keine Mehrheit")
    }

    @Test func liveUndXtreamSerienwerdenGefiltert() async throws {
        let container = try makeContainer()
        let source = UUID()
        insertChannel(container, name: "Treffer Live Adult", kind: .live, sourceID: source, group: "Adult Only")
        insertChannel(container, name: "Treffer Live Sport", kind: .live, sourceID: source, group: "Sport")
        insertChannel(container, name: "Treffer Serie Erotik", kind: .series, sourceID: source, group: "Erotik Serien")
        insertChannel(container, name: "Treffer Serie Krimi", kind: .series, sourceID: source, group: "Krimi")
        insertGroup(container, sourceID: source, kind: .live, title: "Adult Only")
        insertGroup(container, sourceID: source, kind: .live, title: "Sport")
        insertGroup(container, sourceID: source, kind: .series, title: "Erotik Serien")
        insertGroup(container, sourceID: source, kind: .series, title: "Krimi")

        let results = try await search(container, sources: [source], excludesAdult: true)

        #expect(results.live.map(\.name) == ["Treffer Live Sport"])
        #expect(results.series.map(\.name) == ["Treffer Serie Krimi"])
    }

    @Test func gruppenSucheNachErwachsenenBegriffLiefertNichts() async throws {
        let container = try makeContainer()
        let source = UUID()
        insertChannel(container, name: "Irgendein Titel", kind: .vod, sourceID: source, group: "XXX Movies")
        insertGroup(container, sourceID: source, kind: .vod, title: "XXX Movies")

        let filtered = try await search(container, sources: [source], query: "xxx", excludesAdult: true)
        #expect(filtered.isEmpty)

        let unfiltered = try await search(container, sources: [source], query: "xxx", excludesAdult: false)
        #expect(unfiltered.movies.count == 1)
    }

    // MARK: - Faltung des Gruppentitels

    @Test func schreibweiseUndLeerraumDesTitelsErkenntUndTrifftExakt() async throws {
        let container = try makeContainer()
        let source = UUID()
        // Klassifizierer faltet Groß-/Kleinschreibung und Leerraum; der Schlüssel bleibt der
        // Originaltitel und trifft damit genau die Zeilen dieser Kategorie.
        insertChannel(container, name: "Treffer Alt", kind: .vod, sourceID: source, group: "  pOrN  Hits ")
        insertGroup(container, sourceID: source, kind: .vod, title: "  pOrN  Hits ")

        let results = try await search(container, sources: [source], excludesAdult: true)

        #expect(results.movies.isEmpty)
    }

    @Test func leererGruppentitelFaltetAufNilWieBeimAusblenden() async throws {
        let container = try makeContainer()
        let source = UUID()
        // Die Gruppenzeile trägt `nil` (Mehrheit Erwachsen), die Kanalzeile den Alt-Wert "".
        insertChannel(container, name: "Treffer Leer", kind: .vod, sourceID: source, group: "")
        insertChannel(container, name: "Treffer Nil", kind: .vod, sourceID: source, group: nil)
        insertGroup(container, sourceID: source, kind: .vod, title: nil, count: 4, adult: 4)

        let filtered = try await search(container, sources: [source], excludesAdult: true)
        #expect(filtered.movies.isEmpty)

        let unfiltered = try await search(container, sources: [source], excludesAdult: false)
        #expect(unfiltered.movies.count == 2)
    }

    @Test func nameMitAehnlichemWortWirdNichtErkannt() async throws {
        let container = try makeContainer()
        let source = UUID()
        insertChannel(container, name: "Treffer Essex", kind: .vod, sourceID: source, group: "Essex Dokus")
        insertGroup(container, sourceID: source, kind: .vod, title: "Essex Dokus")

        let results = try await search(container, sources: [source], excludesAdult: true)

        #expect(results.movies.map(\.name) == ["Treffer Essex"])
    }

    // MARK: - Abgrenzung nach Quelle und Art

    @Test func nurDieQuelleMitErwachsenenKategorieIstBetroffen() async throws {
        let container = try makeContainer()
        let first = UUID()
        let second = UUID()
        insertChannel(container, name: "Treffer Eins", kind: .vod, sourceID: first, group: "Spezial")
        insertChannel(container, name: "Treffer Zwei", kind: .vod, sourceID: second, group: "Spezial")
        insertGroup(container, sourceID: first, kind: .vod, title: "Spezial", count: 10, adult: 9)
        insertGroup(container, sourceID: second, kind: .vod, title: "Spezial", count: 10, adult: 0)

        let results = try await search(container, sources: [first, second], excludesAdult: true)

        #expect(results.movies.map(\.name) == ["Treffer Zwei"])
    }

    @Test func artTrenntErwachsenenKategorien() async throws {
        let container = try makeContainer()
        let source = UUID()
        insertChannel(container, name: "Treffer Live", kind: .live, sourceID: source, group: "Adult Only")
        insertChannel(container, name: "Treffer Film", kind: .vod, sourceID: source, group: "Adult Only")
        insertGroup(container, sourceID: source, kind: .vod, title: "Adult Only")

        let results = try await search(container, sources: [source], excludesAdult: true)

        #expect(results.live.map(\.name) == ["Treffer Live"], "Die Live-Kategorie gleichen Namens ist nicht erkannt")
        #expect(results.movies.isEmpty)
    }

    @Test func unsichtbareQuellenFliessenNichtEin() async throws {
        let container = try makeContainer()
        let visible = UUID()
        let foreign = UUID()
        insertChannel(container, name: "Treffer Offen", kind: .vod, sourceID: visible, group: "Kino")
        insertGroup(container, sourceID: foreign, kind: .vod, title: "Kino", count: 10, adult: 10)

        let results = try await search(container, sources: [visible], excludesAdult: true)

        #expect(results.movies.map(\.name) == ["Treffer Offen"])
    }

    @Test func zusammenmitNutzerAusblendungBleibenBeideWirksam() async throws {
        let container = try makeContainer()
        let source = UUID()
        insertChannel(container, name: "Treffer Adult", kind: .vod, sourceID: source, group: "XXX")
        insertChannel(container, name: "Treffer Versteckt", kind: .vod, sourceID: source, group: "Weg")
        insertChannel(container, name: "Treffer Offen", kind: .vod, sourceID: source, group: "Da")
        insertGroup(container, sourceID: source, kind: .vod, title: "XXX")
        container.mainContext.insert(HiddenGroup(sourceID: source, kind: .vod, groupTitle: "Weg"))

        let results = try await search(container, sources: [source], excludesAdult: true)

        #expect(results.movies.map(\.name) == ["Treffer Offen"])
    }

    // MARK: - Favoriten

    @Test func favoritAusErwachsenenKategorieFaelltBeiAktivemFilterHeraus() async throws {
        let container = try makeContainer()
        let source = UUID()
        insertChannel(container, name: "Treffer Adult", kind: .vod, sourceID: source, group: "XXX Movies")
        insertChannel(container, name: "Treffer Normal", kind: .vod, sourceID: source, group: "Kino")
        insertGroup(container, sourceID: source, kind: .vod, title: "XXX Movies")
        favorite(container, streamID: "Treffer Adult", kind: .vod, sourceID: source)

        let filtered = try await search(container, sources: [source], excludesAdult: true)
        #expect(filtered.movies.map(\.name) == ["Treffer Normal"])
        #expect(filtered.favoriteChannelIDs.isEmpty)

        let unfiltered = try await search(container, sources: [source], excludesAdult: false)
        #expect(unfiltered.movies.first?.name == "Treffer Adult", "Ohne Filter bleibt der Favorit vorn")
        #expect(unfiltered.favoriteChannelIDs.count == 1)
    }

    // MARK: - M3U-Serienverzeichnis

    @Test func serienverzeichnisUndSerienfavoritWerdenGefiltert() async throws {
        let container = try makeContainer()
        let source = UUID()
        insertSeries(container, title: "Treffer Adult", sourceID: source, group: "Adults XXX")
        insertSeries(container, title: "Treffer Krimi", sourceID: source, group: "Krimi")
        insertGroup(container, sourceID: source, kind: .series, title: "Adults XXX")
        insertGroup(container, sourceID: source, kind: .series, title: "Krimi")
        container.mainContext.insert(FavoriteChannel(
            channelStreamID: "", sourceID: source, kind: .series,
            seriesKey: "treffer adult", seriesGroupTitle: "Adults XXX"
        ))

        let filtered = try await search(container, sources: [source], m3u: [source], excludesAdult: true)
        #expect(filtered.m3uSeries.map(\.displayTitle) == ["Treffer Krimi"])
        #expect(filtered.favoriteSeriesIDs.isEmpty)

        let unfiltered = try await search(container, sources: [source], m3u: [source], excludesAdult: false)
        #expect(unfiltered.m3uSeries.map(\.displayTitle) == ["Treffer Adult", "Treffer Krimi"])
        #expect(unfiltered.favoriteSeriesIDs.count == 1)
    }

    // MARK: - Generationen (B-612)

    @Test func nurGruppenzeilenDerSichtbarenGenerationZaehlen() async throws {
        let container = try makeContainer()
        let source = UUID()
        let alt = UUID()
        let aktiv = UUID()
        let meta = CachedSourceMeta(sourceID: source, lastRefreshedAt: Date())
        meta.setActiveChannelGeneration(aktiv, for: .vod)
        container.mainContext.insert(meta)
        for (title, generation) in [("Alt XXX", alt), ("Neu XXX", aktiv), ("Kino", aktiv)] {
            container.mainContext.insert(CachedChannelGroup(
                sourceID: source, kind: .vod, groupTitle: title, channelCount: 10,
                generation: generation, adultChannelCount: title == "Kino" ? 0 : 10
            ))
        }
        // Live hat keinen Marker: Zeilen einer Fremd-Generation sind dort unsichtbar.
        container.mainContext.insert(CachedChannelGroup(
            sourceID: source, kind: .live, groupTitle: "Adult Only", channelCount: 10, generation: alt
        ))
        try container.mainContext.save()

        let keys = try await CatalogSearcher.make(modelContainer: container)
            .adultGroupKeys(visibleSourceIDs: [source])

        #expect(keys == [HiddenGroupKey(sourceID: source, kind: .vod, groupTitle: "Neu XXX")])
    }

    // MARK: - Schalter

    @Test func schalterIstAbWerkAnUndHatStabilenSchluessel() {
        #expect(AdultSearchFilterSetting.defaultValue, "Ab Werk ausgeblendet")
        // Der Schlüssel steht auf den Geräten; eine Umbenennung setzt jeden Nutzer auf die Vorgabe zurück.
        #expect(AdultSearchFilterSetting.key == "searchExcludesAdultContent")
    }
}
