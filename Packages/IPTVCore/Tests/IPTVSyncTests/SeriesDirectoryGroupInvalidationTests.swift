import Testing
import Foundation
import SwiftData
import IPTVModels
@testable import IPTVSync

/// B-609: Die Entwertung des Serien-Verzeichnisses muss die
/// `.series`-Gruppenzeilen mitnehmen — sonst tauscht der Fix die Geisterkarte nur gegen eine
/// Geister-KATEGORIE. Dazu die Deckelung des Gruppen-Heal-Scans, der durch diesen Fix vom
/// Legacy-Sonderfall zum regulaeren Erholungsweg wird.
///
/// Eigene Datei statt Anbau an `SeriesDirectoryImportWindowTests` (T-007-Muster): Die dortige
/// Suite lief sonst ueber die Laengengrenze.
@Suite struct SeriesDirectoryGroupInvalidationTests {
    private func episode(
        _ streamID: String, series: String, seriesKey: String, season: Int, number: Int
    ) -> CachedChannelDTO {
        CachedChannelDTO(
            streamID: streamID, name: "\(series) S0\(season)E0\(number)",
            logoURL: "http://logo/\(streamID).png",
            groupTitle: "Serien Top", kind: .series,
            normalizedStreamKey: "key-\(streamID)",
            seriesKey: seriesKey, seriesDisplayTitle: series,
            seasonNumber: season, episodeNumber: number
        )
    }

    /// **Unter dem Umschwenk neu bewiesen (B-612 PR 2).** Der Befund war:
    /// Eine Unterbrechung darf keine Geister-KATEGORIE hinterlassen — eine Kategorie mit altem
    /// Zaehler, die sich beim Oeffnen als leer erweist, und zwar dauerhaft, weil
    /// `groups(sourceIDs:kind:)` jede Quelle mit vorhandenen Zeilen fuer abgedeckt haelt.
    ///
    /// Frueher war die Antwort, die Kategoriezeilen vorab mit zu entwerten. Jetzt entsteht das
    /// Problem gar nicht: Kategorien und Kanaele tragen dieselbe Generation und werden gemeinsam
    /// sichtbar. Nach einem Abbruch passt der Zaehler deshalb weiterhin zum alten Bestand.
    @Test func abgebrochenerImportHinterlaesstKeineGeisterkategorie() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repo = ChannelCacheRepository.make(modelContainer: container)
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)
        try await repo.replaceChannels(sourceID: sourceID, [
            episode("a1", series: "Alte Serie", seriesKey: "alte serie", season: 1, number: 1),
            episode("a2", series: "Alte Serie", seriesKey: "alte serie", season: 1, number: 2)
        ])
        let before = try await repo.groups(sourceIDs: [sourceID], kind: .series, locks: .off)
        #expect(before.map(\.channelCount) == [1])

        struct Abbruch: Error {}
        await #expect(throws: Abbruch.self) {
            try await repo.swapForTest(sourceID: sourceID, scopedKind: nil) { generation, context in
                context.insert(CachedChannelGroup(
                    sourceID: sourceID, kind: .series, groupTitle: "Serien Top", channelCount: 99,
                    generation: generation
                ))
                try context.save()
                throw Abbruch()
            }
        }

        let after = try await repo.groups(sourceIDs: [sourceID], kind: .series, locks: .off)
        #expect(after.map(\.channelCount) == [1], "der Zaehler des alten Bestands bleibt gueltig")
    }

    /// **Absicherung gegen den naheliegenden Fehlfix.** Der `!order.isEmpty`-Guard in
    /// `healSeriesIfNeeded` sieht wie die einfachere Stelle aus, ist aber tragend: Der
    /// Rederive-Scan filtert auf `normalizedStreamKey != nil`, den nur der M3U-Mapper setzt.
    /// Für eine Xtream-Quelle ist die abgeleitete Menge deshalb IMMER leer — ohne Guard würde
    /// der Heal ihre intakten Serien-Kategorien löschen. Seit die Entwertung den Stempel
    /// wegnimmt, läuft der Heal für Xtream-Quellen auch tatsächlich an.
    @Test func xtreamSeriesGroupsSurviveSeriesHealWithEmptyDerivation() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repo = ChannelCacheRepository.make(modelContainer: container)
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)

        // Xtream-Serien: eine Zeile je Serie, KEIN normalizedStreamKey, kein seriesKey.
        let context = ModelContext(container)
        for (offset, streamID) in ["x1", "x2"].enumerated() {
            context.insert(CachedChannel(
                streamID: streamID, name: "Xtream Serie \(offset + 1)", logoURL: nil,
                groupTitle: "Xtream Serien", kind: .series, sourceID: sourceID,
                importOrder: offset
            ))
        }
        context.insert(CachedChannelGroup(
            sourceID: sourceID, kind: .series, groupTitle: "Xtream Serien", channelCount: 2
        ))
        // Kein Ableitungs-Stempel → der Heal läuft, genau wie nach einer Entwertung.
        try context.save()

        #expect(try await repo.needsSeriesDirectoryHeal(sourceID: sourceID) == true)
        try await repo.healSeriesIfNeeded(sourceID: sourceID)

        // Bewusst direkt auf der Tabelle statt über `groups(sourceIDs:kind:)`: Der Lesepfad
        // würde fehlende Zeilen sofort nachheilen und damit denselben Endzustand liefern — der
        // Test wäre grün, obwohl der Guard gefallen ist. Geprüft in der Gegenprobe: genau so
        // verhielt er sich, bevor diese Zusicherung auf die Zeilen selbst gezogen wurde. Der
        // teure Umweg über den Gruppen-Heal ist hier der Schaden, nicht das Ergebnis.
        let after = ModelContext(container)
        let seriesKindRaw = ChannelKind.series.rawValue
        let rows = try after.fetch(FetchDescriptor<CachedChannelGroup>(
            predicate: #Predicate { $0.sourceID == sourceID && $0.kindRawValue == seriesKindRaw }
        ))
        #expect(rows.map(\.groupTitle) == ["Xtream Serien"])
        #expect(rows.map(\.channelCount) == [2])
    }

    /// Der gedeckelte Heal-Scan (Regel 7) muss über Batch-Grenzen hinweg exakt dieselben Zähler
    /// liefern wie ein Scan in einem Rutsch — ein Cursor, der Zeilen doppelt sieht oder
    /// überspringt, fiele sonst erst am Gerätebestand auf.
    @Test func groupHealCountsAreCorrectAcrossBatchBoundaries() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repo = ChannelCacheRepository.make(modelContainer: container)
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)

        // Deutlich über der Batch-Größe von 2000, verteilt auf zwei Gruppen.
        let context = ModelContext(container)
        let total = 4_500
        for index in 0..<total {
            let group = index.isMultiple(of: 3) ? "Gruppe A" : "Gruppe B"
            context.insert(CachedChannel(
                streamID: String(format: "s%05d", index), name: "Sender \(index)", logoURL: nil,
                groupTitle: group, kind: .live, sourceID: sourceID,
                normalizedStreamKey: "key-\(index)", importOrder: index
            ))
        }
        try context.save()

        let expectedA = (0..<total).filter { $0.isMultiple(of: 3) }.count
        let groups = try await repo.groups(sourceIDs: [sourceID], kind: .live, locks: .off)
        #expect(groups.map(\.groupTitle) == ["Gruppe A", "Gruppe B"])
        #expect(groups.map(\.channelCount) == [expectedA, total - expectedA])
    }
}
