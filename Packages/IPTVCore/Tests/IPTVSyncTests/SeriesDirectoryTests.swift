import Testing
import Foundation
import SwiftData
import IPTVModels
@testable import IPTVSync

/// Tests für das Serien-Verzeichnis (B-425): `replaceChannels` pflegt `CachedSeries` aus den
/// M3U-`.series`-DTOs mit (eine Zeile pro Serie statt pro Episode), die Gruppen-Zähler zählen
/// für `.series` SERIEN statt Episoden, und die Lese-API liefert Serien-Fenster, Staffeln und
/// sortierte Episoden. Selbstheilung für Bestands-Installationen (Kanäle ohne `seriesKey`)
/// inklusive.
@Suite struct SeriesDirectoryTests {
    private func makeEpisode(
        _ streamID: String, name: String, group: String? = "Serien Top",
        seriesKey: String? = nil, displayTitle: String? = nil,
        season: Int? = nil, episode: Int? = nil
    ) -> CachedChannelDTO {
        CachedChannelDTO(
            streamID: streamID, name: name, logoURL: "http://logo/\(streamID).png",
            groupTitle: group, kind: .series,
            normalizedStreamKey: "key-\(streamID)",
            seriesKey: seriesKey, seriesDisplayTitle: displayTitle,
            seasonNumber: season, episodeNumber: episode
        )
    }

