import Foundation
import IPTVEPG
import IPTVModels
import IPTVProviders
import Testing
@testable import IPTVSync

@Suite struct PlayableItemTests {
    struct PlayerTitle: Sendable {
        let raw: String
        let kind: ChannelKind
        var series: String?
        let expected: String
    }

    /// B-996: Der Player zeigte „SD/CAM - Testfilm: Teil 2 (2026)“. Der Rohname bleibt für Fortschritt und Zuordnung.
    @Test(arguments: [
        PlayerTitle(raw: "SD/CAM - Testfilm: Teil 2 (2026)", kind: .vod, expected: "Testfilm: Teil 2"),
        PlayerTitle(raw: "DE - Testfilm 4K (2023)", kind: .vod, expected: "Testfilm"),
        PlayerTitle(raw: "Testfilm", kind: .vod, expected: "Testfilm"),
        PlayerTitle(
            raw: "Testserie (2026) (US) - S01E05 - Kapitel", kind: .series, series: "Testserie (2026) (US)",
            expected: "Testserie - S01E05 - Kapitel"
        ),
        PlayerTitle(raw: "DE | Testserie (2026) — Folge 3", kind: .series, series: "DE | Testserie (2026)", expected: "Testserie — Folge 3"),
        PlayerTitle(raw: "DE | Testserie (2026) S01 E05 Kapitel", kind: .series, expected: "Testserie S01 E05 Kapitel"),
        PlayerTitle(raw: "DE - Testsender HD", kind: .live, expected: "DE - Testsender HD"),
    ])
    func playerTitleShowsOnlyTheNameAndKeepsTheRawTitle(_ sample: PlayerTitle) {
        let item = PlayableItem(streamID: "1", title: sample.raw, kind: sample.kind, seriesTitle: sample.series)
        #expect(item.playerTitle == sample.expected)
        #expect(item.title == sample.raw)
    }

    // MARK: - Aus Cache-Kanal

    @Test func buildsFromChannelSnapshotPreservingAllFields() {
        let sourceID = UUID()
        let snapshot = CachedChannelSnapshot(
            streamID: "101",
            name: "Kanal Eins",
            logoURL: "https://example.com/logo.png",
            groupTitle: "Deutsch",
            tvgID: "kanal-eins.de",
            streamURL: "http://provider.example/direct.ts",
            kind: .live,
            normalizedStreamKey: "norm-key",
            containerExtension: "ts",
            sourceID: sourceID
        )

        let item = PlayableItem(channelSnapshot: snapshot, title: "Kanal Eins")

        #expect(item.streamID == "101")
        #expect(item.title == "Kanal Eins")
        #expect(item.kind == .live)
        #expect(item.containerExtension == "ts")
        #expect(item.streamURL == "http://provider.example/direct.ts")
        #expect(item.normalizedStreamKey == "norm-key")
        #expect(item.sourceID == sourceID)
        #expect(item.logoURL == "https://example.com/logo.png")
        #expect(item.groupTitle == "Deutsch")
        #expect(item.tvgID == "kanal-eins.de")
        // B-213: Kanal-Items tragen keinen separaten Serientitel (kein Episoden-Kontext).
        #expect(item.seriesTitle == nil)
    }

    @Test func m3uSerienfolgeTraegtSerientitelFuerAudioMemory() {
        // B-811: Online-M3U-Folgen müssen denselben Serientitel tragen wie Downloads/Xtream,
        // sonst bleibt `audioMemoryKey` leer und die Spur wird nie gemerkt.
        let sourceID = UUID()
        let snapshot = CachedChannelSnapshot(
            streamID: "ep-1",
            name: "Serie — S01 E01",
            logoURL: nil,
            groupTitle: "Serien",
            tvgID: nil,
            streamURL: "http://provider.example/ep1.ts",
            kind: .series,
            normalizedStreamKey: "ep-1",
            containerExtension: "ts",
            sourceID: sourceID
        )
        let item = PlayableItem(
            channelSnapshot: snapshot,
            title: snapshot.name,
            seriesTitle: "Northern Lights"
        )
        #expect(item.seriesTitle == "Northern Lights")
        #expect(item.kind == .series)
        #expect(item.sourceID == sourceID)
    }

