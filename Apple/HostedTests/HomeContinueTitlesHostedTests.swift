import Foundation
import Testing
import IPTVModels
@testable import IPTVSync
@testable import IPTVPlayer_iOS

/// B-908 P6-4a-2 (Plan §30.d CW7, CW8, CW-S, CW-L, CH1, CH3 bis CH5, CH8): der Blocklauf der Weiterschauen-Reihe, direkt aus
/// der Test-Task über `HomeContinueTitles.entries` mit gezählten Händen. Die Emission ist die echte Regel der Seite
/// (`continueEmission`); Join und Anker sind Nachbauten über erfundene Werte. Alle Fixtures sind erfunden.
@MainActor
@Suite struct HomeContinueTitlesHostedTests {
    private let source = UUID()
    private let generation = UUID()
    private var page: HomeContent { HomeContent(activeSourceID: source, sceneID: UUID()) }

    /// Eine Bühne: Fortschrittszeilen (jüngste zuerst), ein Katalog, gesperrte Streams (fehlen im Join wie unter greifender
    /// Sperre), die Titel-Kennung je Stream (der Anker) und Zähler der Abrufe.
    @MainActor final class Rig {
        var rows: [WatchProgress] = []
        var catalog: [String: CachedChannel] = [:]
        var locked: Set<String> = []
        var hiddenGroups: Set<HiddenGroupKey> = []
        var anchorKeys: [String: String] = [:]
        var anchorFails = false
        var joinCalls: [[String]] = []
        var anchorCalls: [[String]] = []
    }

    private func channel(_ id: String, group: String = "G") -> CachedChannel {
        CachedChannel(streamID: id, name: "Film \(id)", groupTitle: group, kind: .vod, sourceID: source, generation: generation)
    }

    /// Fügt einen Film hinzu (die Reihenfolge der Aufrufe ist „jüngster zuerst“); `title` ist die Kennung des Ankers.
    private func addFilm(
        _ rig: Rig, _ id: String, title: String? = nil, done: Bool = false, removed: Bool = false, group: String = "G",
        inCatalog: Bool = true, locked: Bool = false
    ) {
        let row = WatchProgress(streamID: id, sourceID: source, kind: .vod)
        row.finished = done
        row.hiddenFromContinueWatching = removed
        rig.rows.append(row)
        if inCatalog { rig.catalog[id] = channel(id, group: group) }
        if locked { rig.locked.insert(id) }
        if let title { rig.anchorKeys[id] = title }
    }

    private func addEpisode(_ rig: Rig, _ id: String, series: String, removed: Bool = false) {
        let row = WatchProgress(
            streamID: id, sourceID: source, kind: .series, displayTitle: "\(series) — Folge", episodeSeriesTitle: series
        )
        row.hiddenFromContinueWatching = removed
        rig.rows.append(row)
    }

    private func key(_ id: String, _ kind: ChannelKind = .vod) -> ChannelLookupKey {
        ChannelLookupKey(streamID: id, sourceID: source, kindRawValue: kind.rawValue)
    }

    /// Das Ergebnis von `continueCandidates` für die Bühne: die offenen Zeilen je Stream (jüngste) und ihr Join.
    private func prepared(_ rig: Rig) -> ContinueCandidates {
        var seen = Set<ProgressKey>()
        var candidates: [(row: WatchProgress, key: ChannelLookupKey)] = []
        for row in rig.rows {
            let progress = ProgressKey(streamID: row.streamID, sourceID: source, kindRawValue: row.kind.rawValue)
            guard seen.insert(progress).inserted, !row.finished, !row.hiddenFromContinueWatching else { continue }
            candidates.append((row, key(row.streamID, row.kind)))
        }
        return ContinueCandidates(
            candidates: candidates, lookup: lookup(rig, keys: candidates.filter { $0.row.kind != .series }.map(\.key)),
            sourceHiddenSeriesTitles: []
        )
    }

    private func lookup(_ rig: Rig, keys: [ChannelLookupKey]) -> ChannelLookupResult {
        let found = keys.compactMap { key in
            rig.catalog[key.streamID].flatMap { rig.locked.contains(key.streamID) ? nil : (key, $0) }
        }
        return ChannelLookupResult(visible: Dictionary(uniqueKeysWithValues: found), sourceHiddenKeys: [])
    }

    private func hands(_ rig: Rig) -> HomeContinueTitles.Hands {
        let page = page
        let hidden = rig.hiddenGroups
        return HomeContinueTitles.Hands(
            emit: { row, key, prepared, _ in
                page.continueEmission(
                    row: row, lookupKey: key, prepared: prepared, hiddenKeys: hidden, unresolvedEpisodeAllowed: nil
                )
            },
            join: { keys in
                rig.joinCalls.append(keys.map(\.streamID))
                return self.lookup(rig, keys: keys)
            },
            channels: { rows, sourceID in
                rig.anchorCalls.append(rows.map(\.streamID))
                if rig.anchorFails { throw CancellationError() }
                let found = rows.compactMap { row in
                    rig.anchorKeys[row.streamID].flatMap {
                        TitleListIdentity(sourceID: sourceID, kind: .vod, titleKey: $0)
                    }.map { (row.streamID, $0) }
                }
                return TitleListAnchors.Reading(identities: Dictionary(uniqueKeysWithValues: found), generation: nil, hiddenMark: nil)
            }
        )
    }

