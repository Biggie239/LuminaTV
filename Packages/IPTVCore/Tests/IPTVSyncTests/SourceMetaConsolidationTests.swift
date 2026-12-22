import Testing
import Foundation
import SwiftData
import IPTVModels
@testable import IPTVSync

/// Duplikat-Konsolidierung der Meta-Zeile — abgetrennt von `SourceWriteGateCoverageTests`, als der
/// vierte Fall die Zeilengrenze der Datei riss.
///
/// **Die Trennung folgt einer inhaltlichen Naht:** Jene Suite belegt, dass Schreibwege am Tor
/// WARTEN. Diese hier belegt, was ein Schreibvorgang tut, wenn er drin ist und **schon vorhandene**
/// Duplikate vorfindet. Eine Sperre verhindert neue Duplikate; sie heilt keine alten.
///
/// **Warum das Thema so viel Aufmerksamkeit bekommt:** Die Meta-Zeile ist das Zuhause aller
/// Sichtbarkeits-Marker. Verliert eine Konsolidierung einen davon, sieht die nächste Lesung `nil` —
/// und das bedeutet „noch nie umgeschaltet". Ein vollständig importierter Bestand wäre damit
/// unsichtbar, obwohl jede Zeile im Store steht.
@Suite struct SourceMetaConsolidationTests {
    private func makeCache() throws -> (ChannelCacheRepository, ModelContainer) {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        return (ChannelCacheRepository.make(modelContainer: container), container)
    }

    /// Der schwere Teil: Duplikate, die schon **im Feld liegen**, heilt eine
    /// Sperre nicht. Genau sie erzeugen den bösen Fall — der Umschwenk pflegt die eine Zeile, die
    /// Lesung nimmt die andere und zeigt dauerhaft keinen Programmführer. Jeder getorte
    /// Schreibvorgang konsolidiert deshalb auf eine Zeile.
    ///
    /// **B-939:** Der EPG-Marker wird von der älteren Zeile gerettet — und zwar nicht erst durch die
    /// Zusammenführung: Der Leser wählt dieselbe Zeile (`SourceMetaSelection`), sieht also vor und
    /// nach der Zusammenführung dasselbe. (B-938 hatte den Marker bewusst NICHT übernommen, weil der
    /// Leser die jüngste Zeile nahm.) Siehe `SourceMetaProgrammeMarkerTests`.
    @Test func aWriteConsolidatesPreExistingDuplicateMetadataRows() async throws {
        let (cache, container) = try makeCache()
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)
        let marker = UUID()

        // Zwei Zeilen für dieselbe Quelle, wie sie ein früheres Rennen hinterlassen haben kann:
        // die JÜNGERE ohne Marker und eine ältere MIT Marker (sie gewinnt die Zeilenwahl).
        let seeding = ModelContext(container)
        seeding.insert(CachedSourceMeta(
            sourceID: sourceID, lastRefreshedAt: Date(timeIntervalSince1970: 2_000), activeProgrammeGeneration: nil
        ))
        seeding.insert(CachedSourceMeta(
            sourceID: sourceID, lastRefreshedAt: Date(timeIntervalSince1970: 1_000), activeProgrammeGeneration: marker
        ))
        try seeding.save()

        try await cache.markRefreshed(sourceID: sourceID, at: Date(timeIntervalSince1970: 3_000))

        let rows = try ModelContext(container).fetch(
            FetchDescriptor<CachedSourceMeta>(predicate: #Predicate { $0.sourceID == sourceID })
        )
        #expect(rows.count == 1, "auf genau eine Zeile konsolidiert")
        #expect(
            rows.first?.activeProgrammeGeneration == marker,
            "der Marker der gewählten Zeile wandert auf die Überlebende: Die Auswahl des Lesers bleibt"
        )
        #expect(rows.first?.lastRefreshedAt == Date(timeIntervalSince1970: 3_000))
    }

    /// Dieselbe Falle eine Etage tiefer: Die Konsolidierung rettete nur den
    /// EPG-Marker. Lägen die drei Katalog-Marker (B-612) auf einer Zeile, die gleich gelöscht wird,
    /// sähe die nächste Lesung `nil` — und das heißt „noch nie umgeschaltet". Ein gerade fertig
    /// importierter Katalog wäre damit **vollständig unsichtbar**, obwohl jede Zeile im Store steht.
    ///
    /// Die drei Marker liegen bewusst auf drei VERSCHIEDENEN Zeilen: So fällt auch eine Rettung
    /// durch, die nur die erste Zeile mit irgendeinem Marker nimmt.
    @Test func aWriteConsolidatesCatalogGenerationMarkers() async throws {
        let (cache, container) = try makeCache()
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)
        let live = UUID()
        let vod = UUID()
        let series = UUID()

        let seeding = ModelContext(container)
        // Die jüngste Zeile gewinnt die Zeilenwahl — und trägt keinen einzigen Katalog-Marker.
        seeding.insert(CachedSourceMeta(
            sourceID: sourceID, lastRefreshedAt: Date(timeIntervalSince1970: 3_000)
        ))
        for (offset, pair) in [(2_000, (ChannelKind.live, live)), (1_000, (.vod, vod)), (500, (.series, series))] {
            let row = CachedSourceMeta(
                sourceID: sourceID, lastRefreshedAt: Date(timeIntervalSince1970: TimeInterval(offset))
            )
            row.setActiveChannelGeneration(pair.1, for: pair.0)
            seeding.insert(row)
        }
        try seeding.save()

        try await cache.markRefreshed(sourceID: sourceID, at: Date(timeIntervalSince1970: 4_000))

        let rows = try ModelContext(container).fetch(
            FetchDescriptor<CachedSourceMeta>(predicate: #Predicate { $0.sourceID == sourceID })
        )
        #expect(rows.count == 1, "auf genau eine Zeile konsolidiert")
        #expect(rows.first?.activeChannelGeneration(for: .live) == live)
        #expect(rows.first?.activeChannelGeneration(for: .vod) == vod)
        #expect(rows.first?.activeChannelGeneration(for: .series) == series)
    }
}
