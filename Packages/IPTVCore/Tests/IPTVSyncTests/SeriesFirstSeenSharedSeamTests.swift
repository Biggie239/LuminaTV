import Testing
import Foundation
import SwiftData
import IPTVModels
@testable import IPTVSync

/// **B-726 PR 3: Die gemeinsame `newBadgeDate`-Naht, belegt statt behauptet.**
///
/// Der Plan verlangt, dass Raster, Startseite, Suche und Favoriten denselben
/// `CachedSeries.firstSeenAt`-Wert lesen — kein Bildschirm baut einen eigenen Sonderweg
/// (Umsetzungsschritt 4). Bis PR 3 war das eine Zusage ohne Test. Jeder der vier Lesewege hier
/// benutzt eine eigene `FetchDescriptor`-Konstruktion (`SeriesFetch.groupPage`,
/// `SeriesFetch.searchCandidates`, `SeriesFetch.byIdentity`) — genau deshalb ist ein
/// Vier-Wege-Vergleich mehr als Dopplung: Er würde brechen, sobald einer der vier Wege den Wert
/// anders liest oder gar nicht mehr mitgibt.
///
/// **Die vierte Zeile, „Startseite", verdient eine Anmerkung:** `HomeScreen+Discover.swift` ruft
/// für M3U-Serien exakt dieselbe Funktion wie das Raster auf (`ChannelCacheRepository.series`),
/// nur mit `sort: .discoverRail`. Es gibt auf Paket-Ebene also keinen vierten Code-Pfad, der
/// getrennt geprüft werden könnte — der eigentliche Startseiten-spezifische Teil
/// (`HomeCardTarget.newBadgeDate`) lebt in `Apple/Shared` außerhalb dieses Pakets und delegiert
/// dort nur an `CachedSeriesSnapshot.newBadgeDate`, die auch `SeriesFirstSeenBadgeTests
/// .dieAbzeichenRegelLiegtAmSchnappschuss` bereits festnagelt. Was hier zusätzlich geprüft wird:
/// dass `CatalogSortOrder.discoverRail` tatsächlich dieselbe Datumsrichtung wie „Neueste zuerst"
/// im Raster trägt — bräche das auseinander, sähe die Startseite eine andere Reihenfolge als das
/// Raster, obwohl beide denselben Stempel lesen.
@Suite struct SeriesFirstSeenSharedSeamTests {

    // MARK: - Vier Lesewege, ein Wert

