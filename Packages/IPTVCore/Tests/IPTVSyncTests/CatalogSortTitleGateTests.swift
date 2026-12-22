import Testing
import Foundation
import SwiftData
import IPTVModels
@testable import IPTVSync

/// B-724: Der Katalog sortiert nach dem **sichtbaren** Titel — aber erst, wenn der Import ihn
/// geschrieben hat.
///
/// Die beiden Zusagen, die hier hängen:
/// ① Ein Bestand ohne Stempel sortiert weiter nach dem Rohnamen. Täte er es nicht, ordnete eine
///    leere Spalte den Katalog **zufällig** — schlechter als der Zustand vor B-724.
/// ② Nach dem Import gilt der Kurztitel, und die Sprungleiste bekommt denselben Schlüssel.
@Suite struct CatalogSortTitleGateTests {

    @Test func ohneStempelSortiertDerRohnameUndDerSchluesselFolgtIhm() {
        #expect(
            ChannelCacheRepository.channelSortDescriptors(
                for: .nameAsc, sourceKind: .m3uURL, usesSortTitle: false
            ) == [SortDescriptor(\CachedChannel.name)]
        )
        #expect(
            ChannelCacheRepository.seriesSortDescriptors(for: .nameAsc, usesSortTitle: false)
                == [SortDescriptor(\CachedSeries.displayTitle)]
        )
    }

    @Test func mitStempelSortiertDerKurztitel() {
        #expect(
            ChannelCacheRepository.channelSortDescriptors(
                for: .nameAsc, sourceKind: .m3uURL, usesSortTitle: true
            ) == [SortDescriptor(\CachedChannel.sortTitle)]
        )
        #expect(
            ChannelCacheRepository.channelSortDescriptors(
                for: .nameDesc, sourceKind: .xtream, usesSortTitle: true
            ) == [SortDescriptor(\CachedChannel.sortTitle, order: .reverse)]
        )
        #expect(
            ChannelCacheRepository.seriesSortDescriptors(for: .nameAsc, usesSortTitle: true)
                == [SortDescriptor(\CachedSeries.sortTitle)]
        )
    }

    /// **Der Tie-Break der Positions- und Datumssortierung bleibt bewusst der Rohname.** Er ist
    /// dort nicht indexgedeckt und entscheidet nur bei exakter Gleichheit; ihn mitzudrehen wäre
    /// eine zweite Stelle, an der die Umschaltung stimmen müsste.
    @Test func derTieBreakDrehtNichtMit() {
        let mitStempel = ChannelCacheRepository.channelSortDescriptors(
            for: .recentlyAdded, sourceKind: .m3uURL, usesSortTitle: true
        )
        #expect(mitStempel.last == SortDescriptor(\CachedChannel.name))
    }

    /// **Die eigentliche Invariante.** Ein Sortiertitel entsteht nie leer: Auch eine Aufrufstelle,
    /// die ihn nicht kennt, erzeugt über den Vorgabewert mindestens den Rohnamen. Eine leere
    /// Sortierspalte könnte damit ausschließlich aus der Migration eines Altbestands stammen — und
    /// genau den hält der Stempel von der Sortierung fern.
    @Test func einSortiertitelIstNiemalsLeer() {
        let kanal = CachedChannel(streamID: "s", name: "DE|Breaking Bad", kind: .vod)
        #expect(kanal.sortTitle == "DE|Breaking Bad")
        let serie = CachedSeries(sourceID: UUID(), displayTitle: "DE|Tatort")
        #expect(serie.sortTitle == "DE|Tatort")
    }

    /// Live behält den Rohnamen — dieselbe Ausnahme wie in der Anzeige (B-716), und sie steht
    /// genau einmal im Code.
    @Test func liveBehaeltDenRohnamen() {
        #expect(TitleSanitizer.catalogTitle("DE|Das Erste", isLive: true) == "DE|Das Erste")
        #expect(TitleSanitizer.catalogTitle("DE|Breaking Bad", isLive: false) == "Breaking Bad")
    }

    /// Der Import schreibt den Sortiertitel, und der Umschwenk stempelt ihn — beides im selben
    /// Vorgang, damit kein Fenster entsteht, in dem sichtbare Zeilen eine leere Spalte tragen.
    @Test func importSchreibtSortiertitelUndStempelt() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repo = ChannelCacheRepository.make(modelContainer: container)
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)
        try await repo.replaceChannels(sourceID: sourceID, kind: .vod, [
            CachedChannelDTO(
                streamID: "m1", name: "DE|Breaking Bad", groupTitle: "Filme", kind: .vod
            )
        ])

        let context = ModelContext(container)
        let zeilen = try context.fetch(FetchDescriptor<CachedChannel>())
        #expect(zeilen.first?.sortTitle == "Breaking Bad")

        let stempel = try ChannelFetch.usesSortTitle(
            sourceID: sourceID, kind: .vod, in: context
        )
        #expect(stempel, "Der Umschwenk muss den Sortier-Stempel derselben Art mitsetzen")
        // Eine nicht importierte Art bleibt ungestempelt — sonst sortierte sie nach einer Spalte,
        // die für ihre Zeilen noch leer ist.
        #expect(try ChannelFetch.usesSortTitle(sourceID: sourceID, kind: .live, in: context) == false)
    }

    /// B-996: Eine neue Bereinigungsregel veraltet den Stempel von Film und Serie, nicht den von Live: Dort steht der
    /// Rohname, und an diesem Stempel hängt auch die Sortierung nach Sendernummern.
    @Test func eineNeueRegelVeraltetNurFilmUndSerie() throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let sourceID = UUID()
        let context = ModelContext(container)
        let meta = CachedSourceMeta(sourceID: sourceID, lastRefreshedAt: .now)
        let older = TitleSanitizer.displayTitleVersion - 1
        for kind in [ChannelKind.live, .vod, .series] { meta.setSortTitleVersion(older, for: kind) }
        meta.liveHasChannelNumbers = true
        context.insert(meta)
        try context.save()

        let live = try ChannelFetch.sortFlags(sourceID: sourceID, kind: .live, in: context)
        #expect(live.usesSortTitle && live.usesChannelNumbers)
        #expect(try !ChannelFetch.usesSortTitle(sourceID: sourceID, kind: .vod, in: context))
        #expect(try !ChannelFetch.usesSortTitle(sourceID: sourceID, kind: .series, in: context))

        meta.setSortTitleVersion(0, for: .live)
        try context.save()
        let unfilled = try ChannelFetch.sortFlags(sourceID: sourceID, kind: .live, in: context)
        #expect(!unfilled.usesSortTitle && !unfilled.usesChannelNumbers, "eine nie gefüllte Spalte ordnet nicht")
    }

    /// **Die gemeinsame Serien-Reihe ordnet nach dem Schlüssel, nicht nach der
    /// Anbieter-Schreibweise** (Fehlerklasse aus PR #213).
    ///
    /// `mergedSeriesKind` legt Kanal- und Verzeichnis-Treffer zusammen, ordnet sie und kappt sie
    /// gemeinsam. Ordnete es nach `name`/`displayTitle`, stünde `DE|Alpha` unter D und `ZZ|Beta`
    /// unter Z — die Reihe zeigte also eine andere Auswahl-Reihenfolge, als der Deckel getroffen
    /// hat. Der Fall ist so gewählt, dass Roh- und Kurztitel **entgegengesetzt** ordnen: nach dem
    /// Rohnamen käme DE vor ZZ, nach dem Kurztitel Alpha vor Beta — hier fällt beides zusammen,
    /// deshalb prüft der zweite Fall die Gegenrichtung.
    ///
    /// **Grenze dieses Tests:** Er deckt die Paket-Seite. Dass die Reihe in der Oberfläche
    /// (`SearchScreen+Results.seriesCards`) denselben Schlüssel liest, kann hier nicht geprüft
    /// werden — für das App-Ziel gibt es kein Testziel. Dort trägt `ResolvedSeriesHit` die Zusage.
    @Test func dieSerienReiheOrdnetNachDemSchluessel() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let searcher = CatalogSearcher.make(modelContainer: container)
        let sourceID = UUID()

        // Rohname und Kurztitel ordnen hier GEGENLÄUFIG: nach roh käme „AA|Zulu" zuerst,
        // nach dem sichtbaren Titel „Alpha".
        let kanal = CachedChannelSnapshot(
            streamID: "s1", name: "AA|Zulu", sortKey: "Zulu", kind: .series, sourceID: sourceID
        )
        let verzeichnis = CachedSeriesSnapshot(
            sourceID: sourceID, groupTitle: nil, seriesKey: "k1",
            displayTitle: "ZZ|Alpha", sortKey: "Alpha", logoURL: nil, episodeCount: 1
        )

        let (kanaele, verzeichnisse) = await searcher.mergedSeriesKind(
            [kanal], [verzeichnis], limit: 2
        )
        #expect(kanaele.count == 1 && verzeichnisse.count == 1)

        // Beim Deckel 1 gewinnt der, der nach dem SICHTBAREN Titel vorn steht — das Verzeichnis.
        let (nurKanal, nurVerzeichnis) = await searcher.mergedSeriesKind(
            [kanal], [verzeichnis], limit: 1
        )
        #expect(nurKanal.isEmpty, "Nach dem Rohnamen haette AA|Zulu gewonnen - genau der Fehler")
        #expect(nurVerzeichnis.map(\.sortKey) == ["Alpha"])
    }

    /// Ohne mitgegebenen Schlüssel gilt der Rohname — nie ein leerer Wert. Damit kann eine
    /// Aufrufstelle, die den Schlüssel nicht kennt, die Ordnung nicht auf „" zusammenfallen lassen.
    @Test func ohneSchluesselGiltDerRohname() {
        let kanal = CachedChannelSnapshot(
            streamID: "s", name: "DE|Alpha", kind: .series, sourceID: UUID()
        )
        #expect(kanal.sortKey == "DE|Alpha")
        let serie = CachedSeriesSnapshot(
            sourceID: UUID(), groupTitle: nil, seriesKey: "k",
            displayTitle: "ZZ|Beta", logoURL: nil, episodeCount: 1
        )
        #expect(serie.sortKey == "ZZ|Beta")
    }

    private func seedSource(sourceID: UUID, in container: ModelContainer) throws {
        let context = ModelContext(container)
        let source = Source(kind: .m3uURL, displayName: "Quelle")
        source.id = sourceID
        context.insert(source)
        try context.save()
    }
}
