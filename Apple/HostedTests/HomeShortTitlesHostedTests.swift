import Foundation
import Testing
import IPTVDesignSystem
import IPTVModels
import IPTVSync
@testable import IPTVPlayer_iOS

/// B-996: „Weiterschauen“ und Favoriten zeigen auf ihren Karten nur den Namen. Die Regel selbst prüfen die Paket-Tests;
/// hier steht, dass die Karten sie benutzen und der Katalog bei Jahr und Qualität bleibt.
@MainActor
@Suite struct HomeShortTitlesHostedTests {
    private let source = UUID()
    private var page: HomeContent { HomeContent(activeSourceID: source, sceneID: UUID()) }

    private func channel(_ name: String, kind: ChannelKind = .vod) -> CachedChannel {
        CachedChannel(streamID: "1", name: name, groupTitle: "G", kind: kind, sourceID: source, generation: UUID())
    }

    private func continueTitle(_ entry: ContinueWatchingEntry) -> String? {
        page.continueCards(from: [entry], store: nil).first?.item.title
    }

    @Test func continueCardsShowOnlyTheName() {
        let film = channel("SD/CAM - Testfilm: Teil 2 (2026)")
        #expect(continueTitle(.channel(channel: film, progress: nil, remainingText: nil)) == "Testfilm: Teil 2")
        let row = WatchProgress(
            streamID: "e1", sourceID: source, kind: .series,
            displayTitle: "Testserie (2026) (US) - S01E05 - Kapitel", episodeSeriesTitle: "Testserie (2026) (US)"
        )
        #expect(continueTitle(.episode(
            row: row, cachedChannel: nil, progress: nil, remainingText: nil, seriesTitle: nil
        )) == "Testserie - S01E05 - Kapitel")
    }

    /// Ältere M3U-Folge: weder Titel noch Serienname im Fortschritt, der Name kommt aus dem Katalog.
    @Test func anOlderPlaylistEpisodeKeepsItsEpisodePart() {
        let row = WatchProgress(streamID: "1", sourceID: source, kind: .series)
        let episode = channel("DE | Testserie (2026) (US) S01 E05 Kapitel (KI)", kind: .series)
        #expect(continueTitle(.episode(
            row: row, cachedChannel: episode, progress: nil, remainingText: nil, seriesTitle: "DE | Testserie (2026) (US)"
        )) == "Testserie S01 E05 Kapitel (KI)")
    }

    @Test func favoriteCardsShowOnlyTheNameAndLiveStaysRaw() {
        #expect(page.favoriteCard(for: .channel(channel("DE - Testfilm 4K (2023)")), store: nil).item.title == "Testfilm")
        let live = channel("DE - Testsender HD", kind: .live)
        #expect(page.favoriteCard(for: .channel(live), store: nil).item.title == "DE - Testsender HD")
    }

    @Test func theCatalogKeepsYearAndQuality() {
        let item = CatalogItemMapping.catalogItem(for: channel("DE - Testfilm 4K (2023)"), sourceName: "", posterURL: nil)
        #expect(item.title == "Testfilm 4K (2023)")
    }
}