    // MARK: - Aus Xtream-Episode

    @Test func buildsFromEpisodeWithComposedTitle() throws {
        let sourceID = UUID()
        let episode = XtreamEpisode(id: 70001, episodeNum: 1, title: "Ankunft", containerExtension: "mp4", season: 1)

        let item = try #require(PlayableItem(episode: episode, seriesTitle: "Northern Lights", sourceID: sourceID, parentSeriesStreamID: nil))

        #expect(item.streamID == "70001")
        #expect(item.title == "Northern Lights — Ankunft")
        #expect(item.kind == .series)
        #expect(item.containerExtension == "mp4")
        // ADR 0002: Episoden tragen NIE eine gecachte Direkt-URL.
        #expect(item.streamURL == nil)
        #expect(item.normalizedStreamKey == nil)
        #expect(item.sourceID == sourceID)
        // B-213: der reine Serientitel bleibt separat verfügbar (Weiterschauen-Snapshot beim
        // Fortschritt-Schreiben) — auch wenn `title` bereits die kombinierte Form trägt.
        #expect(item.seriesTitle == "Northern Lights")
    }

    @Test func buildsFromEpisodeFallsBackToSeriesTitleWhenEpisodeTitleMissing() throws {
        let episode = XtreamEpisode(id: 70002, episodeNum: 2, title: nil, containerExtension: nil, season: 1)

        let item = try #require(PlayableItem(episode: episode, seriesTitle: "Northern Lights", sourceID: nil, parentSeriesStreamID: nil))

        #expect(item.title == "Northern Lights")
    }

    @Test func buildsFromEpisodeFallsBackToSeriesTitleWhenEpisodeTitleEmpty() throws {
        let episode = XtreamEpisode(id: 70003, episodeNum: 3, title: "", containerExtension: nil, season: 1)

        let item = try #require(PlayableItem(episode: episode, seriesTitle: "Northern Lights", sourceID: nil, parentSeriesStreamID: nil))

        #expect(item.title == "Northern Lights")
    }

    /// B-930 V1.2: Die Folge trägt ihre Laufzeit aus `get_series_info` (`duration_secs`) als Soll-Laufzeit
    /// für das Ende-Urteil der Engine; eine fehlende oder unbrauchbare Angabe ergibt keine.
    @Test func episodeCarriesTheProviderRuntimeOnlyWhenUsable() throws {
        func item(duration: Int?) throws -> PlayableItem {
            let info = XtreamEpisodeInfo(image: nil, plot: nil, durationSeconds: duration, duration: nil)
            let episode = XtreamEpisode(id: 9, episodeNum: 1, title: "E", containerExtension: "mkv", season: 1, info: info)
            return try #require(PlayableItem(episode: episode, seriesTitle: "S", sourceID: nil, parentSeriesStreamID: nil))
        }
        #expect(try item(duration: 2_700).expectedDurationSeconds == 2_700)
        #expect(try item(duration: nil).expectedDurationSeconds == nil)
        #expect(try item(duration: 0).expectedDurationSeconds == nil)
        #expect(try item(duration: -5).expectedDurationSeconds == nil)
        let noInfo = XtreamEpisode(id: 9, episodeNum: 1, title: "E", containerExtension: "mkv", season: 1)
        #expect(PlayableItem(episode: noInfo, seriesTitle: "S", sourceID: nil, parentSeriesStreamID: nil)?.expectedDurationSeconds == nil)
    }

    @Test func episodeWithoutIDYieldsNilItem() {
        let episode = XtreamEpisode(id: nil, episodeNum: 1, title: "Ankunft", containerExtension: "mp4", season: 1)

        let item = PlayableItem(episode: episode, seriesTitle: "Northern Lights", sourceID: nil, parentSeriesStreamID: nil)

        #expect(item == nil)
    }

