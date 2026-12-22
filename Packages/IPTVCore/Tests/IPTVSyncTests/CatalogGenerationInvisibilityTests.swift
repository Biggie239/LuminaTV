import Testing
import Foundation
import SwiftData
import IPTVModels
@testable import IPTVSync

/// **Das Abnahme-Gate des Lesefundaments (B-612).** Während die je-Bauer-Suiten die Übersetzung
/// eines einzelnen Prädikats festnageln, prüft diese Datei die Zusage als Ganzes: Steht ein Marker,
/// ist eine fremde Generation über **keine** Leseschnittstelle mehr erreichbar.
///
/// **Warum das eine eigene Prüfung braucht und nicht aus den Einzeltests folgt:** Der Schaden
/// entsteht nicht daran, dass ein Filter falsch ist, sondern daran, dass an einer von vielen
/// Stellen gar keiner steht. Genau das sieht ein Test, der nur seinen eigenen Bauer kennt, nie.
/// Diese Datei wächst deshalb mit jeder umgestellten Schnittstelle mit — eine neue Leseschnittstelle
/// ohne Eintrag hier ist ein unvollständiger Umbau.
@Suite struct CatalogGenerationInvisibilityTests {
    private struct Fixture {
        let container: ModelContainer
        let sourceID: UUID
        let active: UUID
    }

    /// Ein Bestand aus zwei Generationen mit gesetztem Marker: Alles, was zur Alt-Generation
    /// gehört, ist ab jetzt unsichtbar, existiert aber weiter — Sichtbarkeit, nicht Existenz, ist
    /// die Zusage. Beide Zeilen tragen dieselbe `streamID`, weil genau das der Ernstfall ist:
    /// Ein Punkt-Lookup muss sich zwischen ihnen entscheiden können.
    private func makeSwitchedStore() throws -> Fixture {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let context = ModelContext(container)
        let sourceID = UUID()
        let active = UUID()
        for (suffix, generation) in [("alt", UUID?.none), ("neu", active)] {
            context.insert(CachedChannel(
                streamID: "s1", name: "Serie \(suffix)", groupTitle: "Drama", kind: .series,
                sourceID: sourceID, seriesKey: "tatort", generation: generation
            ))
            context.insert(CachedChannel(
                streamID: "v1", name: "Film \(suffix)", groupTitle: "Kino", kind: .vod,
                sourceID: sourceID, generation: generation
            ))
        }
        let meta = CachedSourceMeta(sourceID: sourceID, lastRefreshedAt: Date())
        meta.setActiveChannelGeneration(active, for: .series)
        meta.setActiveChannelGeneration(active, for: .vod)
        context.insert(meta)
        try context.save()
        return Fixture(container: container, sourceID: sourceID, active: active)
    }

    /// Der Batch-Lookup speist Favoriten, Weiterschauen und Zappen. Ohne Filter lieferte **eine**
    /// angefragte `streamID` zwei Zeilen — die Oberfläche zeigte denselben Film doppelt.
    @Test @MainActor func batchLookupSiehtNurDieAktiveGeneration() throws {
        let fixture = try makeSwitchedStore()
        let hits = CachedChannelLookup.withoutLock(
            in: fixture.container.mainContext, streamIDs: ["v1"],
            sourceID: fixture.sourceID, kind: .vod
        )
        #expect(hits.map(\.name) == ["Film neu"])
    }

    /// Auch der Rohmodus filtert. Er hebt allein die Kategorie-Ausblendung auf (Serien-Weiterschauen
    /// muss „ausgeblendet" von „nicht vorhanden" unterscheiden) — er ist keine Hintertür an der
    /// Generation vorbei.
    @Test @MainActor func batchLookupFiltertAuchImRohmodus() throws {
        let fixture = try makeSwitchedStore()
        let hits = CachedChannelLookup.withoutLock(
            in: fixture.container.mainContext, streamIDs: ["v1"],
            sourceID: fixture.sourceID, kind: .vod, includingSourceHidden: true
        )
        #expect(hits.map(\.name) == ["Film neu"])
    }

    /// Die Episodenliste einer Serie. Ohne Filter erschiene jede Folge doppelt — und da die Liste
    /// nach Staffel und Folge sortiert, stünden die Dubletten direkt untereinander.
    @Test func episodenlisteSiehtNurDieAktiveGeneration() async throws {
        let fixture = try makeSwitchedStore()
        let repo = ChannelCacheRepository.make(modelContainer: fixture.container)
        let episodes = try await repo.seriesEpisodes(
            sourceID: fixture.sourceID, seriesKey: "tatort", groupTitle: "Drama", seasonNumber: nil
        )
        #expect(episodes.map(\.name) == ["Serie neu"])
    }

    /// Die Zähler. Der Bestand hält vier Zeilen, sichtbar sind zwei — ein ungefilterter Zähler
    /// meldete während jedes Imports die doppelte Katalogmenge.
    @Test func zaehlerZaehlenNurDieAktiveGeneration() async throws {
        let fixture = try makeSwitchedStore()
        let repo = ChannelCacheRepository.make(modelContainer: fixture.container)
        #expect(try await repo.channelCount(sourceID: fixture.sourceID) == 2)
        #expect(try await repo.channelCount(sourceID: fixture.sourceID, kind: .vod) == 1)
        #expect(try await repo.channelCount(sourceID: fixture.sourceID, kind: .series) == 1)
        // Live hat in dieser Vorlage gar keine Zeilen — der quellenweite Zähler darf über eine
        // leere Art hinweg trotzdem korrekt summieren.
        #expect(try await repo.channelCount(sourceID: fixture.sourceID, kind: .live) == 0)
    }

