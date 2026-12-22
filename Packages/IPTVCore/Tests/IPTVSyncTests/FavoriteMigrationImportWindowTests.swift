import Foundation
import SwiftData
import Testing
import IPTVModels
@testable import IPTVSync

/// B-614 — die Favoriten-Migration und das Import-Fenster.
///
/// **Warum das eine eigene Datei ist:** Der Backlog verlangte als ERSTEN Schritt einen Beleg, dass
/// der Fall real auftritt, statt ihn vorsorglich zu sperren. Diese Tests sind dieser Beleg — sie
/// beschreiben den Schaden, nicht die Sperre, und würden auch eine andere Lösung tragen.
///
/// **Der Schaden ist nicht „ein Favorit ist kurz falsch", sondern dauerhaft.** Die Migration
/// schreibt die Identität aus dem Bestand, den sie gerade sieht, und leert dabei die Stream-ID.
/// Genau an der Stream-ID erkennt sie ihre Kandidaten. Eine Zeile, die einmal mit einer veralteten
/// Identität festgeschrieben wurde, taucht deshalb NIE wieder in ihrem Suchmuster auf: Der Favorit
/// zeigt auf eine Serie, die es unter diesem Namen nicht mehr gibt, ist damit unsichtbar — und
/// nichts holt ihn zurück.
///
/// **Was diese Datei NICHT abdeckt und warum:** Der Fall „ein Import beginnt und endet komplett
/// innerhalb des Migrationslaufs" lässt sich hier nicht deterministisch herstellen — die Migration
/// ist synchroner Aktor-Code ohne Unterbrechungspunkt, der Import läuft auf einem anderen Aktor.
/// Genau diese Verschachtelung deckt die Epoche der `ImportActivityRegistry` ab; ihre vier Fälle
/// sind in `ImportActivityGateTests` einzeln geprüft.
@MainActor
struct FavoriteMigrationImportWindowTests {
    private func makeContainer() throws -> ModelContainer {
        try ModelContainerFactory.makeInMemoryContainer()
    }

    private func insertLegacyFavorite(_ container: ModelContainer, streamID: String, sourceID: UUID) throws {
        let context = container.mainContext
        context.insert(FavoriteChannel(channelStreamID: streamID, sourceID: sourceID, kind: .series))
        try context.save()
    }

    private func favorites(_ container: ModelContainer) throws -> [FavoriteChannel] {
        try container.mainContext.fetch(FetchDescriptor<FavoriteChannel>())
    }

    private func episodeDTO(group: String?) -> CachedChannelDTO {
        CachedChannelDTO(
            streamID: "e1", name: "4 Blocks S01 E01", groupTitle: group, kind: .series,
            normalizedStreamKey: "key-e1", seriesKey: "4 blocks",
            seriesDisplayTitle: "4 Blocks", seasonNumber: 1, episodeNumber: 1
        )
    }

    /// **Der Kernfall.** Die Quelle benennt zwischen zwei Importen ihre Gruppe um — für den
    /// Anbieter eine Kleinigkeit, für die Favoriten-Identität ein anderer Schlüssel. Läuft die
    /// Migration im Import-Fenster, sieht sie noch den alten Bestand.
    ///
    /// Geprüft wird die **Nachbedingung**, nicht der Weg dorthin: Wenn der Import fertig ist, trägt
    /// der Favorit die Identität des NEUEN Bestands. Ob die Migration dafür wartet, abbricht oder
    /// sich später selbst korrigiert, lässt der Test offen.
    @Test func einLaufImImportFensterFriertKeineVeralteteIdentitaetEin() async throws {
        let container = try makeContainer()
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)
        let cache = ChannelCacheRepository.make(modelContainer: container)
        let repository = FavoriteRepository.make(modelContainer: container)

        // Erst-Import: die Folge liegt in „SERIE DE".
        try await cache.replaceChannels(sourceID: sourceID, [episodeDTO(group: "SERIE DE")])
        try insertLegacyFavorite(container, streamID: "e1", sourceID: sourceID)

        // Zweiter Import läuft. Der alte Bestand steht noch, der neue ist noch nicht geschrieben —
        // und genau jetzt kommt die Migration vorbei (Kaltstart-Task, Favoriten-Tab, Startseite).
        ImportActivityRegistry.shared.begin(sourceID: sourceID)
        _ = try? await repository.migrateLegacyEpisodeFavorites(sourceID: sourceID)

        // Der Import schreibt zu Ende: dieselbe Serie, neue Gruppenschreibweise.
        try await cache.replaceChannels(sourceID: sourceID, [episodeDTO(group: "Serien DE")])
        ImportActivityRegistry.shared.end(sourceID: sourceID)