    @Test func rasterLiestDenselbenStempelWieDieDatenbank() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let cache = ChannelCacheRepository.make(modelContainer: container)
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)
        try await stampDark(via: cache, sourceID: sourceID)
        let wahrheit = try storedFirstSeenAt(sourceID: sourceID, seriesKey: "dark", in: container)
        #expect(wahrheit != nil, "Vorbedingung: der Vergleich muss einen echten Stempel gesetzt haben")

        let zeilen = try await cache.series(sourceID: sourceID, groupTitle: Self.gruppe, limit: 10)
        let dark = try #require(zeilen.first { $0.seriesKey == "dark" })
        #expect(dark.firstSeenAt == wahrheit)
        #expect(dark.newBadgeDate == wahrheit)
    }

    @Test func sucheLiestDenselbenStempelWieDieDatenbank() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let cache = ChannelCacheRepository.make(modelContainer: container)
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)
        try await stampDark(via: cache, sourceID: sourceID)
        let wahrheit = try storedFirstSeenAt(sourceID: sourceID, seriesKey: "dark", in: container)
        #expect(wahrheit != nil, "Vorbedingung: der Vergleich muss einen echten Stempel gesetzt haben")

        let searcher = CatalogSearcher.make(modelContainer: container)
        let treffer = try await searcher.search(
            query: "Dark", visibleSourceIDs: [sourceID], m3uSourceIDs: [sourceID]
        )
        let dark = try #require(treffer.m3uSeries.first { $0.seriesKey == "dark" })
        #expect(dark.firstSeenAt == wahrheit)
        #expect(dark.newBadgeDate == wahrheit)
    }

    @Test func favoritenLiestDenselbenStempelWieDieDatenbank() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let cache = ChannelCacheRepository.make(modelContainer: container)
        let favorites = FavoriteRepository.make(modelContainer: container)
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)
        try await stampDark(via: cache, sourceID: sourceID)
        let wahrheit = try storedFirstSeenAt(sourceID: sourceID, seriesKey: "dark", in: container)
        #expect(wahrheit != nil, "Vorbedingung: der Vergleich muss einen echten Stempel gesetzt haben")
        try await favorites.toggleSeries(sourceID: sourceID, groupTitle: Self.gruppe, seriesKey: "dark")

        let resolved = try await cache.favoriteSeriesSnapshots(sourceIDs: [sourceID])
        let dark = try #require(resolved.first { $0.seriesKey == "dark" })
        #expect(dark.firstSeenAt == wahrheit)
        #expect(dark.newBadgeDate == wahrheit)
    }

    /// Baut den Fall „Dark" als echten Neuzugang: Erstimport lernt nur den Ausgangsbestand
    /// (Produktregel 5, kein Stempel), der zweite Lauf derselben Playlist bringt „Dark" als
    /// wirklich neue Serie hinzu und stempelt sie (`SeriesFirstSeenStamping.stamp`, unbekannt →
    /// jetzt).
    private func stampDark(via cache: ChannelCacheRepository, sourceID: UUID) async throws {
        try await cache.replaceChannels(
            sourceID: sourceID,
            [makeEpisode("w1", name: "The Wire S01E01", seriesKey: "the wire", displayTitle: "The Wire")],
            playlistIdentity: Self.playlist
        )
        try await cache.replaceChannels(
            sourceID: sourceID,
            [makeEpisode("w1", name: "The Wire S01E01", seriesKey: "the wire", displayTitle: "The Wire"),
             makeEpisode("e1", name: "Dark S01E01", seriesKey: "dark", displayTitle: "Dark")],
            playlistIdentity: Self.playlist
        )
    }

    /// **Die Startseite hat auf Paket-Ebene keinen eigenen Code-Pfad** (Begründung am Typ-Kommentar)
    /// — geprüft wird deshalb, dass ihre Sortierwahl (`discoverRail`) dieselbe Datumsrichtung trägt
    /// wie „Neueste zuerst" im Raster. Bräche das, läse die Startseite denselben Stempel, zeigte
    /// aber eine andere Reihenfolge als das Raster.
    @Test func startseitenSortierungNutztDenselbenStempelWieDasRaster() async throws {
        #expect(CatalogSortOrder.discoverRail == .recentlyAdded)

        let container = try ModelContainerFactory.makeInMemoryContainer()
        let cache = ChannelCacheRepository.make(modelContainer: container)
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)

        try await cache.replaceChannels(
            sourceID: sourceID,
            [makeEpisode("a1", name: "Arcane S01E01", seriesKey: "arcane", displayTitle: "Arcane")],
            playlistIdentity: Self.playlist
        )
        // Zweiter Lauf: Big Mouth kommt neu hinzu — genau der Fall „Testanbieter B“ aus `SeriesFirstSeenSortTests`.
        try await cache.replaceChannels(
            sourceID: sourceID,
            [makeEpisode("a1", name: "Arcane S01E01", seriesKey: "arcane", displayTitle: "Arcane"),
             makeEpisode("b1", name: "Big Mouth S01E01", seriesKey: "bigmouth", displayTitle: "Big Mouth")],
            playlistIdentity: Self.playlist
        )

        let raster = try await cache.series(
            sourceID: sourceID, groupTitle: Self.gruppe, limit: 10, sort: .recentlyAdded
        )
        let startseite = try await cache.series(
            sourceID: sourceID, groupTitle: Self.gruppe, limit: 10, sort: .discoverRail
        )
        #expect(raster.map(\.seriesKey) == startseite.map(\.seriesKey))
        #expect(raster.map(\.firstSeenAt) == startseite.map(\.firstSeenAt))
        #expect(raster.first?.seriesKey == "bigmouth")
    }

    // MARK: - Die neue Bedeutung, durchgehend gezeigt

    /// **Der Kernfall des ganzen PRs:** Eine bekannte Serie bekommt (nach Ablauf der
    /// Erinnerungs-Anlaufzeit, B-726 PR 2) eine eindeutig neue Episode. Ihr Zeitpunkt rückt vor, sie steht bei
    /// „Neueste zuerst" über einer unveränderten, ansonsten frischeren Bestandsserie, und ihre
    /// Karte trägt das „NEU"-Abzeichen (`newBadgeDate`).
    @Test func bekannteSerieMitNeuerFolgeNachDerAnlaufzeitRuecktNachObenUndTraegtDasAbzeichen() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let cache = ChannelCacheRepository.make(modelContainer: container)
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)

        // Erstimport: zwei Bestandsserien, keine gestempelt.
        try await cache.replaceChannels(
            sourceID: sourceID,
            [makeEpisode("d1", name: "Dark S01E01", seriesKey: "dark", displayTitle: "Dark"),
             makeEpisode("w1", name: "The Wire S01E01", seriesKey: "the wire", displayTitle: "The Wire")],
            playlistIdentity: Self.playlist
        )
        #expect(try storedFirstSeenAt(sourceID: sourceID, seriesKey: "dark", in: container) == nil)
        try backdateEpisodeMemoryTracking(sourceID: sourceID, days: graceDaysElapsed, in: container)

        // Zweiter Lauf: „Dark" bekommt eine zweite, eindeutig neue Episode. „The Wire" bleibt
        // unverändert und darf trotzdem NICHT vorrücken.
        try await cache.replaceChannels(
            sourceID: sourceID,
            [makeEpisode("d1", name: "Dark S01E01", seriesKey: "dark", displayTitle: "Dark"),
             makeEpisode("d2", name: "Dark S01E02", seriesKey: "dark", displayTitle: "Dark"),
             makeEpisode("w1", name: "The Wire S01E01", seriesKey: "the wire", displayTitle: "The Wire")],
            playlistIdentity: Self.playlist
        )

        let darkStempel = try storedFirstSeenAt(sourceID: sourceID, seriesKey: "dark", in: container)
        #expect(darkStempel != nil, "die neue Folge muss den Zeitpunkt der Serie vorziehen")
        #expect(
            try storedFirstSeenAt(sourceID: sourceID, seriesKey: "the wire", in: container) == nil,
            "die unveränderte Serie bekommt keinen Stempel"
        )

        let neueste = try await cache.series(
            sourceID: sourceID, groupTitle: Self.gruppe, limit: 10, sort: .recentlyAdded
        )
        #expect(neueste.map(\.seriesKey) == ["dark", "the wire"])
        let dark = try #require(neueste.first { $0.seriesKey == "dark" })
        // Dasselbe Datum trägt auch das Abzeichen — dieselbe Naht wie in den Vier-Wege-Tests oben.
        // Die Abzeichen-ENTSCHEIDUNG selbst (`HeroNewBadgeDecision`, IPTVDesignSystem) ist dort
        // getestet; hier zählt nur, dass die Naht ein frisches, von `nil` verschiedenes Datum trägt.
        #expect(dark.newBadgeDate == darkStempel)
    }

    // MARK: - Hilfen (bewusst eigene Kopien: `private` bindet in Swift an die DATEI, nicht an den Typ)

    private static let gruppe = "Serien Top"
    private static let playlist = "abdruck-geteilte-naht"

    private func makeEpisode(
        _ streamID: String, name: String, seriesKey: String, displayTitle: String
    ) -> CachedChannelDTO {
        CachedChannelDTO(
            streamID: streamID, name: name, logoURL: "http://logo/\(streamID).png",
            groupTitle: Self.gruppe, kind: .series, normalizedStreamKey: "key-\(streamID)",
            seriesKey: seriesKey, seriesDisplayTitle: displayTitle
        )
    }

    private func storedFirstSeenAt(
        sourceID: UUID, seriesKey: String, in container: ModelContainer
    ) throws -> Date? {
        let rows = try ModelContext(container).fetch(FetchDescriptor<CachedSeries>(
            predicate: #Predicate<CachedSeries> { $0.sourceID == sourceID && $0.seriesKey == seriesKey }
        ))
        return rows.first?.firstSeenAt
    }

    private func backdateEpisodeMemoryTracking(
        sourceID: UUID, days: Int, in container: ModelContainer
    ) throws {
        let context = ModelContext(container)
        let descriptor = FetchDescriptor<CachedSourceMeta>(predicate: #Predicate { $0.sourceID == sourceID })
        guard let meta = try context.fetch(descriptor).first else {
            Issue.record("keine CachedSourceMeta-Zeile — Erstimport lief nicht durch")
            return
        }
        meta.episodeMemoryTrackedSinceDate = Date.now.addingTimeInterval(-Double(days) * 86_400)
        try context.save()
    }

    private var graceDaysElapsed: Int {
        Int(ChannelCacheRepository.episodeMemoryGracePeriod / 86_400) + 1
    }
}