    @Test func replaceChannelsBuildsSeriesDirectory() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repo = ChannelCacheRepository.make(modelContainer: container)
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)

        try await repo.replaceChannels(sourceID: sourceID, [
            makeEpisode("e1", name: "Show A S01E01", seriesKey: "show a",
                        displayTitle: "Show A", season: 1, episode: 1),
            makeEpisode("e2", name: "Show A S01E02", seriesKey: "show a",
                        displayTitle: "Show A", season: 1, episode: 2),
            makeEpisode("e3", name: "Show A S02E01", seriesKey: "show a",
                        displayTitle: "Show A", season: 2, episode: 1),
            makeEpisode("e4", name: "Show B S01E01", seriesKey: "show b",
                        displayTitle: "Show B", season: 1, episode: 1),
            CachedChannelDTO(streamID: "v1", name: "Ein Film", groupTitle: "Filme", kind: .vod)
        ])

        let series = try await repo.series(sourceID: sourceID, groupTitle: "Serien Top", limit: 10)
        #expect(series.count == 2)
        #expect(series[0].displayTitle == "Show A")
        #expect(series[0].seriesKey == "show a")
        #expect(series[0].episodeCount == 3)
        #expect(series[0].logoURL == "http://logo/e1.png")
        #expect(series[1].displayTitle == "Show B")
        #expect(series[1].episodeCount == 1)
    }

    @Test func seriesGroupCountsCountSeriesNotEpisodes() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repo = ChannelCacheRepository.make(modelContainer: container)
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)

        try await repo.replaceChannels(sourceID: sourceID, kind: .series, [
            makeEpisode("e1", name: "Show A S01E01", seriesKey: "show a",
                        displayTitle: "Show A", season: 1, episode: 1),
            makeEpisode("e2", name: "Show A S01E02", seriesKey: "show a",
                        displayTitle: "Show A", season: 1, episode: 2),
            makeEpisode("e3", name: "Show B S01E01", seriesKey: "show b", displayTitle: "Show B", season: 1, episode: 1)
        ])

        let groups = try await repo.groups(sourceIDs: [sourceID], kind: .series, locks: .off)
        #expect(groups == [ChannelGroupSummary(sourceID: sourceID, groupTitle: "Serien Top", channelCount: 2)])
    }

    @Test func xtreamSeriesWithoutSeriesKeyStayPerRow() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repo = ChannelCacheRepository.make(modelContainer: container)
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)

        // Xtream: 1 Zeile = 1 Serie, kein seriesKey, kein normalizedStreamKey.
        try await repo.replaceChannels(sourceID: sourceID, kind: .series, [
            CachedChannelDTO(streamID: "x1", name: "Serie Eins", groupTitle: "Drama", kind: .series),
            CachedChannelDTO(streamID: "x2", name: "Serie Zwei", groupTitle: "Drama", kind: .series)
        ])

        let series = try await repo.series(sourceID: sourceID, groupTitle: "Drama", limit: 10)
        #expect(series.isEmpty)

        let groups = try await repo.groups(sourceIDs: [sourceID], kind: .series, locks: .off)
        #expect(groups == [ChannelGroupSummary(sourceID: sourceID, groupTitle: "Drama", channelCount: 2)])
    }

    @Test func seriesWindowPaginatesSortedByDisplayTitle() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repo = ChannelCacheRepository.make(modelContainer: container)
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)

        try await repo.replaceChannels(sourceID: sourceID, [
            makeEpisode("c1", name: "Charlie S01E01", seriesKey: "charlie",
                        displayTitle: "Charlie", season: 1, episode: 1),
            makeEpisode("a1", name: "Alpha S01E01", seriesKey: "alpha", displayTitle: "Alpha", season: 1, episode: 1),
            makeEpisode("b1", name: "Bravo S01E01", seriesKey: "bravo", displayTitle: "Bravo", season: 1, episode: 1)
        ])

        let firstPage = try await repo.series(sourceID: sourceID, groupTitle: "Serien Top", limit: 2)
        #expect(firstPage.map(\.displayTitle) == ["Alpha", "Bravo"])
        let secondPage = try await repo.series(sourceID: sourceID, groupTitle: "Serien Top", limit: 2, offset: 2)
        #expect(secondPage.map(\.displayTitle) == ["Charlie"])
    }

    @Test func episodesSortedBySeasonThenEpisodeAndFilterableBySeason() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repo = ChannelCacheRepository.make(modelContainer: container)
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)

        try await repo.replaceChannels(sourceID: sourceID, [
            makeEpisode("e3", name: "Show A S02E01", seriesKey: "show a",
                        displayTitle: "Show A", season: 2, episode: 1),
            makeEpisode("e2", name: "Show A S01E02", seriesKey: "show a",
                        displayTitle: "Show A", season: 1, episode: 2),
            makeEpisode("e1", name: "Show A S01E01", seriesKey: "show a", displayTitle: "Show A", season: 1, episode: 1)
        ])

        let all = try await repo.seriesEpisodes(
            sourceID: sourceID, seriesKey: "show a", groupTitle: "Serien Top", seasonNumber: nil
        )
        #expect(all.map(\.streamID) == ["e1", "e2", "e3"])

        let seasonOne = try await repo.seriesEpisodes(
            sourceID: sourceID, seriesKey: "show a", groupTitle: "Serien Top", seasonNumber: 1
        )
        #expect(seasonOne.map(\.streamID) == ["e1", "e2"])

        let seasons = try await repo.seriesSeasonNumbers(
            sourceID: sourceID, seriesKey: "show a", groupTitle: "Serien Top"
        )
        #expect(seasons == [1, 2])
    }

    /// Bestands-Installation VOR dem B-425-Schema-Ausbau: M3U-`.series`-Kanäle ohne `seriesKey`
    /// (erkennbar am gesetzten `normalizedStreamKey`), keine Verzeichnis-Zeilen, Gruppen-Zähler
    /// = Episoden, kein Ableitungs-Stempel. Direkt geseedet statt über `replaceChannels` —
    /// das würde seit B-503 die aktuelle Version stempeln und wäre kein Legacy-Zustand mehr.
    private func seedPreB425LegacyStore(container: ModelContainer, sourceID: UUID) throws {
        let context = ModelContext(container)
        let episodes = [("o1", "Old Show S01E02"), ("o2", "Old Show S01E01"), ("o3", "Other S01E01")]
        for (offset, (streamID, name)) in episodes.enumerated() {
            context.insert(CachedChannel(
                streamID: streamID, name: name, logoURL: "http://logo/\(streamID).png",
                groupTitle: "Serien Top", kind: .series, sourceID: sourceID,
                normalizedStreamKey: "key-\(streamID)", importOrder: offset
            ))
        }
        context.insert(CachedChannelGroup(
            sourceID: sourceID, kind: .series, groupTitle: "Serien Top", channelCount: 3
        ))
        try context.save()
    }

    @Test func selfHealBackfillsSeriesKeyAndDirectory() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repo = ChannelCacheRepository.make(modelContainer: container)
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)
        try seedPreB425LegacyStore(container: container, sourceID: sourceID)

        try await repo.healSeriesDirectoryIfNeeded(sourceIDs: [sourceID])
        let healed = try await repo.series(sourceID: sourceID, groupTitle: "Serien Top", limit: 10)

        #expect(healed.count == 2)
        #expect(healed.map(\.displayTitle) == ["Old Show", "Other"])
        #expect(healed[0].episodeCount == 2)

        // Backfill am Kanal: Episoden-Query über den GEHEILTEN Schlüssel findet beide Episoden
        // in Staffel-/Folgen-Sortierung.
        let episodes = try await repo.seriesEpisodes(
            sourceID: sourceID, seriesKey: "old show", groupTitle: "Serien Top", seasonNumber: nil
        )
        #expect(episodes.map(\.streamID) == ["o2", "o1"])
    }

    @Test func episodesStayScopedToTheirGroup() async throws {
        // Derselbe seriesKey in ZWEI Gruppen (Sprach-/Qualitäts-Varianten)
        // — jede Verzeichnis-Karte zeigt nur die Episoden IHRER Gruppe.
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repo = ChannelCacheRepository.make(modelContainer: container)
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)

        try await repo.replaceChannels(sourceID: sourceID, [
            makeEpisode("de1", name: "Show A S01E01", group: "Serien DE", seriesKey: "show a",
                        displayTitle: "Show A", season: 1, episode: 1),
            makeEpisode("de2", name: "Show A S01E02", group: "Serien DE", seriesKey: "show a",
                        displayTitle: "Show A", season: 1, episode: 2),
            makeEpisode("en1", name: "Show A S01E01", group: "Serien EN", seriesKey: "show a",
                        displayTitle: "Show A", season: 1, episode: 1)
        ])

        let german = try await repo.seriesEpisodes(
            sourceID: sourceID, seriesKey: "show a", groupTitle: "Serien DE", seasonNumber: nil
        )
        #expect(german.map(\.streamID) == ["de1", "de2"])

        let english = try await repo.seriesEpisodes(
            sourceID: sourceID, seriesKey: "show a", groupTitle: "Serien EN", seasonNumber: nil
        )
        #expect(english.map(\.streamID) == ["en1"])

        // Beide Gruppen behalten ihre eigene Verzeichnis-Karte mit eigener Folgenzahl.
        let germanCards = try await repo.series(sourceID: sourceID, groupTitle: "Serien DE", limit: 10)
        #expect(germanCards.map(\.episodeCount) == [2])
        let englishCards = try await repo.series(sourceID: sourceID, groupTitle: "Serien EN", limit: 10)
        #expect(englishCards.map(\.episodeCount) == [1])
    }

    @Test func selfHealRefreshesMigratedGroupCounts() async throws {
        // Bestands-Stores tragen .series-Gruppenzeilen mit
        // EPISODEN-Zahlen — nach dem On-Read-Heal zählen sie SERIEN.
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repo = ChannelCacheRepository.make(modelContainer: container)
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)
        try seedPreB425LegacyStore(container: container, sourceID: sourceID)

        let before = try await repo.groups(sourceIDs: [sourceID], kind: .series, locks: .off)
        #expect(before.map(\.channelCount) == [3])

        // Heilung → Verzeichnis + nachgezogene Gruppen-Zähler (2 Serien).
        try await repo.healSeriesDirectoryIfNeeded(sourceIDs: [sourceID])
        _ = try await repo.series(sourceID: sourceID, groupTitle: "Serien Top", limit: 10)
        let after = try await repo.groups(sourceIDs: [sourceID], kind: .series, locks: .off)
        #expect(after.map(\.channelCount) == [2])
    }

    @Test func emptyGroupTitleFoldsIntoNilBucket() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repo = ChannelCacheRepository.make(modelContainer: container)
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)

        try await repo.replaceChannels(sourceID: sourceID, [
            makeEpisode("e1", name: "Show A S01E01", group: nil, seriesKey: "show a",
                        displayTitle: "Show A", season: 1, episode: 1)
        ])

        let series = try await repo.series(sourceID: sourceID, groupTitle: nil, limit: 10)
        #expect(series.count == 1)
        #expect(series[0].displayTitle == "Show A")
    }

    // MARK: - B-528 Fall A: Discover-Rail muss das Verzeichnis lesen, nicht Episoden

    /// Root-Cause-Beleg (B-528 Fall A): die Serien-Discover-Rail lud bisher über
    /// `channels(sourceID:kind:groupTitle:...)` (eine Zeile je EPISODE) statt über
    /// `series(sourceID:groupTitle:...)` (eine Zeile je SERIE, dasselbe Verzeichnis wie das
    /// funktionierende Serien-Grid) — deshalb zeigte die Rail mehrere Karten derselben Serie.
    /// `HomeContent` selbst ist SwiftUI-/`@Query`-gebunden (kein eigenständiges Test-Target für
    /// `Apple/Shared`); dieser Test sichert stattdessen die zugrundeliegende Verzeichnis-Abfrage
    /// ab, auf die `collectVisibleDiscoverSeries` jetzt umgestellt ist — derselbe Bestand liefert
    /// über `series(...)` eine Zeile, über `channels(...)` weiterhin drei.
    @Test func seriesWindowCollapsesEpisodesUnlikeChannelWindow() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repo = ChannelCacheRepository.make(modelContainer: container)
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)

        try await repo.replaceChannels(sourceID: sourceID, [
            makeEpisode("e1", name: "Show A S01E01", seriesKey: "show a",
                        displayTitle: "Show A", season: 1, episode: 1),
            makeEpisode("e2", name: "Show A S01E02", seriesKey: "show a",
                        displayTitle: "Show A", season: 1, episode: 2),
            makeEpisode("e3", name: "Show A S01E03", seriesKey: "show a",
                        displayTitle: "Show A", season: 1, episode: 3)
        ])

        let seriesRows = try await repo.series(sourceID: sourceID, groupTitle: "Serien Top", limit: 20)
        let episodeRows = try await repo.channels(
            sourceID: sourceID, kind: .series, groupTitle: "Serien Top", limit: 20
        )

        #expect(seriesRows.count == 1)
        #expect(seriesRows[0].displayTitle == "Show A")
        #expect(episodeRows.count == 3)
    }

    // MARK: - B-528 Fall B: Logo-Nachtrag

    /// Erste Episode ohne Logo, zweite mit — die Verzeichnis-Zeile darf nicht posterlos bleiben.
    @Test func seriesKeepsFirstNonEmptyEpisodeLogo() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repo = ChannelCacheRepository.make(modelContainer: container)
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)

        try await repo.replaceChannels(sourceID: sourceID, [
            makeEpisode("e1", name: "Show A S01E01", seriesKey: "show a",
                        displayTitle: "Show A", season: 1, episode: 1),
            makeEpisode("e2", name: "Show A S01E02", seriesKey: "show a",
                        displayTitle: "Show A", season: 1, episode: 2)
        ].map { dto in
            // Erste Episode explizit ohne Logo (leerer String — Provider-Lücke, siehe `nonEmpty`-
            // Muster in `ImportMapping`); zweite behält ihr Logo aus `makeEpisode`.
            dto.streamID == "e1" ? Self.withoutLogo(dto) : dto
        })

        let series = try await repo.series(sourceID: sourceID, groupTitle: "Serien Top", limit: 10)
        #expect(series.count == 1)
        #expect(series[0].logoURL == "http://logo/e2.png")
    }

    /// Der Logo-Nachtrag (Fall B) sitzt im versions-gateten Heal. Ein
    /// Bestand, der schon auf der VOR dem Fix aktuellen Ableitungsversion (2) gestempelt ist,
    /// würde ohne Versions-Bump nie neu geheilt und bliebe posterlos, bis der Nutzer die Quelle
    /// aktualisiert. Der Bump auf 3 macht den Heal erreichbar → die posterlose Verzeichnis-Zeile
    /// bekommt das erste nicht-leere Episoden-Logo. (Fällt der Bump zurück auf 2, greift der Heal
    /// nicht mehr, `logoURL` bliebe `nil` und der Test schlägt fehl.)
    @Test func healBackfillsLogoForStoreStampedAtPreviousVersion() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repo = ChannelCacheRepository.make(modelContainer: container)
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)
        try seedPosterlessSeriesStampedAtVersion2(container: container, sourceID: sourceID)

        try await repo.healSeriesDirectoryIfNeeded(sourceIDs: [sourceID])
        let healed = try await repo.series(sourceID: sourceID, groupTitle: "Serien Top", limit: 10)

        #expect(healed.count == 1)
        #expect(healed[0].logoURL == "http://logo/e2.png")
    }

    /// Bestand, der bereits unter der vor B-528 aktuellen Ableitungsversion (2) gebaut wurde:
    /// posterlose Verzeichnis-Zeile (erste Episode ohne Logo → damals `nil` übernommen), spätere
    /// Episode trägt ein Logo. Direkt mit Stempel 2 geseedet — nur der Bump auf 3 macht den Heal
    /// erreichbar. Kanäle ohne `seriesKey`; die Ableitung stammt aus dem Namen (wie im Heal).
    private func seedPosterlessSeriesStampedAtVersion2(container: ModelContainer, sourceID: UUID) throws {
        let context = ModelContext(container)
        let episodes = [("e1", "Show A S01E01", ""), ("e2", "Show A S01E02", "http://logo/e2.png")]
        for (offset, (streamID, name, logo)) in episodes.enumerated() {
            context.insert(CachedChannel(
                streamID: streamID, name: name, logoURL: logo,
                groupTitle: "Serien Top", kind: .series, sourceID: sourceID,
                normalizedStreamKey: "key-\(streamID)", importOrder: offset
            ))
        }
        // Posterlose Verzeichnis-Zeile, wie der v2-Build sie ließ (erstes Episoden-Logo leer → nil).
        context.insert(CachedSeries(
            sourceID: sourceID, groupTitle: "Serien Top", seriesKey: "show a",
            displayTitle: "Show A", logoURL: nil, episodeCount: 2, importOrder: 0
        ))
        context.insert(CachedChannelGroup(
            sourceID: sourceID, kind: .series, groupTitle: "Serien Top", channelCount: 1
        ))
        // Stempel auf die vor diesem Fix aktuelle Version 2 (bewusst hartkodiert, nicht
        // `derivationVersion - 1`: der Test soll genau den Bump 2→3 absichern).
        context.insert(CachedSeriesDerivation(sourceID: sourceID, version: 2))
        try context.save()
    }

    private static func withoutLogo(_ dto: CachedChannelDTO) -> CachedChannelDTO {
        CachedChannelDTO(
            streamID: dto.streamID, name: dto.name, logoURL: "",
            groupTitle: dto.groupTitle, tvgID: dto.tvgID, streamURL: dto.streamURL, kind: dto.kind,
            containerExtension: dto.containerExtension, normalizedStreamKey: dto.normalizedStreamKey,
            seriesKey: dto.seriesKey, seriesDisplayTitle: dto.seriesDisplayTitle,
            seasonNumber: dto.seasonNumber, episodeNumber: dto.episodeNumber,
            providerAddedAt: dto.providerAddedAt
        )
    }

    // MARK: - B-439 Sortier-Optionen

    @Test func seriesSortByNameAndRecentlyAdded() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repo = ChannelCacheRepository.make(modelContainer: container)
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)
        // Erst-Sichtungs-Reihenfolge (importOrder 0/1) weicht bewusst von der alphabetischen ab.
        try await repo.replaceChannels(sourceID: sourceID, [
            makeEpisode("z1", name: "Zeta S01E01", seriesKey: "zeta", displayTitle: "Zeta", season: 1, episode: 1),
            makeEpisode("a1", name: "Alpha S01E01", seriesKey: "alpha", displayTitle: "Alpha", season: 1, episode: 1)
        ])
        func titles(_ sort: CatalogSortOrder) async throws -> [String] {
            try await repo.series(
                sourceID: sourceID, groupTitle: "Serien Top", limit: 10, sort: sort
            ).map(\.displayTitle)
        }
        #expect(try await titles(.nameAsc) == ["Alpha", "Zeta"])
        #expect(try await titles(.nameDesc) == ["Zeta", "Alpha"])
        // B-712: ungestempelte Serien — „Neueste zuerst" ist die fußnächste (Zuwachs am Ende).
        #expect(try await titles(.recentlyAdded) == ["Alpha", "Zeta"])
        // Und „Älteste zuerst" die kopfnächste.
        #expect(try await titles(.oldestAdded) == ["Zeta", "Alpha"])
    }
}
