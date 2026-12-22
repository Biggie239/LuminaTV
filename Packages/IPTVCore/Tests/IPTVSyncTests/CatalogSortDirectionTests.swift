import Foundation
import SwiftData
import Testing
import IPTVModels
@testable import IPTVSync

/// **Was „Neueste zuerst" bedeutet — und dass es zwei Bedeutungen sind** (B-708).
///
/// Xtream liefert ein echtes Einstelldatum, eine M3U-Playlist nicht. Bis B-708 baute eine einzige
/// Funktion für beide dieselben Sortierschlüssel und ließ das leere Datumsfeld der M3U-Zeilen von
/// selbst durchfallen. Bequem — und die Falle des Umbaus: Die Richtung stand nur einmal da und
/// steuerte beide Bedeutungen zusammen. Wer die Playlist-Regel dreht, drehte damit unbemerkt auch
/// die Datumssortierung um.
///
/// Diese Suite hält beide Bedeutungen einzeln fest, damit die eine die andere nicht mehr mitnimmt.
@Suite struct CatalogSortDirectionTests {

    // MARK: - Die Richtung selbst

    /// **Die Kehrtwende.** Vorher begann „Neueste zuerst" beim LETZTEN Playlist-Eintrag. Beide
    /// Testquellen hängen neue Titel oben an; die Annahme war also für beide falsch herum.
    @Test func newestFirstStartsAtTheTopOfThePlaylist() {
        #expect(CatalogSortOrder.recentlyAdded.playlistPositionDirection == .firstEntryFirst)
        #expect(CatalogSortOrder.oldestAdded.playlistPositionDirection == .lastEntryFirst)
    }

    /// Die Datumsrichtung ist davon unberührt: neueste zuerst heißt absteigend.
    @Test func newestFirstReadsDatesDescending() {
        #expect(CatalogSortOrder.recentlyAdded.dateOrder == .reverse)
        #expect(CatalogSortOrder.oldestAdded.dateOrder == .forward)
    }

    /// Bei alphabetischer Sortierung ist weder Position noch Datum beteiligt.
    @Test func alphabeticalSortsUseNeitherDateNorPosition() {
        for sort in [CatalogSortOrder.nameAsc, .nameDesc] {
            #expect(sort.playlistPositionDirection == nil)
            #expect(sort.dateOrder == nil)
        }
    }

    // MARK: - Die Deskriptor-Form

