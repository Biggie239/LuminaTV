import Testing
import Foundation
import SwiftData
import IPTVModels
@testable import IPTVSync

/// **B-726: Die Serien-Datumssortierung folgt dem eigenen Stempel, nicht der Playlist-Position.**
///
/// Der Anlass ist gemessen, nicht vermutet. Die feste Annahme aus B-708 — „neue Titel stehen
/// vorn" — stimmt für die Filme beider Testquellen, aber nur für die Serien der einen: Testanbieter B führt
/// seine Serienlisten alphabetisch und hängt Neuzugänge UNTEN an (am Ende der Netflix-Liste
/// standen *The Bombing of Pan Am 103*, *Thunder 3*, *GIGN*; oben *1983*, *Arcane*, *Big Mouth*),
/// Testanbieter A hängt oben an. Deshalb zählt der Stempel zuerst (B-726); der Positions-Tiebreak darunter
/// liest seit B-712 vom Fuß — Testanbieter B und Gerätebefund; Testanbieter A zahlt dort nur ohne Stempel.
///
/// Der zentrale Test ist deshalb `neueSerieAmEndeDerPlaylistStehtTrotzdemOben` — er baut genau den
/// Fall von Testanbieter B nach.
@Suite struct SeriesFirstSeenSortTests {

    // MARK: - Die Reihenfolge der leeren Werte

