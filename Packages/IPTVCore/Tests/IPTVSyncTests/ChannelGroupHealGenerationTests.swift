import Testing
import Foundation
import SwiftData
import IPTVModels
@testable import IPTVSync

/// Die Selbstheilung des Gruppen-Verzeichnisses unter Generationen (B-612).
///
/// **Warum das die teuerste Falle dieses Umbaus ist:** Der Heal ist der einzige Pfad, der SCHREIBT
/// und dessen Ergebnis anschließend über denselben Filter wieder gelesen wird. Stempelte er seine
/// Zeilen nicht, wären sie für den Lesepfad unsichtbar — die Quelle bliebe dauerhaft „unversorgt",
/// der Heal liefe bei **jedem** Listenbesuch erneut über den gesamten Kanalbestand, und mit jedem
/// Lauf wüchse ein Haufen unsichtbarer Zeilen. Das fiele nicht als Fehler auf, sondern als eine
/// App, die mit der Zeit immer langsamer wird.
@Suite struct ChannelGroupHealGenerationTests {
    private struct Fixture {
        let container: ModelContainer
        let sourceID: UUID
        let active: UUID
    }

    /// Kanäle in zwei Generationen bei gesetztem Marker — der Zustand nach einem abgebrochenen
    /// Staging-Lauf. Bewusst OHNE laufenden Import: Genau dann greift das Token-Tor nicht, und
    /// allein der Generationsfilter trennt die Bestände.
    private func makeStore() throws -> Fixture {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let context = ModelContext(container)
        let sourceID = UUID()
        let active = UUID()
        try seedSource(sourceID: sourceID, in: container)
        for index in 0..<3 {
            context.insert(CachedChannel(
                streamID: "neu-\(index)", name: "Sichtbar \(index)", groupTitle: "Sport",
                kind: .live, sourceID: sourceID, generation: active
            ))
        }
        // Reste eines abgebrochenen Laufs: gleiche Gruppe, andere Generation.
        for index in 0..<5 {
            context.insert(CachedChannel(
                streamID: "rest-\(index)", name: "Waise \(index)", groupTitle: "Sport",
                kind: .live, sourceID: sourceID, generation: UUID()
            ))
        }
        let meta = CachedSourceMeta(sourceID: sourceID, lastRefreshedAt: Date())
        meta.setActiveChannelGeneration(active, for: .live)
        context.insert(meta)
        try context.save()
        return Fixture(container: container, sourceID: sourceID, active: active)
    }

    private func persistedGroups(_ fixture: Fixture) throws -> [CachedChannelGroup] {
        try ModelContext(fixture.container).fetch(FetchDescriptor<CachedChannelGroup>())
    }

    /// Der Zähler zählt nur den sichtbaren Bestand — drei, nicht acht.
    @Test func healZaehltNurDieAktiveGeneration() async throws {
        let fixture = try makeStore()
        let repo = ChannelCacheRepository.make(modelContainer: fixture.container)
        let summaries = try await repo.healForTest(sourceID: fixture.sourceID, kind: .live)
        #expect(summaries.count == 1)
        #expect(summaries.first?.channelCount == 3)
    }

    /// **Der eigentliche Fallenschutz:** Die geschriebene Zeile trägt den Stempel des gescannten
    /// Bestands. Ohne ihn fände der Lesepfad sie nie wieder.
    @Test func healStempeltSeineGeschriebenenZeilen() async throws {
        let fixture = try makeStore()
        let repo = ChannelCacheRepository.make(modelContainer: fixture.container)
        _ = try await repo.healForTest(sourceID: fixture.sourceID, kind: .live)
        let rows = try persistedGroups(fixture)
        #expect(rows.count == 1)
        #expect(rows.first?.generation == fixture.active)
    }

