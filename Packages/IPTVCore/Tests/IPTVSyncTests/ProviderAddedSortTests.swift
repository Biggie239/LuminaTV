import Testing
import Foundation
import SwiftData
import IPTVModels
@testable import IPTVSync

/// B-640: „Neueste zuerst"/„Älteste zuerst" folgen dem echten Anbieterdatum
/// (`CachedChannel.providerAddedAt`, Xtream-Feld `added`) und fallen nur dort auf die globale
/// B-659-Playlist-Semantik zurück, wo kein Datum vorliegt.
///
/// **Der Anlass war ein echter Nutzerbefund:** In einer Xtream-Kategorie standen die NEUESTEN
/// Filme unter „Zuerst hinzugefügt" oben. Ursache war die stillschweigende Annahme, Anbieter
/// listeten chronologisch von alt nach neu — dieses Panel liefert die Kategorie neueste-zuerst,
/// wodurch sich die Bedeutung beider Richtungen umdrehte. Die erste Prüfung unten bildet exakt
/// diese Datenlage nach und ist damit der Regressionstest für den gemeldeten Fall.
@Suite struct ProviderAddedSortTests {
    private func date(_ day: Int) -> Date {
        Date(timeIntervalSince1970: TimeInterval(day) * 86_400)
    }

    @Test func newestFirstFollowsTheProviderDateEvenWhenTheListArrivesNewestFirst() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repo = ChannelCacheRepository.make(modelContainer: container)
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, kind: .xtream, in: container)
        // Genau die Panel-Eigenart aus dem Nutzerbefund: Der neueste Titel kommt ZUERST und
        // bekommt damit die kleinste Anbieterreihenfolge.
        try await repo.replaceChannels(sourceID: sourceID, kind: .vod, [
            CachedChannelDTO(streamID: "n", name: "Neu", groupTitle: "Filme ab 2026", kind: .vod,
                             providerAddedAt: date(300)),
            CachedChannelDTO(streamID: "m", name: "Mittel", groupTitle: "Filme ab 2026", kind: .vod,
                             providerAddedAt: date(200)),
            CachedChannelDTO(streamID: "a", name: "Alt", groupTitle: "Filme ab 2026", kind: .vod,
                             providerAddedAt: date(100)),
        ])

        #expect(try await names(repo, sourceID: sourceID, group: "Filme ab 2026", sort: .recentlyAdded) == ["Neu", "Mittel", "Alt"])
        #expect(try await names(repo, sourceID: sourceID, group: "Filme ab 2026", sort: .oldestAdded) == ["Alt", "Mittel", "Neu"])
    }

    @Test func rowsWithoutADateKeepTheProviderOrderBehindTheDatedOnes() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repo = ChannelCacheRepository.make(modelContainer: container)
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, kind: .xtream, in: container)
        try await repo.replaceChannels(sourceID: sourceID, kind: .vod, [
            CachedChannelDTO(streamID: "u1", name: "Ohne A", groupTitle: "Filme", kind: .vod),
            CachedChannelDTO(streamID: "d1", name: "Mit Datum", groupTitle: "Filme", kind: .vod,
                             providerAddedAt: date(100)),
            CachedChannelDTO(streamID: "u2", name: "Ohne B", groupTitle: "Filme", kind: .vod),
        ])

        // Absteigend stehen die datierten Zeilen vorn, die undatierten geschlossen dahinter in
        // umgekehrter Anbieterreihenfolge (SQLite ordnet fehlende Werte hinter alle Werte).
        #expect(
            try await names(repo, sourceID: sourceID, group: "Filme", sort: .recentlyAdded)
                == ["Mit Datum", "Ohne B", "Ohne A"]
        )
        // Aufsteigend kehrt sich das um — die undatierten Zeilen stehen vorn. Das ist die
        // dokumentierte Restmacke gemischter Bestände; bei einer rein undatierten Quelle (M3U)
        // beginnt „Älteste zuerst" damit wie festgelegt beim ersten Playlist-Eintrag.
        #expect(
            try await names(repo, sourceID: sourceID, group: "Filme", sort: .oldestAdded)
                == ["Ohne A", "Ohne B", "Mit Datum"]
        )
    }

    @Test func equalDatesStayDeterministicThroughTheProviderOrder() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repo = ChannelCacheRepository.make(modelContainer: container)
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, kind: .xtream, in: container)
        // Panels tragen ganze Schübe mit identischem Datum ein — ohne zweiten Schlüssel wäre die
        // Reihenfolge innerhalb des Schubs beliebig und die Pagination nicht seitenstabil.
        try await repo.replaceChannels(sourceID: sourceID, kind: .vod, (0..<6).map { index in
            CachedChannelDTO(streamID: "s\(index)", name: "Titel \(index)", groupTitle: "Filme",
                             kind: .vod, providerAddedAt: date(100))
        })

        let first = try await repo.channels(
            sourceID: sourceID, kind: .vod, groupTitle: "Filme", limit: 3, offset: 0, sort: .recentlyAdded
        ).map(\.name)
        let second = try await repo.channels(
            sourceID: sourceID, kind: .vod, groupTitle: "Filme", limit: 3, offset: 3, sort: .recentlyAdded
        ).map(\.name)

        #expect(first == ["Titel 5", "Titel 4", "Titel 3"])
        #expect(second == ["Titel 2", "Titel 1", "Titel 0"])
        #expect(Set(first).isDisjoint(with: Set(second)))
    }

    /// B-646: Die Serien-Reihe der Startseite liest seither das zusammengeführte Verzeichnis mit
    /// „Neueste zuerst" und blättert dabei über mehrere Fenster, bis genug sichtbare Titel
    /// beisammen sind. Das trägt nur, wenn auch DIESE Sortierung seitenstabil ist — sonst
    /// verschluckt oder verdoppelt die Reihe Titel an jeder Fenstergrenze. Gegenstück zum
    /// Kanal-Fenster oben; das Verzeichnis hat kein Datumsfeld und ordnet allein über
    /// `importOrder`.
    @Test func seriesDirectoryWindowsStayStableUnderRecentlyAdded() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repo = ChannelCacheRepository.make(modelContainer: container)
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)
        // Erst-Sichtungs-Reihenfolge bewusst nicht alphabetisch — sonst wäre nicht unterscheidbar,
        // ob die Ordnung von `importOrder` oder vom Titel kommt.
        let seen = ["Delta", "Beta", "Foxtrott", "Alpha", "Echo", "Charlie"]
        try await repo.replaceChannels(sourceID: sourceID, seen.enumerated().map { index, title in
            CachedChannelDTO(
                streamID: "s\(index)", name: "\(title) S01E01", groupTitle: "Serien",
                kind: .series, normalizedStreamKey: "key-s\(index)",
                seriesKey: title.lowercased(), seriesDisplayTitle: title,
                seasonNumber: 1, episodeNumber: 1
            )
        })

        func window(offset: Int) async throws -> [String] {
            try await repo.series(
                sourceID: sourceID, groupTitle: "Serien", limit: 2, offset: offset,
                sort: .recentlyAdded
            ).map(\.displayTitle)
        }
        let paged = try await window(offset: 0) + window(offset: 2) + window(offset: 4)
        let whole = try await repo.series(
            sourceID: sourceID, groupTitle: "Serien", limit: 10, sort: .recentlyAdded
        ).map(\.displayTitle)

        #expect(paged == whole)
        // B-712: ungestempelte Serien — „Neueste zuerst" liest vom Fuß (umgekehrte Import-Reihenfolge).
        #expect(paged == seen.reversed())
        #expect(Set(paged).count == seen.count)
    }

    private func names(
        _ repo: ChannelCacheRepository, sourceID: UUID, group: String, sort: CatalogSortOrder
    ) async throws -> [String] {
        try await repo.channels(
            sourceID: sourceID, kind: .vod, groupTitle: group, limit: 20, sort: sort
        ).map(\.name)
    }
}
