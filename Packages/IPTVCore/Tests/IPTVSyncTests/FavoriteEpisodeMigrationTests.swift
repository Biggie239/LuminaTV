import Foundation
import SwiftData
import Testing
import IPTVModels
@testable import IPTVSync

/// B-590: Episoden-Favoriten werden einmalig in die Serien-Form umgeschrieben. Die Tests decken
/// ausdrücklich die Eigenschaften ab, an denen der ANZEIGE-Ansatz (erster Anlauf, PR #213)
/// gescheitert ist — plus die CloudKit-Eigenschaften, die den Schreibweg tragen.
@MainActor
struct FavoriteEpisodeMigrationTests {
    private func makeContainer() throws -> ModelContainer {
        try ModelContainerFactory.makeInMemoryContainer()
    }

    /// Eine M3U-Episode im Kanal-Cache: trägt seit B-425 einen `seriesKey`.
    private func insertEpisode(
        _ container: ModelContainer, streamID: String, sourceID: UUID,
        group: String? = "SERIE DE", seriesKey: String? = "4 blocks"
    ) throws {
        let context = container.mainContext
        context.insert(CachedChannel(
            streamID: streamID, name: "4 Blocks S01 E01", groupTitle: group,
            kind: .series, sourceID: sourceID, seriesKey: seriesKey
        ))
        try context.save()
    }

    /// Ein Alt-Favorit auf eine einzelne Folge — so, wie ihn die frühere Suche anlegte.
    @discardableResult
    private func insertEpisodeFavorite(
        _ container: ModelContainer, streamID: String, sourceID: UUID
    ) throws -> FavoriteChannel {
        let context = container.mainContext
        let favorite = FavoriteChannel(
            channelStreamID: streamID, sourceID: sourceID, kind: .series
        )
        context.insert(favorite)
        try context.save()
        return favorite
    }

    private func favorites(_ container: ModelContainer) throws -> [FavoriteChannel] {
        try container.mainContext.fetch(FetchDescriptor<FavoriteChannel>())
    }

    // MARK: - Der Kern

    @Test func schreibtEpisodenFavoritInDieSerienForm() async throws {
        let container = try makeContainer()
        let sourceID = UUID()
        try insertEpisode(container, streamID: "e1", sourceID: sourceID)
        let before = try insertEpisodeFavorite(container, streamID: "e1", sourceID: sourceID)
        let addedAt = before.addedAt

        let repository = FavoriteRepository.make(modelContainer: container)
        let migrated = try await repository.migrateLegacyEpisodeFavorites(sourceID: sourceID)

        #expect(migrated == 1)
        let rows = try favorites(container)
        #expect(rows.count == 1, "es wird ergänzt, nicht neu angelegt")
        #expect(rows[0].seriesKey == "4 blocks")
        #expect(rows[0].seriesGroupTitle == "SERIE DE")
        // Leer wie bei einem über `toggleSeries` angelegten Serien-Favoriten — sonst fände die
        // Zeile über die Stream-ID weiterhin ihren Kanal und erschiene doppelt.
        #expect(rows[0].channelStreamID.isEmpty)
        // Reihenfolge „zuletzt favorisiert" darf sich nicht verschieben.
        #expect(rows[0].addedAt == addedAt)
    }

    /// Genau der Fall, der den Anzeige-Ansatz zu Fall brachte: Nach der Migration erkennt der
    /// Stern auf der Serienseite den Favoriten — vorher sah er nur Zeilen MIT `seriesKey`.
    @Test func serienSternErkenntDenFavoritenDanach() async throws {
        let container = try makeContainer()
        let sourceID = UUID()
        try insertEpisode(container, streamID: "e1", sourceID: sourceID)
        try insertEpisodeFavorite(container, streamID: "e1", sourceID: sourceID)

        let repository = FavoriteRepository.make(modelContainer: container)
        let vorher = try await repository.isSeriesFavorite(
            sourceID: sourceID, groupTitle: "SERIE DE", seriesKey: "4 blocks"
        )
        try await repository.migrateLegacyEpisodeFavorites(sourceID: sourceID)
        let nachher = try await repository.isSeriesFavorite(
            sourceID: sourceID, groupTitle: "SERIE DE", seriesKey: "4 blocks"
        )

        #expect(vorher == false)
        #expect(nachher == true)
    }

