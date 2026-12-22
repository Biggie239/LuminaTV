import Testing
import Foundation
import SwiftData
import IPTVModels
@testable import IPTVSync

/// **B-726: Das „NEU"-Abzeichen an Serienkarten — und die geteilte Naht, an der es hing.**
///
/// Aus `SeriesFirstSeenSortTests` herausgelöst, als diese Suite die SwiftLint-Grenzen für
/// Dateilänge und Typrumpf riss (T-007-Muster). Die Trennung folgt der Sache: Dort steht, in
/// welcher REIHENFOLGE der Stempel gelesen wird; hier, dass er überhaupt bis zur Karte kommt.
///
/// **Der Anlass ist ein Fehler zu PR #368.** Fünf Oberflächen zeigen Serienkarten — Raster
/// (iOS und tvOS), Startseite, Suche und Favoriten. Die Rasterkarte las den neuen Wert direkt, die
/// drei anderen gehen über die geteilte `newBadgeDate`-Lesart, und die kannte nur Kanäle. Das
/// Abzeichen war damit nur im Raster wahr, obwohl PR-Text und Architektur das Gegenteil zusagten.
/// Zusätzlich warfen drei Bauplätze des Schnappschusses den Stempel weg — und ein fehlendes Feld
/// sieht an der Karte genauso aus wie „nicht neu".
@Suite struct SeriesFirstSeenBadgeTests {

