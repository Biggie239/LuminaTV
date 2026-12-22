import Testing
import Foundation
import SwiftData
import IPTVModels
@testable import IPTVSync

/// B-715: Eine M3U-Serie kann an mehreren Stellen der Playlist auftauchen. Zählt die letzte
/// Folge, können beide Sortierrichtungen dieselbe Serie anführen — ein Umschalter, dessen
/// Stellungen zusammenfallen dürfen, ist kaputt. Ob genau diese Verschachtelung den Gerätebefund
/// aus der B-708-Abnahme erzeugt hat, ist plausibel, aber ungemessen; die hier geprüfte
/// Invariante hängt nicht daran.
@Suite struct SeriesDirectorySortSemanticsTests {
    @Test func seriesSortUsesTheFirstAppearanceLikeMoviesWhenEpisodesAreInterleaved() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repo = ChannelCacheRepository.make(modelContainer: container)
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)
        try await repo.replaceChannels(sourceID: sourceID, [
            makeEpisode("a1", name: "Alpha S01E01", seriesKey: "alpha", displayTitle: "Alpha"),
            makeEpisode("b1", name: "Bravo S01E01", seriesKey: "bravo", displayTitle: "Bravo"),
            makeEpisode("a2", name: "Alpha S01E02", seriesKey: "alpha", displayTitle: "Alpha")
        ])

        let newestFirst = try await repo.series(
            sourceID: sourceID, groupTitle: "Serien Top", limit: 10, sort: .recentlyAdded
        )
        let oldestFirst = try await repo.series(
            sourceID: sourceID, groupTitle: "Serien Top", limit: 10, sort: .oldestAdded
        )

        // B-712: ungestempelte Serien lesen vom Fuß — Bravo (später) vor Alpha (früher).
        #expect(newestFirst.map(\.displayTitle) == ["Bravo", "Alpha"])
        #expect(oldestFirst.map(\.displayTitle) == ["Alpha", "Bravo"])
        // **Die eigentliche Invariante aus B-715** — und der Grund, warum die Gegenrichtung kein
        // eigenes Feld mehr hat: Ein Umschalter, dessen beide Stellungen dieselbe Reihenfolge
        // liefern können, ist kaputt. Vorher konnte genau das passieren.
        #expect(oldestFirst.map(\.displayTitle) == newestFirst.map(\.displayTitle).reversed())
    }

    @Test func selfHealKeepsTheFirstAppearanceOrderForInterleavedSeries() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repo = ChannelCacheRepository.make(modelContainer: container)
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)

        let context = ModelContext(container)
        let episodes = [
            ("z1", "Zulu S01E01"),
            ("a1", "Alpha S01E01"),
            ("z2", "Zulu S01E02")
        ]
        for (offset, episode) in episodes.enumerated() {
            context.insert(CachedChannel(
                streamID: episode.0, name: episode.1, groupTitle: "Serien Top", kind: .series,
                sourceID: sourceID, normalizedStreamKey: "key-\(episode.0)", importOrder: offset
            ))
        }
        context.insert(CachedChannelGroup(
            sourceID: sourceID, kind: .series, groupTitle: "Serien Top", channelCount: 2
        ))
        context.insert(CachedSeriesDerivation(
            sourceID: sourceID, version: SeriesGrouping.derivationVersion - 1
        ))
        try context.save()

        try await repo.healSeriesDirectoryIfNeeded(sourceIDs: [sourceID])
        let newestFirst = try await repo.series(
            sourceID: sourceID, groupTitle: "Serien Top", limit: 10, sort: .recentlyAdded
        )
        let oldestFirst = try await repo.series(
            sourceID: sourceID, groupTitle: "Serien Top", limit: 10, sort: .oldestAdded
        )

        // B-712: ungestempelte Serien — Alpha (später erste Sichtung) vor Zulu bei „Neueste zuerst".
        #expect(newestFirst.map(\.displayTitle) == ["Alpha", "Zulu"])
        // Auch der geheilte Bestand muss die Invariante halten, nicht nur der frisch importierte.
        #expect(oldestFirst.map(\.displayTitle) == ["Zulu", "Alpha"])
    }

    private func makeEpisode(
        _ streamID: String, name: String, seriesKey: String, displayTitle: String
    ) -> CachedChannelDTO {
        CachedChannelDTO(
            streamID: streamID, name: name, logoURL: "http://logo/\(streamID).png",
            groupTitle: "Serien Top", kind: .series, normalizedStreamKey: "key-\(streamID)",
            seriesKey: seriesKey, seriesDisplayTitle: displayTitle
        )
    }
}