    /// Gegenprobe für den Altbestand: Ohne Marker bleibt der Stempel `nil` — der Heal verhält sich
    /// für jeden Nutzer, der noch nie einen Umschwenk erlebt hat, exakt wie vorher.
    @Test func healOhneMarkerBleibtUngestempelt() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let context = ModelContext(container)
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)
        context.insert(CachedChannel(
            streamID: "alt", name: "Altbestand", groupTitle: "Sport", kind: .live,
            sourceID: sourceID
        ))
        try context.save()
        let repo = ChannelCacheRepository.make(modelContainer: container)
        let summaries = try await repo.healForTest(sourceID: sourceID, kind: .live)
        #expect(summaries.first?.channelCount == 1)
        let rows = try ModelContext(container).fetch(FetchDescriptor<CachedChannelGroup>())
        #expect(rows.count == 1)
        #expect(rows.first?.generation == nil)
    }

    /// **Die Falle dahinter.** Der Heal läuft NICHT unter dem
    /// Schreibtor. Räumte er vor seinem eigenen Schreiben über alle Generationen, fräße er die
    /// Staging-Zeilen eines nebenher laufenden Imports mit — und nach dessen Umschwenk fehlten
    /// ausgerechnet die Kategorien der frisch importierten Generation. Das Token-Tor schützt davor
    /// nicht: Es prüft, ob ein Import den SCAN überlappt hat, nicht ob einer gerade nebenher
    /// schreibt.
    ///
    /// Der Test bildet genau das ab: Staging-Zeilen einer fremden Generation liegen im Store,
    /// während der Heal seinen eigenen Zeilensatz schreibt.
    @Test func healRaeumtNichtDasStagingEinesParallelenImports() async throws {
        let fixture = try makeStore()
        let fremdeGeneration = UUID()
        let staging = ModelContext(fixture.container)
        staging.insert(CachedChannelGroup(
            sourceID: fixture.sourceID, kind: .live, groupTitle: "Sport", channelCount: 42,
            generation: fremdeGeneration
        ))
        try staging.save()

        let repo = ChannelCacheRepository.make(modelContainer: fixture.container)
        _ = try await repo.healForTest(sourceID: fixture.sourceID, kind: .live)

        let rows = try persistedGroups(fixture)
        #expect(
            rows.contains { $0.generation == fremdeGeneration && $0.channelCount == 42 },
            "die Staging-Zeile des parallelen Imports muss den Heal überleben"
        )
        #expect(rows.contains { $0.generation == fixture.active }, "und der Heal schreibt seine eigene")
    }

    /// Die Serien-Neuableitung schreibt drei Sorten Zeilen: Kanal-Rückschreibungen, das
    /// Verzeichnis und die Serien-Kategoriezähler. Alle drei müssen denselben Stempel tragen —
    /// und hier wiegt ein fehlender Stempel schwerer als beim Gruppen-Heal: Der
    /// Ableitungs-Stempel, den der Lauf danach setzt, blockiert jede künftige Selbstheilung.
    /// Ein unsichtbares Verzeichnis wäre also nicht flüchtig, sondern dauerhaft.
    @Test func serienNeuableitungStempeltVerzeichnisUndZaehler() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let context = ModelContext(container)
        let sourceID = UUID()
        let active = UUID()
        try seedSource(sourceID: sourceID, in: container)
        for index in 1...2 {
            context.insert(CachedChannel(
                streamID: "e\(index)", name: "Tatort S01 E0\(index)", groupTitle: "Krimi",
                kind: .series, sourceID: sourceID, normalizedStreamKey: "tatort-e\(index)",
                generation: active
            ))
        }
        // Rest eines abgebrochenen Laufs — darf weder ins Verzeichnis noch in den Zähler.
        context.insert(CachedChannel(
            streamID: "rest", name: "Waise S01 E01", groupTitle: "Krimi", kind: .series,
            sourceID: sourceID, normalizedStreamKey: "waise-e1", generation: UUID()
        ))
        let meta = CachedSourceMeta(sourceID: sourceID, lastRefreshedAt: Date())
        meta.setActiveChannelGeneration(active, for: .series)
        context.insert(meta)
        try context.save()

        let repo = ChannelCacheRepository.make(modelContainer: container)
        try await repo.healSeriesDirectoryIfNeeded(sourceIDs: [sourceID])

        let readback = ModelContext(container)
        let series = try readback.fetch(FetchDescriptor<CachedSeries>())
        #expect(series.map(\.displayTitle) == ["Tatort"])
        #expect(series.first?.generation == active)
        let groups = try readback.fetch(FetchDescriptor<CachedChannelGroup>())
        #expect(groups.count == 1)
        #expect(groups.first?.channelCount == 1)
        #expect(groups.first?.generation == active)
    }
}
