import Testing
import Foundation
import SwiftData
import IPTVModels
@testable import IPTVSync

/// B-463: Quellengebundene M3U-Serienfavoriten — ein Favorit referenziert eine Serie innerhalb
/// einer Quelle über `(sourceID, kind .series, seriesGroupTitle, seriesKey)` statt einer
/// Episoden-`streamID`. Schreibseite duplikat-tolerant wie der Kanal-Bestand; Leseseite löst
/// über das `CachedSeries`-Verzeichnis auf (B-463).
@Suite struct SeriesFavoriteTests {
    private func makeEpisode(
        _ streamID: String, name: String, group: String? = "Serien DE",
        seriesKey: String, displayTitle: String, season: Int = 1, episode: Int = 1
    ) -> CachedChannelDTO {
        CachedChannelDTO(
            streamID: streamID, name: name, logoURL: "http://logo/\(streamID).png",
            groupTitle: group, kind: .series,
            normalizedStreamKey: "key-\(streamID)",
            seriesKey: seriesKey, seriesDisplayTitle: displayTitle,
            seasonNumber: season, episodeNumber: episode
        )
    }

    // MARK: - Schreibseite (FavoriteRepository)

    @Test func toggleSeriesAddsAndRemoves() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repo = FavoriteRepository.make(modelContainer: container)
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)

        let added = try await repo.toggleSeries(
            sourceID: sourceID, groupTitle: "Serien DE", seriesKey: "the walking dead"
        )
        #expect(added)
        #expect(try await repo.isSeriesFavorite(
            sourceID: sourceID, groupTitle: "Serien DE", seriesKey: "the walking dead"
        ))

        let removed = try await repo.toggleSeries(
            sourceID: sourceID, groupTitle: "Serien DE", seriesKey: "the walking dead"
        )
        #expect(!removed)
        #expect(try await !repo.isSeriesFavorite(
            sourceID: sourceID, groupTitle: "Serien DE", seriesKey: "the walking dead"
        ))
    }

    @Test func seriesIdentityIsScopedByGroupAndKey() async throws {
        // Sprach-/Qualitätsvarianten: derselbe Schlüssel in zwei Gruppen sind ZWEI Favoriten;
        // zwei Schlüssel in einer Gruppe ebenso — nichts kollidiert über die leere streamID.
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repo = FavoriteRepository.make(modelContainer: container)
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)

        try await repo.toggleSeries(sourceID: sourceID, groupTitle: "Serien DE", seriesKey: "dark")
        try await repo.toggleSeries(sourceID: sourceID, groupTitle: "Serien EN", seriesKey: "dark")
        try await repo.toggleSeries(sourceID: sourceID, groupTitle: "Serien DE", seriesKey: "the wire")

        #expect(try await repo.isSeriesFavorite(sourceID: sourceID, groupTitle: "Serien DE", seriesKey: "dark"))
        #expect(try await repo.isSeriesFavorite(sourceID: sourceID, groupTitle: "Serien EN", seriesKey: "dark"))

        // Eine Variante entfernen lässt die andere stehen.
        try await repo.toggleSeries(sourceID: sourceID, groupTitle: "Serien DE", seriesKey: "dark")
        #expect(try await !repo.isSeriesFavorite(sourceID: sourceID, groupTitle: "Serien DE", seriesKey: "dark"))
        #expect(try await repo.isSeriesFavorite(sourceID: sourceID, groupTitle: "Serien EN", seriesKey: "dark"))
        #expect(try await repo.isSeriesFavorite(sourceID: sourceID, groupTitle: "Serien DE", seriesKey: "the wire"))
    }

    @Test func toggleSeriesRemovesCloudKitDuplicates() async throws {
        // CloudKit kann Duplikate erzeugen (kein @Attribute(.unique) auf synced Modellen) —
        // Entfernen räumt ALLE Treffer der Serien-Identität.
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repo = FavoriteRepository.make(modelContainer: container)
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)

        try await repo.toggleSeries(sourceID: sourceID, groupTitle: "Serien DE", seriesKey: "dark")
        try await repo.insertForTest(FavoriteChannel(
            channelStreamID: "", sourceID: sourceID, kind: .series,
            seriesKey: "dark", seriesGroupTitle: "Serien DE"
        ))

        let removed = try await repo.toggleSeries(
            sourceID: sourceID, groupTitle: "Serien DE", seriesKey: "dark"
        )
        #expect(!removed)
        #expect(try await !repo.isSeriesFavorite(
            sourceID: sourceID, groupTitle: "Serien DE", seriesKey: "dark"
        ))
    }

    @Test func seriesFavoritesDoNotAffectChannelFavorites() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repo = FavoriteRepository.make(modelContainer: container)
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)

        try await repo.toggle(channelStreamID: "42", sourceID: sourceID, kind: .series)
        try await repo.toggleSeries(sourceID: sourceID, groupTitle: "Serien DE", seriesKey: "dark")

        // Serien-Favorit entfernen — der Xtream-Serienfavorit (echte streamID) bleibt.
        try await repo.toggleSeries(sourceID: sourceID, groupTitle: "Serien DE", seriesKey: "dark")
        #expect(try await repo.isFavorite(channelStreamID: "42", sourceID: sourceID, kind: .series))
        // Und umgekehrt: Kanal-Favorit entfernen lässt einen Serien-Favoriten unangetastet.
        try await repo.toggleSeries(sourceID: sourceID, groupTitle: "Serien DE", seriesKey: "dark")
        try await repo.toggle(channelStreamID: "42", sourceID: sourceID, kind: .series)
        #expect(try await repo.isSeriesFavorite(
            sourceID: sourceID, groupTitle: "Serien DE", seriesKey: "dark"
        ))
    }

    // MARK: - Leseseite (Auflösung über das Serien-Verzeichnis)

    @Test func favoriteSeriesSnapshotsResolveInFavoriteOrder() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let cache = ChannelCacheRepository.make(modelContainer: container)
        let favorites = FavoriteRepository.make(modelContainer: container)
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)

        try await cache.replaceChannels(sourceID: sourceID, [
            makeEpisode("e1", name: "Dark S01E01", seriesKey: "dark", displayTitle: "Dark"),
            makeEpisode("e2", name: "The Wire S01E01", seriesKey: "the wire", displayTitle: "The Wire")
        ])
        try await favorites.toggleSeries(sourceID: sourceID, groupTitle: "Serien DE", seriesKey: "dark")
        try await favorites.toggleSeries(sourceID: sourceID, groupTitle: "Serien DE", seriesKey: "the wire")

        let resolved = try await cache.favoriteSeriesSnapshots(sourceIDs: [sourceID])
        // „Zuletzt favorisiert zuerst" — wie der bestehende Favoriten-Strom.
        #expect(resolved.map(\.displayTitle) == ["The Wire", "Dark"])
        #expect(resolved.map(\.seriesKey) == ["the wire", "dark"])
        #expect(resolved.first?.episodeCount == 1)
    }

    @Test func unresolvableSeriesFavoriteIsSkipped() async throws {
        // Serie aus der Playlist verschwunden (oder Fremdquelle): Favorit bleibt gespeichert,
        // fällt aber still aus der Anzeige — Verhalten wie tote Kanal-Favoriten.
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let cache = ChannelCacheRepository.make(modelContainer: container)
        let favorites = FavoriteRepository.make(modelContainer: container)
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)

        try await cache.replaceChannels(sourceID: sourceID, [
            makeEpisode("e1", name: "Dark S01E01", seriesKey: "dark", displayTitle: "Dark")
        ])
        try await favorites.toggleSeries(sourceID: sourceID, groupTitle: "Serien DE", seriesKey: "dark")
        try await favorites.toggleSeries(sourceID: sourceID, groupTitle: "Serien DE", seriesKey: "gibt es nicht")
        // Die Fremdquelle EXISTIERT (seit B-731 legt das Repository nur fuer eine vorhandene
        // Quelle an) — sie steht hier nur nicht im abgefragten Satz. Genau das ist der Fall,
        // den dieser Test meint: ein gueltiger Favorit einer ANDEREN Quelle.
        let fremdeQuelle = UUID()
        try seedSource(sourceID: fremdeQuelle, in: container)
        try await favorites.toggleSeries(sourceID: fremdeQuelle, groupTitle: "Serien DE", seriesKey: "dark")

        let resolved = try await cache.favoriteSeriesSnapshots(sourceIDs: [sourceID])
        #expect(resolved.map(\.seriesKey) == ["dark"])
    }

    @Test func sourceHiddenSeriesFavoriteIsSkipped() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let cache = ChannelCacheRepository.make(modelContainer: container)
        let favorites = FavoriteRepository.make(modelContainer: container)
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)

        try await cache.replaceChannels(sourceID: sourceID, [
            makeEpisode("visible", name: "Dark S01E01", group: "# Serien", seriesKey: "dark", displayTitle: "Dark"),
            makeEpisode("hidden", name: "Lost S01E01", group: "## Provider", seriesKey: "lost", displayTitle: "Lost"),
            makeEpisode("hidden-many", name: "Oz S01E01", group: "#### Provider", seriesKey: "oz", displayTitle: "Oz")
        ])
        try await favorites.toggleSeries(sourceID: sourceID, groupTitle: "# Serien", seriesKey: "dark")
        try await favorites.toggleSeries(sourceID: sourceID, groupTitle: "## Provider", seriesKey: "lost")
        try await favorites.toggleSeries(sourceID: sourceID, groupTitle: "#### Provider", seriesKey: "oz")

        let resolved = try await cache.favoriteSeriesSnapshots(sourceIDs: [sourceID])
        #expect(resolved.map(\.seriesKey) == ["dark"])
    }

    // MARK: - Gruppen-Scope in der Karten-Identität + Leer-Gruppen-Fold

    @Test func snapshotIDDistinguishesGroupsOfSameSeriesKey() {
        // Sprach-/Qualitätsvarianten derselben Serie sind getrennte Karten — auch ihre
        // `Identifiable`-IDs müssen sich unterscheiden, sonst kollidieren sie im Favoriten-Grid.
        let sourceID = UUID()
        let german = CachedSeriesSnapshot(
            sourceID: sourceID, groupTitle: "Serien DE", seriesKey: "dark",
            displayTitle: "Dark", logoURL: nil, episodeCount: 1
        )
        let english = CachedSeriesSnapshot(
            sourceID: sourceID, groupTitle: "Serien EN", seriesKey: "dark",
            displayTitle: "Dark", logoURL: nil, episodeCount: 1
        )
        #expect(german.id != english.id)
    }

    @Test func emptyGroupTitleFoldsIntoNilBucketIdentity() async throws {
        // Legacy-Fall: das Verzeichnis behandelt leere Alt-Gruppentitel als nil-Bucket — der
        // Favorit muss dieselbe Fold-Regel anwenden, sonst zeigen Detail-Stern (Snapshot mit "")
        // und Grid (Screen mit nil) verschiedene Zustände für DIESELBE Serie.
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repo = FavoriteRepository.make(modelContainer: container)
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)

        try await repo.toggleSeries(sourceID: sourceID, groupTitle: "", seriesKey: "dark")
        #expect(try await repo.isSeriesFavorite(sourceID: sourceID, groupTitle: nil, seriesKey: "dark"))

        // Entfernen über die nil-Form räumt auch den mit "" gesetzten Favoriten.
        try await repo.toggleSeries(sourceID: sourceID, groupTitle: nil, seriesKey: "dark")
        #expect(try await !repo.isSeriesFavorite(sourceID: sourceID, groupTitle: "", seriesKey: "dark"))
    }

    @Test func emptyGroupFavoriteResolvesNilBucketDirectoryRow() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let cache = ChannelCacheRepository.make(modelContainer: container)
        let favorites = FavoriteRepository.make(modelContainer: container)
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)

        try await cache.replaceChannels(sourceID: sourceID, [
            makeEpisode("e1", name: "Dark S01E01", group: nil, seriesKey: "dark", displayTitle: "Dark")
        ])
        try await favorites.toggleSeries(sourceID: sourceID, groupTitle: "", seriesKey: "dark")

        let resolved = try await cache.favoriteSeriesSnapshots(sourceIDs: [sourceID])
        #expect(resolved.map(\.seriesKey) == ["dark"])
    }

    @Test func publicHealAPIBuildsDirectoryForLegacyStore() async throws {
        // Der Home-Favoriten-Pfad löst Serien synchron über eigene
        // Punkt-Lookups auf — er braucht eine öffentliche Heil-API, die er vorab anstößt,
        // damit gesyncte Favoriten auch dort auf Alt-Cache-Geräten sofort auflösen.
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let cache = ChannelCacheRepository.make(modelContainer: container)
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)

        let context = ModelContext(container)
        context.insert(CachedChannel(
            streamID: "e1", name: "Dark S01 E01", logoURL: nil, groupTitle: "Serien DE",
            kind: .series, sourceID: sourceID, normalizedStreamKey: "key-e1", importOrder: 0
        ))
        try context.save()

        try await cache.healSeriesDirectoryIfNeeded(sourceIDs: [sourceID])

        // Nach der Heilung existiert die Verzeichnis-Zeile mit korrekter Ableitung.
        let series = try await cache.series(sourceID: sourceID, groupTitle: "Serien DE", limit: 10)
        #expect(series.map(\.seriesKey) == ["dark"])
    }

    @Test func favoriteLookupDoesNotHealWithoutSeriesFavorites() async throws {
        // Ursprünglich: Ohne Serienfavoriten durfte der Lookup keine
        // Heilung anstoßen. Seit B-615 heilt er GAR NICHT mehr — dieser Fall bleibt als
        // Fixture erhalten, weil er den teuersten Weg abdeckt (Alt-Bestand, Kanal-Favorit
        // derselben Quelle), auf dem ein zurückkehrender Voll-Scan zuerst auffiele.
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let cache = ChannelCacheRepository.make(modelContainer: container)
        let favorites = FavoriteRepository.make(modelContainer: container)
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)

        let context = ModelContext(container)
        context.insert(CachedChannel(
            streamID: "e1", name: "Dark S01 E01", logoURL: nil, groupTitle: "Serien DE",
            kind: .series, sourceID: sourceID, normalizedStreamKey: "key-e1", importOrder: 0
        ))
        try context.save()
        // Ein KANAL-Favorit existiert — aber kein Serienfavorit.
        try await favorites.toggle(channelStreamID: "42", sourceID: sourceID, kind: .series)

        let resolved = try await cache.favoriteSeriesSnapshots(sourceIDs: [sourceID])
        #expect(resolved.isEmpty)

        // Das Verzeichnis blieb unangetastet (keine Heilung gelaufen).
        let directoryRows = try context.fetchCount(FetchDescriptor<CachedSeries>(
            predicate: #Predicate { $0.sourceID == sourceID }
        ))
        #expect(directoryRows == 0)
    }

    @Test func snapshotIDAvoidsDelimiterCollisions() {
        // Playlist-Gruppennamen können `|` enthalten — die ID darf
        // Gruppe „A|B" + Serie „c" nicht mit Gruppe „A" + Serie „b|c" verschmelzen.
        let sourceID = UUID()
        let first = CachedSeriesSnapshot(
            sourceID: sourceID, groupTitle: "a|b", seriesKey: "c",
            displayTitle: "C", logoURL: nil, episodeCount: 1
        )
        let second = CachedSeriesSnapshot(
            sourceID: sourceID, groupTitle: "a", seriesKey: "b|c",
            displayTitle: "C", logoURL: nil, episodeCount: 1
        )
        #expect(first.id != second.id)
    }

    @Test func nilGroupBucketResolves() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let cache = ChannelCacheRepository.make(modelContainer: container)
        let favorites = FavoriteRepository.make(modelContainer: container)
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)

        try await cache.replaceChannels(sourceID: sourceID, [
            makeEpisode("e1", name: "Dark S01E01", group: nil, seriesKey: "dark", displayTitle: "Dark")
        ])
        try await favorites.toggleSeries(sourceID: sourceID, groupTitle: nil, seriesKey: "dark")

        let resolved = try await cache.favoriteSeriesSnapshots(sourceIDs: [sourceID])
        #expect(resolved.map(\.seriesKey) == ["dark"])
        #expect(resolved.first?.groupTitle == nil)
    }
}