    /// **Die Xtream-Regression.** Genau der Test, den dieser Umbau braucht: Die Datumssortierung
    /// muss unverändert bleiben — Datum zuerst, absteigend, und `importOrder` in DERSELBEN
    /// Richtung. Fielen die beiden auseinander, verlöre die Abfrage ihre Indexdeckung (B-640) und
    /// jede Seite erzwänge eine volle Gruppensortierung.
    @Test func xtreamKeepsTheDateDescriptors() {
        let neueste = ChannelCacheRepository.channelSortDescriptors(
            for: .recentlyAdded, sourceKind: .xtream, usesSortTitle: false
        )
        #expect(neueste == [
            SortDescriptor(\CachedChannel.providerAddedAt, order: .reverse),
            SortDescriptor(\CachedChannel.importOrder, order: .reverse),
            SortDescriptor(\CachedChannel.name)
        ])
        let aelteste = ChannelCacheRepository.channelSortDescriptors(
            for: .oldestAdded, sourceKind: .xtream, usesSortTitle: false
        )
        #expect(aelteste == [
            SortDescriptor(\CachedChannel.providerAddedAt, order: .forward),
            SortDescriptor(\CachedChannel.importOrder, order: .forward),
            SortDescriptor(\CachedChannel.name)
        ])
    }

    /// M3U sortiert nur nach der Playlist-Position. Das Datumsfeld ist dort ausnahmslos leer und
    /// trug nie etwas bei; es wegzulassen trifft den schmaleren B-439/B-659-Index.
    @Test func playlistSourcesSortByPositionOnly() {
        let neueste = ChannelCacheRepository.channelSortDescriptors(
            for: .recentlyAdded, sourceKind: .m3uURL, usesSortTitle: false
        )
        #expect(neueste == [
            SortDescriptor(\CachedChannel.importOrder, order: .forward),
            SortDescriptor(\CachedChannel.name)
        ])
        let aelteste = ChannelCacheRepository.channelSortDescriptors(
            for: .oldestAdded, sourceKind: .m3uURL, usesSortTitle: false
        )
        #expect(aelteste == [
            SortDescriptor(\CachedChannel.importOrder, order: .reverse),
            SortDescriptor(\CachedChannel.name)
        ])
    }

    /// **Serien: Stempel zuerst, Positions-Tiebreak gegenläufig zur Film-Regel** (B-726 + B-712).
    /// Gestempelte Neuzugänge beider Anbieter landen über `firstSeenAt`. Der ungestempelte
    /// Altbestand liest die Playlist vom Fuß — Testanbieter B und die B-712-Messung; Testanbieter A zahlt dort den
    /// Preis nur ohne Stempel.
    ///
    /// **Beide Schlüssel drehen gemeinsam** — dieselbe Deckungspflicht wie im Xtream-Zweig oben.
    @Test func seriesSortByTheirOwnStampAndThenByPosition() {
        #expect(ChannelCacheRepository.seriesSortDescriptors(for: .recentlyAdded, usesSortTitle: false) == [
            SortDescriptor(\CachedSeries.firstSeenAt, order: .reverse),
            SortDescriptor(\CachedSeries.importOrder, order: .reverse),
            SortDescriptor(\CachedSeries.displayTitle)
        ])
        #expect(ChannelCacheRepository.seriesSortDescriptors(for: .oldestAdded, usesSortTitle: false) == [
            SortDescriptor(\CachedSeries.firstSeenAt, order: .forward),
            SortDescriptor(\CachedSeries.importOrder, order: .forward),
            SortDescriptor(\CachedSeries.displayTitle)
        ])
    }

    // MARK: - Am echten Store

    /// **Der Beleg an Daten, nicht an Deskriptoren.** Eine M3U-Quelle mit drei Titeln in
    /// Playlist-Reihenfolge: „Neueste zuerst" muss den ERSTEN liefern.
    @Test func aPlaylistSourceShowsTheFirstEntryUnderNewestFirst() throws {
        let (context, sourceID) = try makeStore(kind: .m3uURL, dated: false)
        let neueste = try seite(context, sourceID: sourceID, sort: .recentlyAdded, kind: .m3uURL)
        #expect(neueste == ["Eintrag 0", "Eintrag 1", "Eintrag 2"])
        let aelteste = try seite(context, sourceID: sourceID, sort: .oldestAdded, kind: .m3uURL)
        #expect(aelteste == ["Eintrag 2", "Eintrag 1", "Eintrag 0"])
    }

    /// **Dieselbe Reihenfolge im Store, aber datiert und als Xtream-Quelle.** Hier zählt das
    /// Datum: Der zuletzt eingestellte Titel steht oben, obwohl er in der Import-Reihenfolge unten
    /// steht. Dieser Test fällt, sobald jemand die feste Playlist-Drehung auf den Xtream-Zweig legt.
    @Test func aDatedSourceStillSortsByDate() throws {
        let (context, sourceID) = try makeStore(kind: .xtream, dated: true)
        let neueste = try seite(context, sourceID: sourceID, sort: .recentlyAdded, kind: .xtream)
        #expect(neueste == ["Eintrag 2", "Eintrag 1", "Eintrag 0"])
        let aelteste = try seite(context, sourceID: sourceID, sort: .oldestAdded, kind: .xtream)
        #expect(aelteste == ["Eintrag 0", "Eintrag 1", "Eintrag 2"])
    }

    /// Der Quellentyp wird aus der `Source`-Zeile gelesen. Fehlt sie — die Quelle wurde gelöscht —,
    /// ist die Sortierform gegenstandslos; ein Fehler an dieser Stelle brächte einen regulären
    /// Lesepfad zum Absturz.
    @Test func aMissingSourceRowFallsBackInsteadOfThrowing() throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let context = ModelContext(container)
        #expect(try ChannelFetch.sourceKind(sourceID: UUID(), in: context) == .m3uURL)
    }

    /// Und die vorhandene Zeile wird auch wirklich gelesen.
    @Test func anExistingSourceRowReportsItsKind() throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let context = ModelContext(container)
        let quelle = Source(kind: .xtream, displayName: "Panel")
        context.insert(quelle)
        try context.save()
        #expect(try ChannelFetch.sourceKind(sourceID: quelle.id, in: context) == .xtream)
    }

    // MARK: - Aufbau

    /// Drei Titel in Playlist-Reihenfolge; `dated` vergibt aufsteigende Einstelldaten dazu.
    /// **Genau dieser Aufbau trennt die beiden Regeln:** Nach Datum ist der letzte Eintrag der
    /// neueste, nach Playlist-Position der erste. Beide Sortierungen liefern deshalb exakt
    /// umgekehrte Listen — ein Vergleich, aus dem etwas folgt.
    private func makeStore(kind: SourceKind, dated: Bool) throws -> (ModelContext, UUID) {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let context = ModelContext(container)
        let quelle = Source(kind: kind, displayName: "Testquelle")
        context.insert(quelle)
        let basis = Date(timeIntervalSince1970: 1_700_000_000)
        for index in 0..<3 {
            let zeile = CachedChannel(
                streamID: "s-\(index)",
                name: "Eintrag \(index)",
                groupTitle: "Filme",
                kind: .vod,
                sourceID: quelle.id
            )
            zeile.importOrder = index
            if dated {
                zeile.providerAddedAt = basis.addingTimeInterval(TimeInterval(index) * 86_400)
            }
            context.insert(zeile)
        }
        try context.save()
        return (context, quelle.id)
    }

    private func seite(
        _ context: ModelContext, sourceID: UUID, sort: CatalogSortOrder, kind: SourceKind,
        usesSortTitle: Bool = false
    ) throws -> [String] {
        let descriptor = ChannelFetch.groupPage(
            scope: ChannelFetch.Scope(sourceID: sourceID, kind: .vod, activeGeneration: nil),
            groupTitle: "Filme",
            page: ChannelFetch.Page(limit: 10, offset: 0), sort: sort,
            ordering: ChannelFetch.Ordering(sourceKind: kind, usesSortTitle: usesSortTitle, usesChannelNumbers: false)
        )
        return try context.fetch(descriptor).map(\CachedChannel.name)
    }
}