    private func inputs(_ rig: Rig, limit: Int = 40) -> HomeContinueTitles.Inputs {
        HomeContinueTitles.Inputs(
            rows: rig.rows, prepared: prepared(rig), visibleKinds: Set(ChannelKind.allCases), visibleSources: [source], limit: limit
        )
    }

    private func run(_ rig: Rig, limit: Int = 40) -> [String] {
        HomeContinueTitles.entries(inputs(rig, limit: limit), hands: hands(rig)).map(name)
    }

    private func basis(_ rig: Rig) -> [String] {
        page.continueWatchingEntries(from: prepared(rig), unresolvedEpisodeAllowed: nil).map(name)
    }

    private func name(_ entry: ContinueWatchingEntry) -> String {
        switch entry {
        case .channel(let channel, _, _): channel.streamID
        case .episode(let row, _, _, _, _): row.streamID
        }
    }

    /// Zwei Fassungen eines Films: die jüngere offene ist die Karte; eine jüngere „fertige“ unterdrückt die ältere offene;
    /// ohne Identität bleibt jede Zeile eine Karte wie heute. Rot, wenn der Anker nicht gefragt oder die Faltung fehlt.
    @Test func theYoungestVisibleVersionRepresentsTheTitle() {
        let rig = Rig()
        addFilm(rig, "a", title: "t1")
        addFilm(rig, "b", title: "t1")
        addFilm(rig, "c")
        addFilm(rig, "d", title: "t2", done: true)
        addFilm(rig, "e", title: "t2")
        #expect(run(rig) == ["a", "c"], "t1 einmal (a), c ohne Identität, t2 unterdrückt")
        #expect(basis(rig) == ["a", "b", "c", "e"], "die Basis zeigt jede offene Zeile")
    }

    /// CW7: 250 offene und 250 fertige Zeilen. In den ersten 150 Paaren steht der Unterdrücker vor der offenen Fassung (kein
    /// Titel), in den letzten 100 danach (Karte). 40 Karten kommen aus den Paaren ab Zeile 300, also jenseits von 200
    /// Streams; je Block ein gebündelter Join der Unterdrücker und ein Ankerabruf. Rot, wenn ein Aufruf mit Gesamtdeckel
    /// bündelt oder die Unterdrückung fehlt.
    @Test func cw7ManyRowsSuppressAndBundleBeyondTwoHundredStreamsInCountedBlocks() {
        let rig = Rig()
        for pair in 0..<250 {
            if pair < 150 {
                addFilm(rig, "d\(pair)", title: "t\(pair)", done: true)
                addFilm(rig, "o\(pair)", title: "t\(pair)")
            } else {
                addFilm(rig, "o\(pair)", title: "t\(pair)")
                addFilm(rig, "d\(pair)", title: "t\(pair)", done: true)
            }
        }
        let cards = run(rig)
        #expect(cards == (150..<190).map { "o\($0)" })
        #expect(rig.joinCalls.count == 8 && rig.anchorCalls.count == 8, "acht Blöcke zu 50 Zeilen")
        #expect(rig.joinCalls.allSatisfy { $0.allSatisfy { $0.hasPrefix("d") } && $0.count == 25 }, "gejoint werden nur Unterdrücker")
    }

    /// CW8: Hinter dem Not-Ventil (8 Blöcke) gilt die heutige Regel je Stream: Der Rest bekommt keinen Ankerabruf und keine
    /// Faltung. Rot, wenn das Ventil fehlt (dann würden die Filme des Rests gefaltet oder gar nicht erreicht).
    @Test func cw8BehindTheReliefValveTheTodaysRulePerStreamApplies() {
        let rig = Rig()
        for index in 0..<400 { addFilm(rig, "x\(index)", inCatalog: false) }
        for index in 0..<50 { addFilm(rig, "y\(index)", title: "same") }
        #expect(run(rig) == (0..<40).map { "y\($0)" }, "ohne Identität zeigt jeder Stream des Rests seine Karte")
        #expect(rig.anchorCalls.isEmpty, "im Rest keine Auflösung")
    }