    /// Der Snapshot-Zugang. Er ist ausdrücklich Prüf- und Werkzeugweg — gerade deshalb darf er
    /// keine Zeilen zeigen, die die Oberfläche nicht mehr kennt.
    @Test func snapshotZeigtNurDieAktiveGeneration() async throws {
        let fixture = try makeSwitchedStore()
        let repo = ChannelCacheRepository.make(modelContainer: fixture.container)
        let names = try await repo.channels(sourceID: fixture.sourceID).map(\.name)
        #expect(Set(names) == ["Film neu", "Serie neu"])
    }

    /// Die Kategorieliste. Ihr Zähler stammt aus einer vorberechneten Tabelle, nicht aus den
    /// Kanälen — ohne Filter zeigte sie also zwei Kategorien gleichen Namens nebeneinander,
    /// jede mit dem Zähler ihrer Generation.
    @Test func kategorielisteZeigtNurDieAktiveGeneration() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let context = ModelContext(container)
        let sourceID = UUID()
        let active = UUID()
        try seedSource(sourceID: sourceID, in: container)
        context.insert(CachedChannelGroup(
            sourceID: sourceID, kind: .live, groupTitle: "Sport", channelCount: 9
        ))
        context.insert(CachedChannelGroup(
            sourceID: sourceID, kind: .live, groupTitle: "Sport", channelCount: 4,
            generation: active
        ))
        let meta = CachedSourceMeta(sourceID: sourceID, lastRefreshedAt: Date())
        meta.setActiveChannelGeneration(active, for: .live)
        context.insert(meta)
        try context.save()

        let repo = ChannelCacheRepository.make(modelContainer: container)
        let summaries = try await repo.liveGroups(sourceIDs: [sourceID], locks: .off)
        #expect(summaries.count == 1)
        #expect(summaries.first?.channelCount == 4)
    }

    /// Zwei Generationen in der Serien-Tabelle mit gesetztem Marker — Grundlage für das Grid,
    /// die Suche und die Punktabfragen von Favoriten und Weiterschauen.
    private func makeSwitchedSeriesStore() throws -> Fixture {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let context = ModelContext(container)
        let sourceID = UUID()
        let active = UUID()
        try seedSource(sourceID: sourceID, in: container)
        for (suffix, generation) in [("alt", UUID?.none), ("neu", active)] {
            context.insert(CachedSeries(
                sourceID: sourceID, groupTitle: "Krimi", seriesKey: "tatort",
                displayTitle: "Tatort \(suffix)", episodeCount: suffix == "alt" ? 99 : 7,
                generation: generation
            ))
        }
        let meta = CachedSourceMeta(sourceID: sourceID, lastRefreshedAt: Date())
        meta.setActiveChannelGeneration(active, for: .series)
        context.insert(meta)
        try context.save()
        return Fixture(container: container, sourceID: sourceID, active: active)
    }

    /// Das Serien-Grid.
    @Test func serienGridZeigtNurDieAktiveGeneration() async throws {
        let fixture = try makeSwitchedSeriesStore()
        let repo = ChannelCacheRepository.make(modelContainer: fixture.container)
        let rows = try await repo.series(sourceID: fixture.sourceID, groupTitle: "Krimi", limit: 50)
        #expect(rows.map(\.displayTitle) == ["Tatort neu"])
    }

    /// Der Favoriten-Punktlookup. Beide Zeilen teilen sich Schlüssel UND Gruppe — nur die
    /// Generation trennt sie, und der Episodenzähler macht sichtbar, welche gewonnen hat.
    @Test func serienFavoritLoestAufDieAktiveGenerationAuf() async throws {
        let fixture = try makeSwitchedSeriesStore()
        let context = ModelContext(fixture.container)
        context.insert(FavoriteChannel(
            channelStreamID: "tatort", sourceID: fixture.sourceID, kind: .series,
            seriesKey: "tatort", seriesGroupTitle: "Krimi"
        ))
        try context.save()
        let repo = ChannelCacheRepository.make(modelContainer: fixture.container)
        let snapshots = try await repo.favoriteSeriesSnapshots(sourceIDs: [fixture.sourceID])
        #expect(snapshots.map(\.episodeCount) == [7])
    }

    /// Die Verzeichnis-Treffer der Suche.
    @Test func serienSucheZeigtNurDieAktiveGeneration() async throws {
        let fixture = try makeSwitchedSeriesStore()
        let searcher = CatalogSearcher.make(modelContainer: fixture.container)
        let results = try await searcher.search(
            query: "Tatort", visibleSourceIDs: [fixture.sourceID], m3uSourceIDs: [fixture.sourceID]
        )
        #expect(results.m3uSeries.map(\.displayTitle) == ["Tatort neu"])
    }
}