    /// **Der Stempel muss bis zur Karte kommen** (B-726). Die Serienkarte hat vorher kein Datum
    /// gekannt und konnte deshalb gar kein „NEU" zeigen — an dieser Weitergabe hängt das Abzeichen
    /// auf iPhone, iPad und Apple TV. Geprüft wird der Schnappschuss, nicht die Ansicht: Die
    /// Entscheidung selbst liegt in `HeroNewBadgeDecision` und ist dort geprüft.
    @Test func derSchnappschussTraegtDenStempelZurKarte() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repo = ChannelCacheRepository.make(modelContainer: container)
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)

        let context = ModelContext(container)
        context.insert(makeDirectoryRow(
            "Frischling", importOrder: 0, firstSeenAt: tag(3), sourceID: sourceID
        ))
        context.insert(makeDirectoryRow(
            "Altbestand", importOrder: 1, firstSeenAt: nil, sourceID: sourceID
        ))
        try context.save()

        let zeilen = try await repo.series(
            sourceID: sourceID, groupTitle: Self.gruppe, limit: 10, sort: .nameAsc
        )
        let nachTitel = Dictionary(uniqueKeysWithValues: zeilen.map { ($0.displayTitle, $0.firstSeenAt) })
        #expect(nachTitel["Frischling"] == tag(3))
        // Und der Altbestand bekommt ausdrücklich keines — sonst trüge der halbe Katalog eine Kapsel.
        #expect(nachTitel["Altbestand"] == Date?.none)
    }

    /// **Die geteilte Abzeichen-Lesart**. Fünf Oberflächen zeigen
    /// Serienkarten; die Rasterkarte las anfangs `firstSeenAt` direkt, Startseite, Suche und
    /// Favoriten gehen über `newBadgeDate` — und die kannte nur Kanäle. Das Abzeichen war damit nur
    /// im Raster wahr. Seither liegt die Regel am Schnappschuss, und dieser Test hält sie fest:
    /// Ohne ihn fällt dieselbe Lücke beim nächsten Kartenumbau wieder durch.
    @Test func dieAbzeichenRegelLiegtAmSchnappschuss() {
        let gestempelt = CachedSeriesSnapshot(
            sourceID: UUID(), groupTitle: Self.gruppe, seriesKey: "gign", displayTitle: "GIGN",
            logoURL: nil, episodeCount: 6, firstSeenAt: tag(2)
        )
        #expect(gestempelt.newBadgeDate == tag(2))
        let altbestand = CachedSeriesSnapshot(
            sourceID: UUID(), groupTitle: Self.gruppe, seriesKey: "arcane", displayTitle: "Arcane",
            logoURL: nil, episodeCount: 9
        )
        // Kein Stempel heißt kein Abzeichen — nicht „heute".
        #expect(altbestand.newBadgeDate == Date?.none)
    }

    /// **Auch die Suche muss den Stempel mitgeben**. Sie baut ihre
    /// Serien-Treffer selbst zusammen, und ein weggelassenes Feld sieht an der Karte genauso aus wie
    /// „nicht neu" — der Fehler wäre unsichtbar geblieben.
    @Test func dieSucheBautDenSchnappschussMitStempel() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repo = ChannelCacheRepository.make(modelContainer: container)
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)

        try await repo.replaceChannels(
            sourceID: sourceID,
            [episode("t1", "Thunder 3 S01E01", key: "thunder3", title: "Thunder 3")],
            playlistIdentity: Self.playlist
        )
        // Zweiter Lauf mit derselben Playlist: Der Zugang bekommt einen Stempel.
        try await repo.replaceChannels(
            sourceID: sourceID,
            [episode("t1", "Thunder 3 S01E01", key: "thunder3", title: "Thunder 3"),
             episode("g1", "GIGN S01E01", key: "gign", title: "GIGN")],
            playlistIdentity: Self.playlist
        )

        let searcher = CatalogSearcher.make(modelContainer: container)
        let treffer = try await searcher.search(
            query: "GIGN", visibleSourceIDs: [sourceID], m3uSourceIDs: [sourceID]
        )
        let neuling = try #require(treffer.m3uSeries.first { $0.displayTitle == "GIGN" })
        // Nicht nur „irgendein Datum": Der Treffer muss die Kapsel auch wirklich auslösen.
        #expect(neuling.newBadgeDate != nil)
    }

    /// **Der Deckel des Serien-Wegs** — dieselbe Form wie beim Titel-Stempel: erst zählen, dann
    /// lesen, und über der Grenze gar nicht stempeln statt eine willkürliche Auswahl auszuzeichnen.
    @Test func ueberDemDeckelWirdNichtGestempelt() async throws {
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
        // Zwei Verzeichnis-Zeilen: Ein Deckel von zwei liest, einer von eins verweigert.
        #expect(try await repo.seriesFirstSeenStamps(
            sourceID: sourceID, playlistIdentity: Self.playlist, limit: 2
        ) != nil)
        #expect(try await repo.seriesFirstSeenStamps(
            sourceID: sourceID, playlistIdentity: Self.playlist, limit: 1
        ) == nil)
    }

    // MARK: - Was der Schreibweg tatsächlich schreibt

    /// **Der Test, der beim ersten Anlauf gefehlt hat**: Er prüft nicht,
    /// was der Vergleich LIEST, sondern was danach GESCHRIEBEN wird.
    ///
    /// Die Stempelzeile lautete `stamps[dto.name] ?? now` für jede Kanalzeile. Seit das Wörterbuch
    /// nur noch Filme enthält, fand eine Serienfolge ihren Namen dort nicht mehr — und `?? now`
    /// erklärte sie bei JEDEM Aktualisieren zum Neuzugang. Auf beiden Testquellen wären das
    /// zehntausende Zeilen pro Lauf, und die Zusage „eine einzelne Episode trägt keinen eigenen
    /// Stempel mehr" wäre gebrochen gewesen.
    @Test func nurFilmeBekommenEinenStempelUndFolgenNie() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repo = ChannelCacheRepository.make(modelContainer: container)
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)

        let bestand = [
            film("Dune"),
            episode("a1", "Arcane S01E01", key: "arcane", title: "Arcane")
        ]
        try await repo.replaceChannels(
            sourceID: sourceID, bestand, playlistIdentity: Self.playlist
        )
        // Zweiter Lauf, dieselbe Playlist: ein neuer Film und eine neue Folge einer neuen Serie.
        try await repo.replaceChannels(
            sourceID: sourceID,
            bestand + [
                film("Sinners"),
                episode("t1", "Thunder 3 S01E01", key: "thunder3", title: "Thunder 3")
            ],
            playlistIdentity: Self.playlist
        )

        let context = ModelContext(container)
        let zeilen = try context.fetch(FetchDescriptor<CachedChannel>(
            predicate: #Predicate { $0.sourceID == sourceID }
        ))
        let stempel = Dictionary(uniqueKeysWithValues: zeilen.map { ($0.name, $0.firstSeenAt) })
        // Der Film-Zugang trägt ein Datum, der Bestandsfilm nicht.
        #expect(stempel["Sinners"] != Date?.none)
        #expect(stempel["Dune"] == Date?.none)
        // **Und keine einzige Folge trägt eines** — auch nicht die der frisch hinzugekommenen Serie.
        #expect(stempel["Arcane S01E01"] == Date?.none)
        #expect(stempel["Thunder 3 S01E01"] == Date?.none)
        // Die Serie selbst schon: Ihr Datum steht am Verzeichnis, nicht an der Folge.
        let verzeichnis = try context.fetch(FetchDescriptor<CachedSeries>(
            predicate: #Predicate { $0.sourceID == sourceID }
        ))
        let serien = Dictionary(uniqueKeysWithValues: verzeichnis.map { ($0.displayTitle, $0.firstSeenAt) })
        #expect(serien["Thunder 3"] != Date?.none)
        #expect(serien["Arcane"] == Date?.none)
    }

    /// **Ein leeres Verzeichnis bei bekanntem Fingerabdruck ist kein Beleg, wenn Episoden da sind**.
    /// Sonst bekäme der komplette Serienkatalog beim nächsten
    /// Aktualisieren einen frischen Stempel und stünde 14 Tage als Neuzugang oben — der Zustand
    /// entsteht bei einem Altbestand, dessen Verzeichnis noch nicht gebaut ist.
    @Test func leeresVerzeichnisMitEpisodenStempeltNicht() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repo = ChannelCacheRepository.make(modelContainer: container)
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)

        // Ein Import legt Fingerabdruck und Episoden an …
        try await repo.replaceChannels(
            sourceID: sourceID,
            [episode("a1", "Arcane S01E01", key: "arcane", title: "Arcane")],
            playlistIdentity: Self.playlist
        )
        // … und dann verschwindet nur das VERZEICHNIS, wie bei einem Bestand aus der Zeit vor B-425.
        let context = ModelContext(container)
        try context.delete(model: CachedSeries.self, where: #Predicate { $0.sourceID == sourceID })
        try context.save()

        #expect(try await repo.seriesFirstSeenStamps(
            sourceID: sourceID, playlistIdentity: Self.playlist,
            limit: ChannelCacheRepository.seriesFirstSeenStampLimit
        ) == nil)
    }

    /// **Dieselbe Frage einen Schritt weiter: Was steht nach dem Aktualisieren wirklich in der
    /// Datenbank?** Der Test darüber prüft das Tor, dieser den ganzen Lauf — genau der befürchtete
    /// Fall.
    ///
    /// Erwartung: Nach einem Import auf ein unbebautes Verzeichnis trägt **keine** Zeile ein Datum —
    /// auch nicht die Serie, die tatsächlich neu hinzugekommen ist. Das ist die zugesagte
    /// Degradationsrichtung: lieber kein Stempel als ein falscher. Sichtbar heißt das, der Katalog
    /// behält für diesen Lauf die Playlist-Reihenfolge, statt sich komplett als Neuzugang auszugeben.
    @Test func einImportAufEinUnbebautesVerzeichnisStempeltNichts() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repo = ChannelCacheRepository.make(modelContainer: container)
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)

        try await repo.replaceChannels(
            sourceID: sourceID,
            [episode("a1", "Arcane S01E01", key: "arcane", title: "Arcane")],
            playlistIdentity: Self.playlist
        )
        // Der Altbestand vor B-425: Folgen sind da, das Verzeichnis fehlt.
        let context = ModelContext(container)
        try context.delete(model: CachedSeries.self, where: #Predicate { $0.sourceID == sourceID })
        try context.save()

        // Aktualisieren mit einer echten Neuzugangs-Serie.
        try await repo.replaceChannels(
            sourceID: sourceID,
            [episode("a1", "Arcane S01E01", key: "arcane", title: "Arcane"),
             episode("t1", "Thunder 3 S01E01", key: "thunder3", title: "Thunder 3")],
            playlistIdentity: Self.playlist
        )

        let zeilen = try ModelContext(container).fetch(FetchDescriptor<CachedSeries>(
            predicate: #Predicate { $0.sourceID == sourceID }
        ))
        #expect(Set(zeilen.map(\.displayTitle)) == ["Arcane", "Thunder 3"])
        #expect(zeilen.allSatisfy { $0.firstSeenAt == nil })
    }

    /// Die Gegenprobe, damit die Regel oben nicht zu breit greift: **Ohne Episoden im Vorbestand ist
    /// das leere Verzeichnis die Wahrheit** — eine Quelle ohne Serien bekommt ihre ersten Serien zu
    /// Recht gestempelt.
    @Test func leeresVerzeichnisOhneEpisodenIstEinBeleg() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repo = ChannelCacheRepository.make(modelContainer: container)
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)

        // Erster Import ohne jede Serie — nur ein Film.
        try await repo.replaceChannels(
            sourceID: sourceID, [film("Dune")], playlistIdentity: Self.playlist
        )
        let stempel = try await repo.seriesFirstSeenStamps(
            sourceID: sourceID, playlistIdentity: Self.playlist,
            limit: ChannelCacheRepository.seriesFirstSeenStampLimit
        )
        #expect(stempel != nil)
        #expect(stempel?.isEmpty == true)
    }

    // MARK: - Hilfen (bewusst eigene Kopien: `private` bindet in Swift an die DATEI, nicht an den Typ)

    private static let gruppe = "Serien Top"
    private static let playlist = "abdruck-anbieter-b"

    private func tag(_ offset: Int) -> Date {
        Date(timeIntervalSince1970: 1_700_000_000 + Double(offset) * 86_400)
    }

    private func makeDirectoryRow(
        _ title: String, importOrder: Int, firstSeenAt: Date?, sourceID: UUID
    ) -> CachedSeries {
        CachedSeries(
            sourceID: sourceID, groupTitle: Self.gruppe, seriesKey: title.lowercased(),
            displayTitle: title, episodeCount: 1, importOrder: importOrder, firstSeenAt: firstSeenAt
        )
    }

    private func film(_ name: String) -> CachedChannelDTO {
        CachedChannelDTO(streamID: "vod-\(name)", name: name, groupTitle: "Filme", kind: .vod)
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
}
