import Foundation
import Testing
import IPTVModels
import IPTVSync
@testable import IPTVPlayer_iOS

/// B-876 PR 8: Weiterschauen verbindet Xtream-Folgen nie über ihre eigene Kennung mit dem
/// Kanal-Cache — eine zufällig gleiche Zahl wäre eine fremde Serie.
@Suite @MainActor struct HomeContinueEpisodeLockHostedTests {
    private let xtream = UUID()
    private let m3u = UUID()

    private func candidate(
        _ id: String, kind: ChannelKind = .series, source: UUID, series: String? = nil
    ) -> (row: WatchProgress, key: ChannelLookupKey) {
        let row = WatchProgress(
            streamID: id, sourceID: source, kind: kind, displayTitle: series.map { "\($0) — Folge" },
            episodeSeriesTitle: series
        )
        return (row, ChannelLookupKey(streamID: id, sourceID: source, kindRawValue: kind.rawValue))
    }

    @Test func xtreamEpisodesNeverEnterTheCatalogJoin() {
        let m3uID = m3u
        let candidates = [
            candidate("9999", source: xtream, series: "Serie A"),
            candidate("5", source: m3u, series: "Serie M"),
            candidate("42", kind: .vod, source: xtream),
            candidate("7", kind: .live, source: xtream)
        ]
        let keys = HomeContent.catalogJoinKeys(candidates) { $0 == m3uID }
        // Serienfortschritt der Xtream-Quelle fällt heraus; M3U-Folgen, Filme und Sender bleiben.
        #expect(keys.map(\.streamID) == ["5", "42", "7"])
    }

    @Test func episodeTargetUsesTheSeriesTitleAndNeverTheEpisodeIDAsARowKey() {
        let row = candidate("9999", source: xtream, series: "Serie A").row
        #expect(HomeContent.episodeLockTarget(row: row, sourceID: xtream) == .playable(
            sourceID: xtream, kind: .series, streamID: "9999", groupTitle: nil, seriesTitle: "Serie A",
            allowsMissingRow: false, isXtreamEpisode: true, resolvesSeriesByTitle: true
        ))
    }
}