    @Test func downloadEpisodeFactoriesKeepTheResolverMetadata() throws {
        let sourceID = UUID()
        let xtream = try #require(PlayableItem(
            downloadEpisode: XtreamEpisode(
                id: 70010, episodeNum: 3, title: "Ankunft", containerExtension: "mkv", season: 1
            ),
            seriesTitle: "Northern Lights", displayTitle: "Northern Lights — S01 E03", sourceID: sourceID
        ))
        let m3u = PlayableItem(
            downloadEpisode: CachedChannelSnapshot(
                streamID: "m3u-3", name: "Ankunft", streamURL: "https://example.com/episode.mkv",
                kind: .series, normalizedStreamKey: "episode-key", containerExtension: "mkv",
                sourceID: sourceID
            ),
            seriesTitle: "Northern Lights", displayTitle: "Northern Lights — S01 E03"
        )

        #expect(xtream.containerExtension == "mkv")
        #expect(m3u.containerExtension == "mkv")
        #expect(m3u.normalizedStreamKey == "episode-key")
        #expect(xtream.title == "Northern Lights — S01 E03")
        #expect(m3u.title == "Northern Lights — S01 E03")
    }

    // MARK: - Folgennummer (B-907, Plan 3.2/A9)

    @Test func xtreamEpisodeCarriesItsNumbering() throws {
        let item = try #require(PlayableItem(
            episode: XtreamEpisode(id: 7, episodeNum: 4, title: "Folge", containerExtension: "mp4", season: 2),
            seriesTitle: "Serie", sourceID: UUID(), parentSeriesStreamID: "9"
        ))
        #expect(item.episodeNumbering == EpisodeNumbering(season: 2, episode: 4))
    }

    @Test func xtreamEpisodeWithoutOrWithInvalidNumbersHasNoNumbering() throws {
        let noSeason = try #require(PlayableItem(
            episode: XtreamEpisode(id: 7, episodeNum: 4, title: nil, containerExtension: nil, season: nil),
            seriesTitle: "Serie", sourceID: nil, parentSeriesStreamID: nil
        ))
        let zeroEpisode = try #require(PlayableItem(
            episode: XtreamEpisode(id: 8, episodeNum: 0, title: nil, containerExtension: nil, season: 1),
            seriesTitle: "Serie", sourceID: nil, parentSeriesStreamID: nil
        ))
        #expect(noSeason.episodeNumbering == nil)
        #expect(zeroEpisode.episodeNumbering == nil)
    }

    @Test func seriesSnapshotCarriesItsNumbering() {
        let snapshot = CachedChannelSnapshot(
            streamID: "ep-5", name: "Serie S03 E05", tvgID: nil, kind: .series, sourceID: UUID(),
            seasonNumber: 3, episodeNumber: 5
        )
        let item = PlayableItem(channelSnapshot: snapshot, title: snapshot.name, seriesTitle: "Serie")
        #expect(item.episodeNumbering == EpisodeNumbering(season: 3, episode: 5))
    }

    @Test func seriesSnapshotWithOnlyOneNumberHasNoNumbering() {
        let snapshot = CachedChannelSnapshot(
            streamID: "ep-5", name: "Serie", tvgID: nil, kind: .series, sourceID: UUID(), seasonNumber: 3
        )
        #expect(PlayableItem(channelSnapshot: snapshot, title: snapshot.name).episodeNumbering == nil)
    }

    @Test func downloadEpisodeFactoriesCarryTheNumbering() throws {
        let xtream = try #require(PlayableItem(
            downloadEpisode: XtreamEpisode(id: 1, episodeNum: 3, title: nil, containerExtension: nil, season: 1),
            seriesTitle: "Serie", displayTitle: "Serie — S01 E03", sourceID: nil
        ))
        let m3u = PlayableItem(
            downloadEpisode: CachedChannelSnapshot(
                streamID: "m3u", name: "Folge", tvgID: nil, kind: .series, sourceID: UUID(),
                seasonNumber: 2, episodeNumber: 6
            ),
            seriesTitle: "Serie", displayTitle: "Serie — S02 E06"
        )
        #expect(xtream.episodeNumbering == EpisodeNumbering(season: 1, episode: 3))
        #expect(m3u.episodeNumbering == EpisodeNumbering(season: 2, episode: 6))
    }

    @Test func moviesAndChannelsHaveNoNumbering() {
        let channel = PlayableItem(
            channelSnapshot: CachedChannelSnapshot(
                streamID: "1", name: "Kanal", tvgID: nil, kind: .live, sourceID: UUID(),
                seasonNumber: 1, episodeNumber: 1
            ),
            title: "Kanal"
        )
        let movie = PlayableItem(
            channelSnapshot: CachedChannelSnapshot(
                streamID: "2", name: "Film", tvgID: nil, kind: .vod, sourceID: UUID(),
                seasonNumber: 1, episodeNumber: 1
            ),
            title: "Film"
        )
        #expect(channel.episodeNumbering == nil)
        #expect(movie.episodeNumbering == nil)
        #expect(PlayableItem(streamID: "s", title: "t", kind: .vod).episodeNumbering == nil)
    }

    // MARK: - Der Programmführer-Name reist mit (B-707)

    /// **Der Kanal-Weg trägt den Programmführer-Namen weiter.** Ohne ihn fällt jeder Live-Start
    /// aus Favoriten oder Suche auf den geschmückten Anzeigenamen zurück und findet nichts.
    @Test func theChannelInitCarriesTheEPGName() {
        let item = PlayableItem(
            channelSnapshot: CachedChannelSnapshot(
                streamID: "101", name: "UK: BBC One HD", tvgID: nil, kind: .live,
                sourceID: UUID(), epgName: "BBC One"
            ),
            title: "UK: BBC One HD"
        )
        #expect(item.epgName == "BBC One")
    }

    /// **Die anderen Wege haben keinen** — ein Film, eine Episode oder ein Download trägt kein
    /// `tvg-name`, und dort wäre der Wert totes Datum.
    @Test func theOtherInitsCarryNoEPGName() {
        let ausWert = PlayableItem(streamID: "1", title: "Film", kind: .vod)
        #expect(ausWert.epgName == nil)
        let ausEpisode = PlayableItem(
            streamID: "2", title: "Serie — Folge 1", kind: .series, seriesTitle: "Serie"
        )
        #expect(ausEpisode.epgName == nil)
    }

    /// **Der Klassenschluss** (B-707): Der Weg über das Abspiel-Element und der Weg
    /// über den Kanal müssen dieselbe Identität ergeben. Genau daran hing der Fund — die
    /// Senderzeile fand ihr Programm, der Player nicht, weil beide verschieden schlüsselten.
    @Test func theItemLookupMatchesTheChannelLookup() {
        let snapshot = CachedChannelSnapshot(
            streamID: "101", name: "UK: BBC One HD", tvgID: nil, kind: .live,
            sourceID: UUID(), epgName: "BBC One"
        )
        let ueberKanal = LiveProgrammeLayout.channelLookup(
            tvgID: snapshot.tvgID, name: snapshot.name, epgName: snapshot.epgName,
            shiftSeconds: nil
        )
        let ueberItem = PlayableItem(channelSnapshot: snapshot, title: snapshot.name)
            .epgChannelLookup
        #expect(ueberItem == ueberKanal)
        #expect(ueberItem?.channelNames == ["BBC One", "UK: BBC One HD"])
    }

    /// **Ein Sender ganz OHNE Kennung bekommt im Player trotzdem einen Schlüssel.** Vorher wiesen
    /// beide Player-Wege ihn an einem Kennungs-Wachposten ab — ausgerechnet der Fall, für den
    /// B-707 gebaut wurde.
    @Test func aChannelWithoutAnIdentifierStillGetsAPlayerLookup() {
        let item = PlayableItem(
            channelSnapshot: CachedChannelSnapshot(
                streamID: "101", name: "Sport One", tvgID: nil, kind: .live, sourceID: UUID()
            ),
            title: "Sport One"
        )
        #expect(item.epgChannelLookup != nil)
        #expect(item.epgChannelLookup?.channelNames == ["Sport One"])
    }
}
