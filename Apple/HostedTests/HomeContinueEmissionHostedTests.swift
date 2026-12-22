import Foundation
import Testing
import IPTVModels
import IPTVSync
@testable import IPTVPlayer_iOS

/// B-908 P6-4a-1 (Plan §30.d CH1): Die Emissionsregel je Zeile der Weiterschauen-Reihe ist verhaltensgleich aus
/// `continueWatchingEntries(from:unresolvedEpisodeAllowed:)` herausgezogen (`continueEmission`). Die Tests rufen die Regel
/// und den heutigen Weg direkt aus der Test-Task, ohne Seite und ohne Katalog (alle Werte kommen als Eingabe); alle
/// Fixtures sind erfunden. Der Blocklauf und seine Zählnaht folgen mit dem Zweig der Betriebsart (4a-2).
@MainActor
@Suite struct HomeContinueEmissionHostedTests {
    private let source = UUID()
    private let generation = UUID()
    private var page: HomeContent { HomeContent(activeSourceID: source, sceneID: UUID()) }

    private func channel(_ id: String, group: String = "G", kind: ChannelKind = .vod) -> CachedChannel {
        CachedChannel(streamID: id, name: "Film \(id)", groupTitle: group, kind: kind, sourceID: source, generation: generation)
    }

    private func film(_ id: String) -> (row: WatchProgress, key: ChannelLookupKey) {
        (WatchProgress(streamID: id, sourceID: source, kind: .vod), key(id, .vod))
    }

    private func episode(_ id: String, series: String, title: String? = "Folge") -> (row: WatchProgress, key: ChannelLookupKey) {
        (WatchProgress(
            streamID: id, sourceID: source, kind: .series, displayTitle: title.map { "\(series) — \($0)" },
            episodeSeriesTitle: series
        ), key(id, .series))
    }

    private func key(_ id: String, _ kind: ChannelKind) -> ChannelLookupKey {
        ChannelLookupKey(streamID: id, sourceID: source, kindRawValue: kind.rawValue)
    }

    private func prepared(
        _ candidates: [(row: WatchProgress, key: ChannelLookupKey)], channels: [CachedChannel] = [],
        sourceHidden: Set<ChannelLookupKey> = [], hiddenSeries: Set<HomeContent.SeriesProgressTitleKey> = []
    ) -> ContinueCandidates {
        let byKey = Dictionary(uniqueKeysWithValues: channels.map { (key($0.streamID, $0.kind), $0) })
        return ContinueCandidates(
            candidates: candidates, lookup: ChannelLookupResult(visible: byKey, sourceHiddenKeys: sourceHidden),
            sourceHiddenSeriesTitles: hiddenSeries
        )
    }

    private func emit(
        _ item: (row: WatchProgress, key: ChannelLookupKey), in prepared: ContinueCandidates,
        hidden: Set<HiddenGroupKey> = [], gate: ((ProgressKey) -> Bool)? = nil
    ) -> ContinueEmission? {
        page.continueEmission(
            row: item.row, lookupKey: item.key, prepared: prepared, hiddenKeys: hidden, unresolvedEpisodeAllowed: gate
        )
    }

    private func name(_ entry: ContinueWatchingEntry?) -> String {
        switch entry {
        case .channel(let channel, _, _): "channel:\(channel.streamID)"
        case .episode(let row, _, _, _, _): "episode:\(row.streamID)"
        case nil: "none"
        }
    }

    /// CH1: Ein Film mit Katalogzeile ist eine Kanal-Karte ohne Serien-Identität; ohne Zeile, mit einem anbieterseitig
    /// ausgeblendeten Schlüssel oder in einer ausgeblendeten Kategorie gibt es keine Karte. Rot, wenn die Ausblend-Prüfung
    /// des Kanal-Zweigs fehlt.
    @Test func ch1AFilmIsAChannelCardUnlessItsRowIsMissingOrHidden() {
        let shown = film("1"), missing = film("2"), inHidden = film("3"), providerHidden = film("4")
        let world = prepared(
            [shown, missing, inHidden, providerHidden], channels: [channel("1"), channel("3", group: "H")],
            sourceHidden: [providerHidden.key]
        )
        let hidden: Set<HiddenGroupKey> = [HiddenGroupKey(sourceID: source, kind: .vod, groupTitle: "H")]
        #expect(name(emit(shown, in: world, hidden: hidden)?.entry) == "channel:1")
        #expect(emit(shown, in: world)?.seriesIdentity == nil)
        #expect(name(emit(missing, in: world, hidden: hidden)?.entry) == "none")
        #expect(name(emit(inHidden, in: world, hidden: hidden)?.entry) == "none")
        #expect(name(emit(inHidden, in: world)?.entry) == "channel:3", "ohne die Ausblendung steht die Karte")
        #expect(name(emit(providerHidden, in: world, hidden: hidden)?.entry) == "none")
    }

    /// CH1: Eine Xtream-Folge mit Snapshot-Titel ist eine Folgen-Karte mit der Serien-Identität (Quelle, keine Gruppe,
    /// Serientitel); ohne Snapshot-Titel oder bei anbieterseitig ausgeblendeter Serie gibt es keine Karte. Unter greifender
    /// Sperre entscheidet das Urteil: ohne Zeile und ohne Urteil fehlt die Folge. Rot, wenn das Urteil nicht gilt.
    @Test func ch1AnXtreamEpisodeNeedsItsSnapshotAndItsVerdict() {
        let shown = episode("e1", series: "Serie A"), noTitle = episode("e2", series: "Serie A", title: nil)
        let hiddenSeries = episode("e3", series: "Serie B")
        let world = prepared(
            [shown, noTitle, hiddenSeries],
            hiddenSeries: [HomeContent.SeriesProgressTitleKey(sourceID: source, title: "Serie B")]
        )
        let emission = emit(shown, in: world)
        #expect(name(emission?.entry) == "episode:e1")
        #expect(emission?.seriesIdentity == ContinueWatchingSeriesIdentity(sourceID: source, groupTitle: nil, seriesKey: "Serie A"))
        #expect(name(emit(noTitle, in: world)?.entry) == "none")
        #expect(name(emit(hiddenSeries, in: world)?.entry) == "none")
        #expect(name(emit(shown, in: world, gate: { _ in false })?.entry) == "none", "kein Urteil, keine Zeile: verborgen")
        #expect(name(emit(shown, in: world, gate: { _ in true })?.entry) == "episode:e1")
    }

    /// CH1: Der heutige Weg über `continueWatchingEntries(from:…)`: jüngster zuerst, eine Karte je Serie, Filme alle, der
    /// Deckel 40 zählt Karten. Rot, wenn die Bündelung vor dem Deckel fehlt oder die Reihenfolge sich ändert.
    @Test func ch1TheTodayPathKeepsOrderBundlesSeriesAndCapsAtForty() {
        let items = [episode("e1", series: "Serie A"), film("f1"), episode("e2", series: "Serie A"), film("f2")]
        let world = prepared(items, channels: [channel("f1"), channel("f2")])
        #expect(page.continueWatchingEntries(from: world, unresolvedEpisodeAllowed: nil).map { name($0) }
            == ["episode:e1", "channel:f1", "channel:f2"])
        let many = (0..<45).map { film("m\($0)") }
        let crowd = prepared(many, channels: (0..<45).map { channel("m\($0)") })
        let cards = page.continueWatchingEntries(from: crowd, unresolvedEpisodeAllowed: nil)
        #expect(cards.count == HomeContent.continueWatchingLimit && name(cards.first) == "channel:m0")
    }
}