    /// CW-S (Q2): Tor auf, zwei Folgen derselben Serie offen, dazu eine entfernte: Karten und Reihenfolge wie die Basis. Rot,
    /// wenn Serien im Blocklauf keine Identität bekommen (zwei Karten).
    @Test func cwSASeriesStaysBundledExactlyLikeTheBase() {
        let rig = Rig()
        addEpisode(rig, "e1", series: "Serie A")
        addFilm(rig, "f1")
        addEpisode(rig, "e2", series: "Serie A")
        addEpisode(rig, "e3", series: "Serie A", removed: true)
        #expect(run(rig) == ["e1", "f1"])
        #expect(run(rig) == basis(rig))
    }

    /// CW-L (F-8): Bei 60 offenen Zeilen und drei Unterdrückern joint der Blocklauf nur die Unterdrücker, keine offene Zeile
    /// ein zweites Mal. Rot, wenn je Block alle Zeilen gejoint werden.
    @Test func cwLOnlyTheSuppressorsAreJoinedAgain() {
        let rig = Rig()
        for index in 0..<60 { addFilm(rig, "o\(index)", title: "t\(index)") }
        for index in 0..<3 { addFilm(rig, "d\(index)", title: "t\(index)", done: true) }
        addFilm(rig, "last", title: "tLast")
        _ = run(rig, limit: 100)
        #expect(rig.joinCalls.flatMap { $0 } == ["d0", "d1", "d2"])
    }

    /// CH1: Ohne Betriebsart (`titles == nil`) ruft die Seite weder Anker noch den Blocklauf: dieselben Karten wie die Basis,
    /// Zählnaht 0. Rot, wenn der Blocklauf ohne Betriebsart läuft.
    @Test func ch1WithoutAModeThePageCallsNoAnchorAndRunsTheBase() {
        let scene = UUID()
        let page = HomeContent(activeSourceID: source, sceneID: scene)
        var anchorCalls = 0
        var hooks = HomeTitleListProbe.Hooks()
        hooks.anchorCall = { _ in anchorCalls += 1 }
        HomeTitleListProbe.hooks[scene] = hooks
        defer { HomeTitleListProbe.hooks[scene] = nil }
        let rig = Rig()
        addFilm(rig, "a", title: "t1")
        addFilm(rig, "b", title: "t1")
        let entries = page.continueWatchingEntries(from: prepared(rig), unresolvedEpisodeAllowed: nil, titles: nil)
        #expect(entries.map(name) == ["a", "b"] && anchorCalls == 0)
    }

    /// CH3 (E4): Die gesperrte Fassung ist jünger und „fertig“, die freie ältere offen, die Sperre greift (die gesperrte Zeile
    /// fehlt im Join): Die freie Karte steht. Rot, wenn die Faltung vor dem Sperrfilter läuft.
    @Test func ch3ALockedYoungerDoneVersionSuppressesNothing() {
        let rig = Rig()
        addFilm(rig, "locked", title: "t1", done: true, locked: true)
        addFilm(rig, "free", title: "t1")
        #expect(run(rig) == ["free"])
    }

    /// CH4: Dasselbe in offener Sitzung (die Zeile ist im Join): Der Titel fehlt; nach dem Wieder-Sperren steht die freie
    /// Karte (Kosten 1 aus E19, hält die Grenze fest).
    @Test func ch4InAnOpenSessionTheTitleIsMissingAndAfterRelockingTheFreeCardStands() {
        let rig = Rig()
        addFilm(rig, "locked", title: "t1", done: true)
        addFilm(rig, "free", title: "t1")
        #expect(run(rig).isEmpty)
        rig.locked.insert("locked")
        #expect(run(rig) == ["free"])
    }

    /// CH5: Die jüngere Fassung liegt in einer ausgeblendeten Kategorie: Sie unterdrückt nichts, die sichtbare vertritt.
    /// Rot, wenn die Faltung vor den Ausblendungen läuft.
    @Test func ch5AHiddenYoungerVersionSuppressesNothing() {
        let rig = Rig()
        rig.hiddenGroups = [HiddenGroupKey(sourceID: source, kind: .vod, groupTitle: "Versteckt")]
        addFilm(rig, "hiddenOne", title: "t1", done: true, group: "Versteckt")
        addFilm(rig, "visible", title: "t1")
        #expect(run(rig) == ["visible"])
    }

    /// CH8: Der Stempel ist nicht aktuell oder der Ankerabruf scheitert: keine Identitäten, also die Karten der Basis.
    @Test func ch8WithoutIdentitiesTheCardsAreTheBase() {
        let rig = Rig()
        addFilm(rig, "a", title: "t1")
        addFilm(rig, "b", title: "t1")
        addFilm(rig, "c", title: "t2", done: true)
        addFilm(rig, "d", title: "t2")
        rig.anchorKeys = [:]
        #expect(run(rig) == basis(rig))
        rig.anchorKeys = ["a": "t1", "b": "t1"]
        rig.anchorFails = true
        #expect(run(rig) == basis(rig))
        #expect(!rig.anchorCalls.isEmpty, "der Fehlerweg wurde wirklich gegangen")
    }
}
