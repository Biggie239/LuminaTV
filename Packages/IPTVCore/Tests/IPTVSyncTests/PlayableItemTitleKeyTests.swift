import Testing
import Foundation
import IPTVModels
import IPTVProviders
@testable import IPTVSync

/// B-908 P5a (Plan §29.2, Schritt 0b/0c): Die Behauptung `PlayableItem.titleKey` — wer sie trägt, wann sie `nil` ist
/// und was sie an der Gleichheit zweier Items ändert. Alle Titel sind erfunden.
@Suite struct PlayableItemTitleKeyTests {
    private let source = UUID()
    private let key = "t:603"

    private func open<T>(_ body: () throws -> T) rethrows -> T {
        try TitleGroupingReleaseGate.$testOverride.withValue(true, operation: body)
    }

    private func snapshot(
        kind: ChannelKind, key: String = "t:603", seriesKey: String? = nil, season: Int? = nil, episode: Int? = nil
    ) -> CachedChannelSnapshot {
        CachedChannelSnapshot(
            streamID: "s1", name: "Testtitel", kind: kind, sourceID: source, seriesKey: seriesKey,
            seasonNumber: season, episodeNumber: episode, titleKey: key
        )
    }

    private var episode: XtreamEpisode {
        XtreamEpisode(id: 70009, episodeNum: 3, title: "Folge", containerExtension: "mp4", season: 2)
    }

    @Test func geschlossenesGateMachtJedeBehauptungZuNil() {
        TitleGroupingReleaseGate.$testOverride.withValue(false) {
            let film = PlayableItem(channelSnapshot: snapshot(kind: .vod), title: "Testfilm")
            let folge = PlayableItem(episode: episode, seriesTitle: "Testserie", sourceID: source, parentSeriesStreamID: "P1", titleKey: key)
            let m3u = PlayableItem(
                channelSnapshot: snapshot(kind: .series, key: "", seriesKey: "serie"), title: "Folge", seriesTitle: "Testserie",
                directoryTitleKey: key
            )
            #expect(film.titleKey == nil && folge?.titleKey == nil && m3u.titleKey == nil)
            // Wertgleich zu einem Item ohne jede Behauptung — auch im Vergleich.
            #expect(film == PlayableItem(channelSnapshot: snapshot(kind: .vod, key: ""), title: "Testfilm"))
            #expect(PlayableItem.claimedTitleKey("t:1") == nil)
        }
    }

    @Test func offenesGateTraegtDieKennungNurWoSieHergehoert() {
        open {
            let film = PlayableItem(channelSnapshot: snapshot(kind: .vod), title: "Testfilm")
            #expect(film.titleKey == key)
            let folge = PlayableItem(episode: episode, seriesTitle: "Testserie", sourceID: source, parentSeriesStreamID: "P1", titleKey: key)
            #expect(folge?.titleKey == key)
            #expect(PlayableItem(episode: episode, seriesTitle: "Testserie", sourceID: source, parentSeriesStreamID: "P1")?.titleKey == nil)
            let m3u = PlayableItem(
                channelSnapshot: snapshot(kind: .series, key: "", seriesKey: "serie", season: 2, episode: 3), title: "Folge",
                seriesTitle: "Testserie", directoryTitleKey: key
            )
            #expect(m3u.titleKey == key)
            // Eine Folgenzeile ohne Verzeichniskennung und ein Sender tragen keine.
            #expect(PlayableItem(channelSnapshot: snapshot(kind: .series, key: "", seriesKey: "serie"), title: "F").titleKey == nil)
            #expect(PlayableItem(channelSnapshot: snapshot(kind: .live), title: "Sender").titleKey == nil)
            #expect(PlayableItem.claimedTitleKey("") == nil)
        }
    }

    @Test func einDownloadStartTraegtNieEineKennung() {
        open {
            let download = PlayableItem(downloadEpisode: episode, seriesTitle: "Testserie", displayTitle: "Folge", sourceID: source)
            #expect(download?.titleKey == nil)
            let m3u = PlayableItem(
                downloadEpisode: snapshot(kind: .series, key: "", seriesKey: "serie", season: 2, episode: 3),
                seriesTitle: "Testserie", displayTitle: "Folge"
            )
            #expect(m3u.titleKey == nil)
        }
    }

    @Test func dieKennungMachtZweiItemsUngleichNurBeiOffenemGate() {
        let ohne = PlayableItem(streamID: "s1", title: "Testfilm", kind: .vod, sourceID: source)
        let mit = open { PlayableItem(streamID: "s1", title: "Testfilm", kind: .vod, sourceID: source, titleKey: key) }
        #expect(ohne != mit, "Schritt 0c: ein Item mit Behauptung ist nicht gleich dem ohne")
        let geschlossen = TitleGroupingReleaseGate.$testOverride.withValue(false) {
            PlayableItem(streamID: "s1", title: "Testfilm", kind: .vod, sourceID: source, titleKey: key)
        }
        #expect(ohne == geschlossen)
    }
}
