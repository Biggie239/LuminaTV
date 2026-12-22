import Testing
import Foundation
import SwiftData
import IPTVModels
@testable import IPTVSync

/// **Wie viel der Vorbestands-Abgleich lesen darf, und was er mit Dubletten macht** (B-708).
///
/// Aus `FirstSeenStampingTests` herausgezogen, als diese Suite die Längengrenze riss. Die Trennung
/// folgt der Sache: Dort steht, WANN ein Titel als neu gilt; hier steht, unter welchen Grenzen die
/// Frage überhaupt gestellt wird.
///
/// **Die Zusage lautet: erst zählen, dann lesen.** Ein Deckel, der erst beim Durchlaufen greift,
/// kommt zu spät — die Datenbank hat den Bestand dann längst aufgebaut. Und gezählt werden Zeilen,
/// nicht Titel: Dubletten lassen das Wörterbuch nicht wachsen, die gelesene Menge aber sehr wohl.
@Suite struct FirstSeenScanLimitsTests {

    private struct Aufbau {
        let cache: ChannelCacheRepository
        let container: ModelContainer
        let sourceID: UUID
    }

    private func makeCache() throws -> Aufbau {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)
        return Aufbau(
            cache: ChannelCacheRepository.make(modelContainer: container),
            container: container, sourceID: sourceID
        )
    }

    private func film(_ name: String) -> CachedChannelDTO {
        CachedChannelDTO(streamID: "s-\(name)", name: name, groupTitle: "Filme", kind: .vod)
    }

    private func stamps(
        _ cache: ChannelCacheRepository, sourceID: UUID
    ) async throws -> [String: Date?] {
        let zeilen = try await cache.channels(
            sourceID: sourceID, kind: .vod, groupTitle: "Filme", limit: 100
        )
        return Dictionary(uniqueKeysWithValues: zeilen.map { ($0.name, $0.firstSeenAt) })
    }

    /// **Namensgleiche Zeilen: `nil` gewinnt.** Trägt eine von zwei gleichnamigen Zeilen kein
    /// Datum, war der Titel schon vor Beobachtungsbeginn da — dann bekommt er auch beim nächsten
    /// Import keines. Ein Abzeichen wäre eine Behauptung über etwas, das nie beobachtet wurde.
    @Test func amongDuplicateTitlesTheAbsentStampWins() async throws {
        let aufbau = try makeCache()
        let (cache, container, sourceID) = (aufbau.cache, aufbau.container, aufbau.sourceID)
        try await cache.replaceChannels(
            sourceID: sourceID, [film("Alpha")], playlistIdentity: "abdruck-a"
        )
        // Eine zweite, gleichnamige Zeile MIT Stempel dazusetzen — genau die Konstellation, die
        // aus einer Qualitätsvariante entsteht.
        let context = ModelContext(container)
        let generation = try ChannelFetch.activeGeneration(
            sourceID: sourceID, kind: .vod, in: context
        )
        let dublette = CachedChannel(
            streamID: "s-Alpha-hd", name: "Alpha", groupTitle: "Filme", kind: .vod,
            sourceID: sourceID, firstSeenAt: Date(timeIntervalSince1970: 1_700_000_000),
            generation: generation
        )
        context.insert(dublette)
        try context.save()

        try await cache.replaceChannels(
            sourceID: sourceID, [film("Alpha")], playlistIdentity: "abdruck-a"
        )
        let gestempelt = try await stamps(cache, sourceID: sourceID)
        #expect(gestempelt["Alpha"] == .some(nil))
    }

    /// **Über dem Deckel wird gar nicht gestempelt.** Ein Teil zu stempeln zeichnete eine
    /// willkürliche Auswahl als Neuzugänge aus — die Degradation ist „kein Abzeichen", nie ein
    /// falsches.
    @Test func aboveTheCapNothingIsStamped() async throws {
        let aufbau = try makeCache()
        let (cache, container, sourceID) = (aufbau.cache, aufbau.container, aufbau.sourceID)
        try await cache.replaceChannels(
            sourceID: sourceID, [film("Alpha"), film("Bravo")], playlistIdentity: "abdruck-a"
        )
        let repo = ChannelCacheRepository.make(modelContainer: container)
        let ergebnis = try await repo.firstSeenStamps(
            sourceID: sourceID, playlistIdentity: "abdruck-a", limit: 1
        )
        #expect(ergebnis == nil)
    }

    /// **Der Deckel zählt ZEILEN, nicht Titel**. Eine dublettenreiche
    /// Playlist wächst im Wörterbuch gar nicht — sie wächst nur in der gelesenen Menge. Ein Deckel
    /// auf der Zahl der verschiedenen Titel liesse sie deshalb beliebig weit überlaufen.
    ///
    /// Sechs Zeilen, aber nur zwei verschiedene Titel: Bei einem Deckel von vier muss die Abfrage
    /// aufgeben, obwohl das Wörterbuch nur zwei Einträge hätte.
    @Test func theCapCountsRowsNotTitles() async throws {
        let aufbau = try makeCache()
        let (cache, container, sourceID) = (aufbau.cache, aufbau.container, aufbau.sourceID)
        let dubletten = (0..<6).map { index in
            CachedChannelDTO(
                streamID: "s-\(index)", name: index.isMultiple(of: 2) ? "Alpha" : "Bravo",
                groupTitle: "Filme", kind: .vod
            )
        }
        try await cache.replaceChannels(
            sourceID: sourceID, dubletten, playlistIdentity: "abdruck-a"
        )
        let repo = ChannelCacheRepository.make(modelContainer: container)
        #expect(try await repo.firstSeenStamps(
            sourceID: sourceID, playlistIdentity: "abdruck-a", limit: 4
        ) == nil)
        // Und unterhalb des Deckels kommen beide Titel an.
        let gelesen = try #require(try await repo.firstSeenStamps(
            sourceID: sourceID, playlistIdentity: "abdruck-a", limit: 6
        ))
        #expect(Set(gelesen.keys) == ["Alpha", "Bravo"])
    }

    /// **Serien-Episoden zählen seit B-726 nicht mehr mit — und werden auch nicht gestempelt.**
    ///
    /// Vorher stand hier die Zusage „der Deckel gilt über die Arten zusammen". Sie war richtig und
    /// hat genau deshalb das Abzeichen erledigt: Mit den Episoden zusammen liegen beide Testquellen
    /// über dem Deckel (Testanbieter B 134.054, Testanbieter A 407.071 Zeilen), also wurde nie gestempelt und nie ein
    /// Abzeichen gezeigt. Die Filme allein liegen mit 14.902 bzw. 51.875 Zeilen bequem darunter.
    /// Das Datum der Serien steht seit B-726 an der Verzeichnis-Zeile.
    @Test func seriesEpisodesNeitherCountNorGetStamped() async throws {
        let aufbau = try makeCache()
        let (cache, container, sourceID) = (aufbau.cache, aufbau.container, aufbau.sourceID)
        let gemischt = [
            film("Alpha"), film("Bravo"),
            CachedChannelDTO(
                streamID: "e-1", name: "Serie S01E01", groupTitle: "Serien", kind: .series,
                normalizedStreamKey: "key-e1", seriesKey: "serie", seriesDisplayTitle: "Serie",
                seasonNumber: 1, episodeNumber: 1
            ),
            CachedChannelDTO(
                streamID: "e-2", name: "Serie S01E02", groupTitle: "Serien", kind: .series,
                normalizedStreamKey: "key-e2", seriesKey: "serie", seriesDisplayTitle: "Serie",
                seasonNumber: 1, episodeNumber: 2
            )
        ]
        try await cache.replaceChannels(
            sourceID: sourceID, gemischt, playlistIdentity: "abdruck-a"
        )
        let repo = ChannelCacheRepository.make(modelContainer: container)
        // Vier Zeilen, aber nur zwei Filme: Ein Deckel von zwei genügt jetzt.
        let gelesen = try #require(try await repo.firstSeenStamps(
            sourceID: sourceID, playlistIdentity: "abdruck-a", limit: 2
        ))
        // Und im Wörterbuch stehen ausschließlich die Filme — keine Episodennamen.
        #expect(Set(gelesen.keys) == ["Alpha", "Bravo"])
        // Ein Deckel von eins greift weiter: Die zwei Filme allein reißen ihn.
        #expect(try await repo.firstSeenStamps(
            sourceID: sourceID, playlistIdentity: "abdruck-a", limit: 1
        ) == nil)
    }

    /// **Namensgleiche Zeilen heben sich auf, egal in welcher Reihenfolge sie gelesen werden.**
    /// Die Regel „`nil` gewinnt" darf nicht davon abhängen, welche der beiden zuerst kommt.
    @Test func duplicateTitlesCancelRegardlessOfOrder() async throws {
        let aufbau = try makeCache()
        let (cache, container, sourceID) = (aufbau.cache, aufbau.container, aufbau.sourceID)
        try await cache.replaceChannels(
            sourceID: sourceID, [film("Alpha")], playlistIdentity: "abdruck-a"
        )
        // Zwei gleichnamige Zeilen MIT Stempel dazu — eine sortiert vor, eine hinter die
        // ungestempelte Zeile, damit die Reihenfolge des Abrufs nichts entscheidet.
        let context = ModelContext(container)
        let generation = try ChannelFetch.activeGeneration(
            sourceID: sourceID, kind: .vod, in: context
        )
        for (index, adresse) in ["s-aaa", "s-zzz"].enumerated() {
            context.insert(CachedChannel(
                streamID: adresse, name: "Alpha", groupTitle: "Filme", kind: .vod,
                sourceID: sourceID,
                firstSeenAt: Date(timeIntervalSince1970: TimeInterval(1_700_000_000 + index)),
                generation: generation
            ))
        }
        try context.save()

        let repo = ChannelCacheRepository.make(modelContainer: container)
        let gelesen = try #require(try await repo.firstSeenStamps(
            sourceID: sourceID, playlistIdentity: "abdruck-a", limit: 100
        ))
        #expect(gelesen["Alpha"] == .some(nil))
    }

    /// **Das Ergebnis hängt nicht daran, in welcher Reihenfolge die Zeilen gelesen werden.**
    ///
    /// Der Durchlauf sortiert bewusst nicht — eine Sortierung über sechsstellige Zeilenzahlen ohne
    /// deckenden Index wäre selbst ein Regel-7-Verstoss, und sie wäre die dritte
    /// Eindeutigkeits-Annahme in diesem Pfad. Dafür muss die Verschmelzung kommutativ sein. Dieser
    /// Test ist die Absicherung gegen die ganze Fehlerklasse und nicht nur gegen einen Fund: Er
    /// baut denselben Bestand zweimal in umgekehrter Einfügereihenfolge und verlangt dasselbe
    /// Wörterbuch.
    @Test func theResultDoesNotDependOnRowOrder() async throws {
        let stempelA = try await gemischterBestand(umgekehrt: false)
        let stempelB = try await gemischterBestand(umgekehrt: true)
        #expect(stempelA == stempelB)
        // Und der Inhalt ist der erwartete: „Alpha" hat eine Zeile ohne Datum, also kein Abzeichen;
        // „Bravo" hat zwei Stempel, es gewinnt der ältere.
        #expect(stempelA["Alpha"] == .some(nil))
        #expect(stempelA["Bravo"] == .some(Date(timeIntervalSince1970: 1_700_000_000)))
    }

    /// Eine von Hand gesetzte Zusatzzeile — benannt statt als Tupel, weil drei Felder die
    /// Tupel-Grenze des Linters reissen.
    private struct Zusatzzeile {
        let adresse: String
        let titel: String
        let stempel: Date?
    }

    /// Derselbe Bestand, einmal vorwärts und einmal rückwärts eingefügt: „Alpha" dreimal (eine
    /// Zeile ohne Datum), „Bravo" zweimal mit verschiedenen Daten.
    private func gemischterBestand(umgekehrt: Bool) async throws -> [String: Date?] {
        let aufbau = try makeCache()
        let (cache, container, sourceID) = (aufbau.cache, aufbau.container, aufbau.sourceID)
        try await cache.replaceChannels(
            sourceID: sourceID, [film("Alpha")], playlistIdentity: "abdruck-a"
        )
        let context = ModelContext(container)
        let generation = try ChannelFetch.activeGeneration(
            sourceID: sourceID, kind: .vod, in: context
        )
        var zusatz: [Zusatzzeile] = [
            Zusatzzeile(adresse: "s-a2", titel: "Alpha", stempel: Date(timeIntervalSince1970: 1_700_000_500)),
            Zusatzzeile(adresse: "s-a3", titel: "Alpha", stempel: Date(timeIntervalSince1970: 1_700_000_900)),
            Zusatzzeile(adresse: "s-b1", titel: "Bravo", stempel: Date(timeIntervalSince1970: 1_700_000_000)),
            Zusatzzeile(adresse: "s-b2", titel: "Bravo", stempel: Date(timeIntervalSince1970: 1_700_009_999))
        ]
        if umgekehrt { zusatz.reverse() }
        for eintrag in zusatz {
            context.insert(CachedChannel(
                streamID: eintrag.adresse, name: eintrag.titel, groupTitle: "Filme", kind: .vod,
                sourceID: sourceID, firstSeenAt: eintrag.stempel, generation: generation
            ))
        }
        try context.save()

        let repo = ChannelCacheRepository.make(modelContainer: container)
        return try #require(try await repo.firstSeenStamps(
            sourceID: sourceID, playlistIdentity: "abdruck-a", limit: 100
        ))
    }
}