    /// Zweiter gescheiterter Fall: Entfernen muss ALLE Zeilen der Serie treffen, sonst kommt die
    /// Karte sofort zurück. Drei gemerkte Folgen ergeben drei Zeilen gleicher Identität — die
    /// bestehende Duplikat-Toleranz trägt das, `toggleSeries` räumt sie gemeinsam ab.
    @Test func mehrereFolgenWerdenAlleMigriertUndGemeinsamEntfernt() async throws {
        let container = try makeContainer()
        let sourceID = UUID()
        for index in 1...3 {
            try insertEpisode(container, streamID: "e\(index)", sourceID: sourceID)
            try insertEpisodeFavorite(container, streamID: "e\(index)", sourceID: sourceID)
        }

        let repository = FavoriteRepository.make(modelContainer: container)
        #expect(try await repository.migrateLegacyEpisodeFavorites(sourceID: sourceID) == 3)
        #expect(try favorites(container).allSatisfy { $0.seriesKey == "4 blocks" })

        let stillFavorite = try await repository.toggleSeries(
            sourceID: sourceID, groupTitle: "SERIE DE", seriesKey: "4 blocks"
        )
        #expect(stillFavorite == false)
        #expect(try favorites(container).isEmpty, "Entfernen muss alle drei treffen")
    }

    // MARK: - Was NICHT angetastet wird

    /// Produktentscheid des Users: Zeilen ohne auflösbare Serie bleiben stehen — nie löschen.
    @Test func unaufloesbareZeileBleibtUnveraendert() async throws {
        let container = try makeContainer()
        let sourceID = UUID()
        // KEIN Kanal im Cache — die Folge steht nicht mehr in der Playlist.
        try insertEpisodeFavorite(container, streamID: "verwaist", sourceID: sourceID)

        let repository = FavoriteRepository.make(modelContainer: container)
        #expect(try await repository.migrateLegacyEpisodeFavorites(sourceID: sourceID) == 0)

        let rows = try favorites(container)
        #expect(rows.count == 1)
        #expect(rows[0].seriesKey == nil)
        #expect(rows[0].channelStreamID == "verwaist")
    }

    /// Xtream-Serienfavoriten haben dieselbe Form, ihr Kanal trägt aber keinen `seriesKey` — die
    /// Auflösung unterscheidet sie, ohne dass die Quellenart abgefragt werden muss.
    @Test func xtreamSerienFavoritBleibtUnveraendert() async throws {
        let container = try makeContainer()
        let sourceID = UUID()
        try insertEpisode(container, streamID: "x1", sourceID: sourceID, group: nil, seriesKey: nil)
        try insertEpisodeFavorite(container, streamID: "x1", sourceID: sourceID)

        let repository = FavoriteRepository.make(modelContainer: container)
        #expect(try await repository.migrateLegacyEpisodeFavorites(sourceID: sourceID) == 0)
        #expect(try favorites(container)[0].channelStreamID == "x1")
    }

    @Test func fremdeQuellenBleibenUnberuehrt() async throws {
        let container = try makeContainer()
        let mine = UUID()
        let other = UUID()
        try insertEpisode(container, streamID: "e1", sourceID: other)
        try insertEpisodeFavorite(container, streamID: "e1", sourceID: other)

        let repository = FavoriteRepository.make(modelContainer: container)
        #expect(try await repository.migrateLegacyEpisodeFavorites(sourceID: mine) == 0)
        #expect(try favorites(container)[0].seriesKey == nil)
    }

    // MARK: - Wiederholbarkeit (statt Versionsstempel)