        // Danach zieht der Import-Anker nach (in Produktion aus `SourceImporter`).
        _ = try await repository.migrateLegacyEpisodeFavorites(sourceID: sourceID)
        _ = try await repository.refreshMigratedSeriesFavorites(sourceID: sourceID)

        let rows = try favorites(container)
        #expect(rows.count == 1)
        #expect(rows[0].seriesKey == "4 blocks")
        #expect(
            rows[0].seriesGroupTitle == "Serien DE",
            "die Identität des neuen Bestands — sonst zeigt der Favorit dauerhaft ins Leere"
        )
        #expect(try await repository.isSeriesFavorite(
            sourceID: sourceID, groupTitle: "Serien DE", seriesKey: "4 blocks"
        ), "und er ist auf der Serienseite auch wirklich als gemerkt zu sehen")
    }

    /// Ohne laufenden Import bleibt alles, wie es war — die Sperre darf den Normalfall nicht
    /// verzögern oder überspringen.
    @Test func ohneImportLaeuftDieMigrationWieBisher() async throws {
        let container = try makeContainer()
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)
        let cache = ChannelCacheRepository.make(modelContainer: container)
        let repository = FavoriteRepository.make(modelContainer: container)

        try await cache.replaceChannels(sourceID: sourceID, [episodeDTO(group: "Serien DE")])
        try insertLegacyFavorite(container, streamID: "e1", sourceID: sourceID)

        #expect(try await repository.migrateLegacyEpisodeFavorites(sourceID: sourceID) == 1)
        #expect(try favorites(container)[0].seriesGroupTitle == "Serien DE")
    }

    /// **Der Fall ganz ohne Gleichzeitigkeit** — und der eigentliche Grund für den Rückverweis:
    /// Die Migration läuft sauber durch, und erst Tage später benennt der Anbieter die Gruppe um.
    /// Ohne Rückverweis wäre der Favorit ab da endgültig unsichtbar.
    @Test func eineSpaetereUmbenennungWirdNachgezogen() async throws {
        let container = try makeContainer()
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)
        let cache = ChannelCacheRepository.make(modelContainer: container)
        let repository = FavoriteRepository.make(modelContainer: container)

        try await cache.replaceChannels(sourceID: sourceID, [episodeDTO(group: "SERIE DE")])
        try insertLegacyFavorite(container, streamID: "e1", sourceID: sourceID)
        #expect(try await repository.migrateLegacyEpisodeFavorites(sourceID: sourceID) == 1)
        #expect(try favorites(container)[0].seriesGroupTitle == "SERIE DE")

        // Tage später: derselbe Titel, neue Gruppenschreibweise.
        try await cache.replaceChannels(sourceID: sourceID, [episodeDTO(group: "Serien DE")])
        #expect(try await repository.refreshMigratedSeriesFavorites(sourceID: sourceID) == 1)

        #expect(try favorites(container)[0].seriesGroupTitle == "Serien DE")
        #expect(try await repository.isSeriesFavorite(
            sourceID: sourceID, groupTitle: "Serien DE", seriesKey: "4 blocks"
        ))
    }

    /// Kein Dauerlauf: Ändert sich nichts, wird auch nichts geschrieben. Sonst schriebe jeder
    /// Bildschirmaufbau jede migrierte Zeile neu und erzeugte über iCloud endlose Aktualisierungen.
    @Test func unveraenderteZeilenWerdenNichtErneutGeschrieben() async throws {
        let container = try makeContainer()
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)
        let cache = ChannelCacheRepository.make(modelContainer: container)
        let repository = FavoriteRepository.make(modelContainer: container)

        try await cache.replaceChannels(sourceID: sourceID, [episodeDTO(group: "Serien DE")])
        try insertLegacyFavorite(container, streamID: "e1", sourceID: sourceID)

        #expect(try await repository.migrateLegacyEpisodeFavorites(sourceID: sourceID) == 1)
        #expect(try await repository.migrateLegacyEpisodeFavorites(sourceID: sourceID) == 0)
        #expect(try await repository.refreshMigratedSeriesFavorites(sourceID: sourceID) == 0)
        #expect(try await repository.refreshMigratedSeriesFavorites(sourceID: sourceID) == 0)
    }

    /// Eine Zeile, deren Herkunft sich nicht mehr auflösen lässt (Folge nicht mehr in der
    /// Playlist), bleibt unangetastet stehen — und zwar dauerhaft ruhig, nicht bei jedem Lauf neu.
    @Test func eineUnaufloesbareHerkunftBleibtRuhigLiegen() async throws {
        let container = try makeContainer()
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)
        let cache = ChannelCacheRepository.make(modelContainer: container)
        let repository = FavoriteRepository.make(modelContainer: container)

        try await cache.replaceChannels(sourceID: sourceID, [episodeDTO(group: "Serien DE")])
        try insertLegacyFavorite(container, streamID: "e1", sourceID: sourceID)
        #expect(try await repository.migrateLegacyEpisodeFavorites(sourceID: sourceID) == 1)

        // Die Folge verschwindet aus der Playlist.
        try await cache.replaceChannels(sourceID: sourceID, [])

        #expect(try await repository.refreshMigratedSeriesFavorites(sourceID: sourceID) == 0)
        #expect(try await repository.refreshMigratedSeriesFavorites(sourceID: sourceID) == 0)
        let row = try favorites(container)[0]
        #expect(row.seriesKey == "4 blocks", "der letzte bekannte Stand bleibt erhalten")
        #expect(row.seriesGroupTitle == "Serien DE")
    }

    /// Ein echter, per Stern gesetzter Serienfavorit trägt keinen Rückverweis — die Migration darf
    /// ihn nie anfassen, auch nicht, wenn sich sein Bestand ändert.
    @Test func einEchterSerienfavoritWirdNieAngefasst() async throws {
        let container = try makeContainer()
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)
        let cache = ChannelCacheRepository.make(modelContainer: container)
        let repository = FavoriteRepository.make(modelContainer: container)

        try await cache.replaceChannels(sourceID: sourceID, [episodeDTO(group: "SERIE DE")])
        try await repository.toggleSeries(
            sourceID: sourceID, groupTitle: "SERIE DE", seriesKey: "4 blocks"
        )
        try await cache.replaceChannels(sourceID: sourceID, [episodeDTO(group: "Serien DE")])

        #expect(try await repository.migrateLegacyEpisodeFavorites(sourceID: sourceID) == 0)
        #expect(try await repository.refreshMigratedSeriesFavorites(sourceID: sourceID) == 0)
        let row = try favorites(container)[0]
        #expect(row.migratedFromStreamID == nil)
        #expect(row.seriesGroupTitle == "SERIE DE", "unverändert — das ist ein anderes Thema")
    }

    /// **Der Mehrgeräte-Fall.** `FavoriteChannel` wandert über iCloud, `CachedChannel`
    /// ist gerätelokal. Gerät A hat aktualisiert und die neue Identität geschrieben; Gerät B öffnet
    /// die Favoriten mit seinem ALTEN Bestand. Es darf die Korrektur nicht zurückschreiben — sonst
    /// verschwände der Favorit auf A wieder, und das bei jedem Bildschirmaufbau erneut.
    ///
    /// Der Test bildet das mit einem Container ab: alter Bestand, aber die Zeile trägt bereits die
    /// neue Identität. Der Lesepfad-Auslöser darf nichts tun; erst ein Import zieht nach.
    @Test func einLesepfadSchreibtEineFremdeKorrekturNichtZurueck() async throws {
        let container = try makeContainer()
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)
        let cache = ChannelCacheRepository.make(modelContainer: container)
        let repository = FavoriteRepository.make(modelContainer: container)

        // Bestand dieses Geräts: die Folge liegt noch in der ALTEN Gruppe.
        try await cache.replaceChannels(sourceID: sourceID, [episodeDTO(group: "SERIE DE")])
        // Die gesyncte Zeile trägt bereits die Korrektur des anderen Geräts.
        let context = container.mainContext
        let favorite = FavoriteChannel(
            channelStreamID: "", sourceID: sourceID, kind: .series,
            seriesKey: "4 blocks", seriesGroupTitle: "Serien DE"
        )
        favorite.migratedFromStreamID = "e1"
        context.insert(favorite)
        try context.save()

        // Der Lesepfad-Auslöser (Stufe 1) fasst sie nicht an.
        #expect(try await repository.migrateLegacyEpisodeFavorites(sourceID: sourceID) == 0)
        #expect(try favorites(container)[0].seriesGroupTitle == "Serien DE", "keine Rückschreibung")

        // Erst wenn dieses Gerät selbst frische Anbieterdaten gesehen hat, darf es ändern.
        try await cache.replaceChannels(sourceID: sourceID, [episodeDTO(group: "Wieder anders")])
        #expect(try await repository.refreshMigratedSeriesFavorites(sourceID: sourceID) == 1)
        #expect(try favorites(container)[0].seriesGroupTitle == "Wieder anders")
    }

    /// **Dieselbe Folgen-URL in mehreren Gruppen.** Die Auflösung liefert dann mehrere
    /// Zeilen ohne feste Reihenfolge. Ist die gespeicherte Identität darunter, darf sie NICHT
    /// gegen eine der anderen getauscht werden — ein Playlist-Umbau würde sonst einen gültigen
    /// Favoriten in eine andere Gruppe umschreiben.
    @Test func eineNochGueltigeIdentitaetGewinntGegenDuplikate() async throws {
        let container = try makeContainer()
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)
        let cache = ChannelCacheRepository.make(modelContainer: container)
        let repository = FavoriteRepository.make(modelContainer: container)

        try await cache.replaceChannels(sourceID: sourceID, [episodeDTO(group: "Serien DE")])
        try insertLegacyFavorite(container, streamID: "e1", sourceID: sourceID)
        #expect(try await repository.migrateLegacyEpisodeFavorites(sourceID: sourceID) == 1)

        // Die Playlist führt dieselbe Folge jetzt zusätzlich in einer zweiten Gruppe.
        try await cache.replaceChannels(sourceID: sourceID, [
            episodeDTO(group: "Serien EN"), episodeDTO(group: "Serien DE")
        ])
        // Ohne diese Kontrolle prüfte der Test nichts: Würde der Import die zweite Zeile
        // wegwerfen, gäbe es gar keine Mehrdeutigkeit und der Test bestünde grundlos.
        #expect(
            try container.mainContext.fetchCount(FetchDescriptor<CachedChannel>()) == 2,
            "beide Gruppen-Zeilen liegen wirklich im Bestand"
        )

        #expect(try await repository.refreshMigratedSeriesFavorites(sourceID: sourceID) == 0)
        #expect(try favorites(container)[0].seriesGroupTitle == "Serien DE", "bleibt, wo er war")
    }

    /// Ist die gespeicherte Identität NICHT mehr dabei und die Auflösung mehrdeutig, wird nichts
    /// geschrieben — eine willkürliche Gruppenwahl in Nutzerdaten wäre schlimmer als ein Favorit,
    /// der stehen bleibt. Beim nächsten Import wird es erneut versucht.
    @Test func eineMehrdeutigeAufloesungSchreibtNichts() async throws {
        let container = try makeContainer()
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)
        let cache = ChannelCacheRepository.make(modelContainer: container)
        let repository = FavoriteRepository.make(modelContainer: container)

        try await cache.replaceChannels(sourceID: sourceID, [episodeDTO(group: "Serien DE")])
        try insertLegacyFavorite(container, streamID: "e1", sourceID: sourceID)
        #expect(try await repository.migrateLegacyEpisodeFavorites(sourceID: sourceID) == 1)

        // Die alte Gruppe verschwindet, dafür steht die Folge jetzt in ZWEI neuen.
        try await cache.replaceChannels(sourceID: sourceID, [
            episodeDTO(group: "Serien A"), episodeDTO(group: "Serien B")
        ])
        #expect(
            try container.mainContext.fetchCount(FetchDescriptor<CachedChannel>()) == 2,
            "die Mehrdeutigkeit besteht wirklich"
        )

        #expect(try await repository.refreshMigratedSeriesFavorites(sourceID: sourceID) == 0)
        #expect(try await repository.refreshMigratedSeriesFavorites(sourceID: sourceID) == 0)
        #expect(try favorites(container)[0].seriesGroupTitle == "Serien DE", "unverändert stehen")
    }

    /// Zwei Quellen stören sich nicht: Ein Import der einen darf die Migration der anderen nicht
    /// aussetzen. Sonst bliebe bei einem langen Import einer Nachbarquelle die Migration liegen,
    /// ohne dass es dafür einen Grund gäbe.
    @Test func einImportEinerAnderenQuelleHaeltNichtAuf() async throws {
        let container = try makeContainer()
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)
        let otherSourceID = UUID()
        try seedSource(sourceID: otherSourceID, in: container)
        let cache = ChannelCacheRepository.make(modelContainer: container)
        let repository = FavoriteRepository.make(modelContainer: container)

        try await cache.replaceChannels(sourceID: sourceID, [episodeDTO(group: "Serien DE")])
        try insertLegacyFavorite(container, streamID: "e1", sourceID: sourceID)

        ImportActivityRegistry.shared.begin(sourceID: otherSourceID)
        let migrated = try await repository.migrateLegacyEpisodeFavorites(sourceID: sourceID)
        ImportActivityRegistry.shared.end(sourceID: otherSourceID)

        #expect(migrated == 1)
        #expect(try favorites(container)[0].seriesGroupTitle == "Serien DE")
    }
}