    /// **Der Test, an dem die ganze Richtung hängt.** `firstSeenAt == nil` heißt „war schon vor
    /// Beobachtungsbeginn da" und muss deshalb hinter jedem gestempelten Zugang stehen — bei
    /// „Neueste zuerst" also unten. Das ist eine Zusage über das Sortierverhalten der Datenbank
    /// bei leeren Werten, und die gehört festgenagelt statt angenommen: Kippte sie, stünde der
    /// gesamte Altbestand über den echten Neuzugängen, und niemand sähe den Fehler im Code.
    @Test func leereStempelStehenHinterJedemDatum() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repo = ChannelCacheRepository.make(modelContainer: container)
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)

        let context = ModelContext(container)
        // Bewusst gegenläufig zur Position: Die ungestempelte Serie steht in der Playlist VORN
        // (importOrder 0). Nach der Position allein führte sie „Neueste zuerst" an.
        context.insert(makeDirectoryRow(
            "Altbestand", importOrder: 0, firstSeenAt: nil, sourceID: sourceID
        ))
        context.insert(makeDirectoryRow(
            "Vorletzte", importOrder: 1, firstSeenAt: tag(1), sourceID: sourceID
        ))
        context.insert(makeDirectoryRow(
            "Jüngste", importOrder: 2, firstSeenAt: tag(9), sourceID: sourceID
        ))
        try context.save()

        let neueste = try await titles(repo, sourceID: sourceID, sort: .recentlyAdded)
        let aelteste = try await titles(repo, sourceID: sourceID, sort: .oldestAdded)

        #expect(neueste == ["Jüngste", "Vorletzte", "Altbestand"])
        #expect(aelteste == ["Altbestand", "Vorletzte", "Jüngste"])
        // Die Invariante aus B-715 gilt weiter: zwei Stellungen, exakte Gegensätze.
        #expect(aelteste == neueste.reversed())
    }

    /// Innerhalb des ungestempelten Altbestands entscheidet weiter die Playlist-Position — und seit
    /// B-712 vom Fuß der Liste (Zuwachs von Testanbieter B am Serienblock-Ende). Ohne das wäre die Invariante
    /// genau dort verletzt, wo die meisten Zeilen liegen.
    @Test func imUngestempeltenBestandEntscheidetWeiterDiePosition() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repo = ChannelCacheRepository.make(modelContainer: container)
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)

        let context = ModelContext(container)
        context.insert(makeDirectoryRow("Erste", importOrder: 0, firstSeenAt: nil, sourceID: sourceID))
        context.insert(makeDirectoryRow("Zweite", importOrder: 1, firstSeenAt: nil, sourceID: sourceID))
        context.insert(makeDirectoryRow("Dritte", importOrder: 2, firstSeenAt: nil, sourceID: sourceID))
        try context.save()

        let neueste = try await titles(repo, sourceID: sourceID, sort: .recentlyAdded)
        #expect(neueste == ["Dritte", "Zweite", "Erste"])
        #expect(try await titles(repo, sourceID: sourceID, sort: .oldestAdded) == neueste.reversed())
    }

    // MARK: - Der gemessene Fall

    /// **Der Fall von Testanbieter B, nachgebaut.** Zwei Aktualisierungen derselben Playlist: Beim zweiten Lauf
    /// kommt eine Serie hinzu, und zwar am ENDE der Datei — genau so, wie Testanbieter B es tut. Vor B-726
    /// wäre sie damit bei „Neueste zuerst" ganz unten gelandet.
    @Test func neueSerieAmEndeDerPlaylistStehtTrotzdemOben() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repo = ChannelCacheRepository.make(modelContainer: container)
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)

        try await repo.replaceChannels(
            sourceID: sourceID,
            [episode("a1", "Arcane S01E01", key: "arcane", title: "Arcane"),
             episode("b1", "Big Mouth S01E01", key: "bigmouth", title: "Big Mouth")],
            playlistIdentity: Self.playlist
        )
        // Zweiter Lauf, dieselbe Playlist: Thunder 3 hängt UNTEN an.
        try await repo.replaceChannels(
            sourceID: sourceID,
            [episode("a1", "Arcane S01E01", key: "arcane", title: "Arcane"),
             episode("b1", "Big Mouth S01E01", key: "bigmouth", title: "Big Mouth"),
             episode("t1", "Thunder 3 S01E01", key: "thunder3", title: "Thunder 3")],
            playlistIdentity: Self.playlist
        )

        let neueste = try await titles(repo, sourceID: sourceID, sort: .recentlyAdded)
        let aelteste = try await titles(repo, sourceID: sourceID, sort: .oldestAdded)
        // Der Zugang steht oben (Stempel). Die beiden ungestempelten Bestandsserien darunter
        // lesen vom Fuß der Playlist (B-712) — Big Mouth vor Arcane.
        #expect(neueste == ["Thunder 3", "Big Mouth", "Arcane"])
        #expect(aelteste == ["Arcane", "Big Mouth", "Thunder 3"])
        #expect(aelteste == neueste.reversed())
    }

    /// **Bestandsserien bleiben ungestempelt, auch nach mehreren Aktualisierungen.** Bekäme jede
    /// bekannte Serie bei jedem Lauf einen frischen Stempel, stünde der gesamte Katalog dauerhaft
    /// „ganz neu" oben — und der Zugang ginge darin unter. Das ist dieselbe Falle, an der der
    /// erste Anlauf zu B-708 gescheitert ist.
    @Test func bekannteSerienBekommenNieEinenFrischenStempel() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repo = ChannelCacheRepository.make(modelContainer: container)
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)

        let bestand = [episode("a1", "Arcane S01E01", key: "arcane", title: "Arcane")]
        for _ in 0..<3 {
            try await repo.replaceChannels(
                sourceID: sourceID, bestand, playlistIdentity: Self.playlist
            )
        }
        #expect(try storedStamps(container, sourceID: sourceID) == ["Arcane": nil])
    }

    /// Erstimport: kein Vorbestand, gegen den sich „neu" bestimmen ließe — also kein Stempel und
    /// exakt das Verhalten von vor B-726.
    @Test func derErstimportStempeltNicht() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repo = ChannelCacheRepository.make(modelContainer: container)
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)

        try await repo.replaceChannels(
            sourceID: sourceID,
            [episode("a1", "Arcane S01E01", key: "arcane", title: "Arcane"),
             episode("t1", "Thunder 3 S01E01", key: "thunder3", title: "Thunder 3")],
            playlistIdentity: Self.playlist
        )
        #expect(try storedStamps(container, sourceID: sourceID) == ["Arcane": nil, "Thunder 3": nil])
        // Ohne Stempel gilt die Serien-Positionsregel (B-712): vom Fuß — Thunder 3 vor Arcane.
        #expect(
            try await titles(repo, sourceID: sourceID, sort: .recentlyAdded)
                == ["Thunder 3", "Arcane"]
        )
    }

    /// **Zeigt die Quelle inzwischen auf eine andere Playlist, wird nicht gestempelt.** Gegen einen
    /// fremden Katalog verglichen wäre praktisch jede Serie „neu" — die Datumssortierung zeigte
    /// dann eine Liste, in der alles gleich frisch ist.
    @Test func einPlaylistWechselStempeltNicht() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repo = ChannelCacheRepository.make(modelContainer: container)
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)

        try await repo.replaceChannels(
            sourceID: sourceID,
            [episode("a1", "Arcane S01E01", key: "arcane", title: "Arcane")],
            playlistIdentity: Self.playlist
        )
        try await repo.replaceChannels(
            sourceID: sourceID,
            [episode("a1", "Arcane S01E01", key: "arcane", title: "Arcane"),
             episode("t1", "Thunder 3 S01E01", key: "thunder3", title: "Thunder 3")],
            playlistIdentity: "ein-anderer-abdruck"
        )
        #expect(try storedStamps(container, sourceID: sourceID) == ["Arcane": nil, "Thunder 3": nil])
    }

    /// **Ohne Fingerabdruck ebenfalls nicht** — „unbekannt" ist kein Beleg für einen Vorbestand.
    @Test func ohneFingerabdruckStempeltNicht() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repo = ChannelCacheRepository.make(modelContainer: container)
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)

        for _ in 0..<2 {
            try await repo.replaceChannels(
                sourceID: sourceID,
                [episode("a1", "Arcane S01E01", key: "arcane", title: "Arcane")]
            )
        }
        #expect(try storedStamps(container, sourceID: sourceID) == ["Arcane": nil])
    }

    // MARK: - Heilung

    /// **Die Heilung erfindet keinen Stempel und verliert keinen.** Sie ist kein Import: Sie
    /// beobachtet keinen Zugang, sondern rechnet eine Ableitung neu. Würde sie stempeln, sprängen
    /// beim ersten Start nach einem Update sämtliche Bestandsserien in der Datumssortierung nach
    /// oben — ein Fehler, der wie ein Datenverlust aussieht und keiner ist.
    @Test func dieHeilungTraegtStempelDurchUndErfindetKeine() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repo = ChannelCacheRepository.make(modelContainer: container)
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)

        let context = ModelContext(container)
        let episoden = [("a1", "Arcane S01E01"), ("t1", "Thunder 3 S01E01")]
        for (offset, folge) in episoden.enumerated() {
            context.insert(CachedChannel(
                streamID: folge.0, name: folge.1, groupTitle: Self.gruppe, kind: .series,
                sourceID: sourceID, normalizedStreamKey: "key-\(folge.0)", importOrder: offset
            ))
        }
        // Ein Verzeichnis, das schon einen belegten Stempel trägt — nur für Thunder 3.
        context.insert(makeDirectoryRow(
            "Arcane", importOrder: 0, firstSeenAt: nil, seriesKey: "arcane", sourceID: sourceID
        ))
        context.insert(makeDirectoryRow(
            "Thunder 3", importOrder: 1, firstSeenAt: tag(5), seriesKey: "thunder 3",
            sourceID: sourceID
        ))
        context.insert(CachedChannelGroup(
            sourceID: sourceID, kind: .series, groupTitle: Self.gruppe, channelCount: 2
        ))
        context.insert(CachedSeriesDerivation(
            sourceID: sourceID, version: SeriesGrouping.derivationVersion - 1
        ))
        try context.save()

        try await repo.healSeriesDirectoryIfNeeded(sourceIDs: [sourceID])

        // Der belegte Zeitpunkt hat den Neuaufbau überlebt, der leere ist leer geblieben.
        #expect(try storedStamps(container, sourceID: sourceID) == ["Arcane": nil, "Thunder 3": tag(5)])
        // Und die Sortierung liest ihn: Thunder 3 steht oben, obwohl es in der Playlist unten liegt.
        #expect(
            try await titles(repo, sourceID: sourceID, sort: .recentlyAdded)
                == ["Thunder 3", "Arcane"]
        )
    }

    // MARK: - Deskriptor-Form

    /// Die Reihenfolge der Schlüssel ist selbst eine Zusage: Datum, dann Position, dann Titel. Steht
    /// die Position vorn, entscheidet wieder die Playlist — und der Stempel wäre nur Zierde.
    @Test func derDeskriptorLiestZuerstDasDatum() {
        let neueste = ChannelCacheRepository.seriesSortDescriptors(
            for: .recentlyAdded, usesSortTitle: true
        )
        #expect(neueste == [
            SortDescriptor(\CachedSeries.firstSeenAt, order: .reverse),
            SortDescriptor(\CachedSeries.importOrder, order: .reverse),
            SortDescriptor(\CachedSeries.displayTitle)
        ])
        let aelteste = ChannelCacheRepository.seriesSortDescriptors(
            for: .oldestAdded, usesSortTitle: true
        )
        #expect(aelteste == [
            SortDescriptor(\CachedSeries.firstSeenAt, order: .forward),
            SortDescriptor(\CachedSeries.importOrder, order: .forward),
            SortDescriptor(\CachedSeries.displayTitle)
        ])
    }

    // MARK: - Hilfen

    private static let gruppe = "Serien Top"
    private static let playlist = "abdruck-anbieter-b"

    private func tag(_ offset: Int) -> Date {
        Date(timeIntervalSince1970: 1_700_000_000 + Double(offset) * 86_400)
    }

    private func makeDirectoryRow(
        _ title: String, importOrder: Int, firstSeenAt: Date?,
        seriesKey: String? = nil, sourceID: UUID
    ) -> CachedSeries {
        CachedSeries(
            sourceID: sourceID,
            groupTitle: Self.gruppe,
            seriesKey: seriesKey ?? title.lowercased(),
            displayTitle: title,
            episodeCount: 1,
            importOrder: importOrder,
            firstSeenAt: firstSeenAt
        )
    }

    private func episode(
        _ streamID: String, _ name: String, key: String, title: String
    ) -> CachedChannelDTO {
        CachedChannelDTO(
            streamID: streamID, name: name, logoURL: "http://logo/\(streamID).png",
            groupTitle: Self.gruppe, kind: .series, normalizedStreamKey: "key-\(streamID)",
            seriesKey: key, seriesDisplayTitle: title
        )
    }

    private func titles(
        _ repo: ChannelCacheRepository, sourceID: UUID, sort: CatalogSortOrder
    ) async throws -> [String] {
        try await repo.series(
            sourceID: sourceID, groupTitle: Self.gruppe, limit: 20, sort: sort
        ).map(\.displayTitle)
    }

    /// Die gespeicherten Stempel, nach Anzeigetitel — die Prüfung soll an der Zeile hängen, nicht
    /// an der Lese-Sortierung.
    private func storedStamps(
        _ container: ModelContainer, sourceID: UUID
    ) throws -> [String: Date?] {
        let context = ModelContext(container)
        let rows = try context.fetch(FetchDescriptor<CachedSeries>(
            predicate: #Predicate { $0.sourceID == sourceID }
        ))
        return Dictionary(uniqueKeysWithValues: rows.map { ($0.displayTitle, $0.firstSeenAt) })
    }

}