    /// Der Grund, warum es KEINEN „schon gelaufen"-Stempel gibt: CloudKit kann Alt-Zeilen später
    /// nachliefern. Ein zweiter Lauf muss deshalb folgenlos bleiben — und ein danach
    /// eintreffender Nachzügler trotzdem migriert werden.
    @Test func zweiterLaufIstFolgenlosUndNachzueglerWerdenErfasst() async throws {
        let container = try makeContainer()
        let sourceID = UUID()
        try insertEpisode(container, streamID: "e1", sourceID: sourceID)
        try insertEpisodeFavorite(container, streamID: "e1", sourceID: sourceID)

        let repository = FavoriteRepository.make(modelContainer: container)
        #expect(try await repository.migrateLegacyEpisodeFavorites(sourceID: sourceID) == 1)
        #expect(try await repository.migrateLegacyEpisodeFavorites(sourceID: sourceID) == 0)

        // Jetzt trifft per Sync eine weitere Alt-Zeile ein.
        try insertEpisode(container, streamID: "e2", sourceID: sourceID)
        try insertEpisodeFavorite(container, streamID: "e2", sourceID: sourceID)

        #expect(try await repository.migrateLegacyEpisodeFavorites(sourceID: sourceID) == 1)
        #expect(try favorites(container).allSatisfy { $0.seriesKey == "4 blocks" })
    }

    /// Leergruppen-Fold: Bestandszeilen können `""` statt `nil` tragen — die Migration muss in
    /// denselben Bucket schreiben, den `toggleSeries` und die Anzeige verwenden.
    @Test func leereGruppeLandetImOhneGruppeBucket() async throws {
        let container = try makeContainer()
        let sourceID = UUID()
        try insertEpisode(container, streamID: "e1", sourceID: sourceID, group: "")
        try insertEpisodeFavorite(container, streamID: "e1", sourceID: sourceID)

        let repository = FavoriteRepository.make(modelContainer: container)
        try await repository.migrateLegacyEpisodeFavorites(sourceID: sourceID)

        #expect(try favorites(container)[0].seriesGroupTitle == nil)
        #expect(try await repository.isSeriesFavorite(
            sourceID: sourceID, groupTitle: nil, seriesKey: "4 blocks"
        ))
    }

    @Test func umschreibungWirftWennDieSperreZwischenPruefungUndSpeichernZufaellt() async throws {
        let container = try makeContainer()
        let sourceID = UUID()
        try insertEpisode(container, streamID: "e1", sourceID: sourceID)
        try insertEpisodeFavorite(container, streamID: "e1", sourceID: sourceID)
        let gate = ActivityQuiesce()
        let repository = FavoriteRepository.make(modelContainer: container)

        await ActivityQuiesce.$current.withValue(gate) {
            await FavoriteMigrationResetProbe.$afterStartCheck.withValue(
                { gate.engage() },
                operation: {
                    await #expect(throws: ActivityQuiesced.self) {
                        _ = try await repository.migrateLegacyEpisodeFavorites(sourceID: sourceID)
                    }
                }
            )
        }

        let rows = try favorites(container)
        #expect(rows[0].seriesKey == nil)
        #expect(rows[0].channelStreamID == "e1")
    }

    @Test func resetSperreSchreibtNichtUndStempeltNichtFertig() async throws {
        let container = try makeContainer()
        let sourceID = UUID()
        try insertEpisode(container, streamID: "e1", sourceID: sourceID)
        try insertEpisodeFavorite(container, streamID: "e1", sourceID: sourceID)
        let gate = ActivityQuiesce()
        gate.engage()
        let repository = FavoriteRepository.make(modelContainer: container)
        let migrated = try await ActivityQuiesce.$current.withValue(gate) {
            try await repository.migrateLegacyEpisodeFavorites(sourceID: sourceID)
        }
        #expect(migrated == 0)
        let rows = try favorites(container)
        #expect(rows[0].seriesKey == nil)
        #expect(!rows[0].channelStreamID.isEmpty)
    }
}
