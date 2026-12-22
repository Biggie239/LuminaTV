import Foundation
import SwiftData
import Testing
import IPTVModels
@testable import IPTVSync
@testable import IPTVPlayer_iOS

/// B-908 P6-4b (Plan §30.d CW5, CW6, CW-U, CW-U2, CW-X, CH5-S): der Blocklauf der Weiterschauen-Reihe für Serien, direkt aus
/// der Test-Task über `HomeContinueTitles.entries` mit gezählten Händen. Die Emission ist die echte Regel der Seite
/// (`continueEmission`); die Elternserien sind erfundene Werte (`parentKeys`: fehlt ein Eintrag, ist die Elternserie gesperrt
/// oder ausgeblendet und bekommt keine Identität). Alle Fixtures sind erfunden.
@MainActor
@Suite struct HomeContinueSeriesHostedTests {
    private let source = UUID()
    private var page: HomeContent { HomeContent(activeSourceID: source, sceneID: UUID()) }

    @MainActor final class Rig {
        var rows: [WatchProgress] = []
        /// Elternserie → Titel-Kennung; fehlt sie, bekommt die Elternserie keine Identität (gesperrt, ausgeblendet, Stempel).
        var parentKeys: [String: String] = [:]
        var enforcing = false
        /// Unter greifender Sperre: die Folgen, die der Resolver erlaubt (nur offene Folgen werden ihm vorgelegt).
        var allowed: Set<String> = []
        var joinCalls: [[String]] = []
        var parentCalls: [[String]] = []
    }

    private func episode(
        _ rig: Rig, _ id: String, title: String, parent: String? = nil, key: String? = nil, removed: Bool = false, finished: Bool = false
    ) {
        let row = WatchProgress(
            streamID: id, sourceID: source, kind: .series, displayTitle: "\(title) — Folge", episodeSeriesTitle: title
        )
        row.hiddenFromContinueWatching = removed
        row.finished = finished
        if let key, let parent {
            TitleGroupingReleaseGate.$testOverride.withValue(true) {
                _ = SyncedTitleFields.fill(row, titleKey: key, seasonNumber: 1, episodeNumber: 1, parentSeriesStreamID: parent)
            }
        }
        rig.rows.append(row)
        if !removed, !finished { rig.allowed.insert(id) }
    }

    private func prepared(_ rig: Rig) -> ContinueCandidates {
        var seen = Set<String>()
        let open = rig.rows.filter { !$0.finished && !$0.hiddenFromContinueWatching && seen.insert($0.streamID).inserted }
        return ContinueCandidates(
            candidates: open.map { ($0, ChannelLookupKey(streamID: $0.streamID, sourceID: source, kindRawValue: $0.kind.rawValue)) },
            lookup: ChannelLookupResult(visible: [:], sourceHiddenKeys: []), sourceHiddenSeriesTitles: []
        )
    }

    private func hands(_ rig: Rig, parents: TitleListAnchors.Reading? = nil) -> HomeContinueTitles.Hands {
        let page = page
        return HomeContinueTitles.Hands(
            emit: { row, key, prepared, ignoresVerdict in
                let gate: ((ProgressKey) -> Bool)? = rig.enforcing ? { rig.allowed.contains($0.streamID) } : nil
                return page.continueEmission(
                    row: row, lookupKey: key, prepared: prepared, hiddenKeys: [], unresolvedEpisodeAllowed: ignoresVerdict ? nil : gate
                )
            },
            join: { keys in
                rig.joinCalls.append(keys.map(\.streamID))
                return ChannelLookupResult(visible: [:], sourceHiddenKeys: [])
            },
            channels: { _, _ in .none },
            parents: { rows, sourceID in
                rig.parentCalls.append(rows.map(\.streamID))
                let found = rows.compactMap { row in
                    rig.parentKeys[row.streamID].flatMap { TitleListIdentity(sourceID: sourceID, kind: .series, titleKey: $0) }.map { (row.streamID, $0) }
                }
                return TitleListAnchors.Reading(identities: Dictionary(uniqueKeysWithValues: found), generation: nil, hiddenMark: [])
            }
        )
    }

    private func run(_ rig: Rig, limit: Int = 40) -> [String] {
        let inputs = HomeContinueTitles.Inputs(
            rows: rig.rows, prepared: prepared(rig), visibleKinds: Set(ChannelKind.allCases), visibleSources: [source], limit: limit,
            isEnforcing: rig.enforcing
        )
        return HomeContinueTitles.entries(inputs, hands: hands(rig)).map(name)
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

    /// CW5: Zwei Fassungen einer Serie (verschiedene Serientitel, Elternserien gleicher Kennung), beide offen: Die jüngste offene
    /// Folge ist die Karte; die Basis zeigt zwei. Rot: Serien bekommen die heutige Identität (zwei Karten).
    @Test func cw5TheYoungestOpenEpisodeRepresentsTheSeriesTitle() {
        let rig = Rig()
        rig.parentKeys = ["pA": "t:1", "pB": "t:1"]
        episode(rig, "e1", title: "Alpha", parent: "pA", key: "t:1")
        episode(rig, "e2", title: "Alpha DE", parent: "pB", key: "t:1")
        #expect(run(rig) == ["e1"])
        #expect(basis(rig) == ["e1", "e2"])
    }

    /// CW6: Die jüngste Zeile des Titels ist „entfernt“: Der Titel fehlt. Eine **fertige** Folge unterdrückt nichts. Rot: eine
    /// fertige Folge als Unterdrücker.
    @Test func cw6ARemovedYoungestRowSuppressesTheTitleAndADoneEpisodeSuppressesNothing() {
        let rig = Rig()
        rig.parentKeys = ["pA": "t:1", "pB": "t:1"]
        episode(rig, "e1", title: "Alpha", parent: "pA", key: "t:1", removed: true)
        episode(rig, "e2", title: "Alpha DE", parent: "pB", key: "t:1")
        #expect(run(rig).isEmpty)
        let other = Rig()
        other.parentKeys = rig.parentKeys
        episode(other, "e1", title: "Alpha", parent: "pA", key: "t:1", finished: true)
        episode(other, "e2", title: "Alpha DE", parent: "pB", key: "t:1")
        #expect(run(other) == ["e2"])
    }

    /// CW-U (O7, F-12): Eine ungestempelte Folge übernimmt die Kennung ihrer gestempelten Geschwister, hier **über die Blockgrenze**
    /// (gestempelt in Block 1, ungestempelt in Block 2): ein Bündel. Zwei Elternserien mit verschiedenen Kennungen: Die
    /// ungestempelte behält die heutige Identität. Rot: Eingabe der Vereinigung nur aus dem eigenen Block (u bleibt eine Karte).
    @Test func cwUAnUnstampedEpisodeJoinsItsStampedSiblingsAcrossTheBlockBorder() {
        let rig = Rig()
        rig.parentKeys = ["pA": "t:1"]
        episode(rig, "s", title: "Alpha", parent: "pA", key: "t:1")
        for index in 0..<49 { episode(rig, "f\(index)", title: "Anders \(index)") }
        episode(rig, "u", title: "Alpha")
        #expect(run(rig, limit: 100) == ["s"] + (0..<49).map { "f\($0)" }, "u ist im Bündel von s")
        #expect(rig.parentCalls.last == ["pA"], "die Elternserie des Geschwisters ging in den Abruf von Block 2")

        let split = Rig()
        split.parentKeys = ["pA": "t:1", "pB": "t:2"]
        episode(split, "u", title: "Alpha")
        episode(split, "s1", title: "Alpha", parent: "pA", key: "t:1")
        episode(split, "s2", title: "Alpha", parent: "pB", key: "t:2")
        #expect(run(split) == ["u", "s1", "s2"], "zwei Kennungen: keine Vereinigung")
    }

    /// CW-U2 (Q3): Unter greifender Sperre ändert eine gestempelte Zeile mit gesperrter Elternserie die Kartenzahl nicht
    /// (verglichen mit demselben Bestand ohne sie). Rot: Die gesperrte Zeile geht mit `nil` in die Vereinigung und bricht sie ab.
    @Test func cwU2ALockedStampedRowChangesNoCard() {
        func cards(withLockedRow: Bool) -> [String] {
            let rig = Rig()
            rig.enforcing = true
            rig.parentKeys = ["pA": "t:1"]
            episode(rig, "u", title: "Alpha")
            episode(rig, "s1", title: "Alpha", parent: "pA", key: "t:1")
            if withLockedRow {
                episode(rig, "s2", title: "Alpha", parent: "pL", key: "t:1")
                rig.allowed.remove("s2")
            }
            return run(rig)
        }
        #expect(cards(withLockedRow: true) == cards(withLockedRow: false))
        #expect(cards(withLockedRow: false) == ["u"])
    }

    /// CW-X (O8): Unter greifender Sperre zählt ein ungestempelter Unterdrücker nicht, ein gestempelter mit freier Elternserie
    /// zählt, mit gesperrter nicht; dem Join wird keine Xtream-Folge vorgelegt. Rot: ein Unterdrücker ohne Urteil wird gezählt.
    @Test func cwXUnderALockOnlyAStampedSuppressorWithAFreeParentCounts() {
        func cards(_ suppressor: (Rig) -> Void) -> ([String], [[String]]) {
            let rig = Rig()
            rig.enforcing = true
            rig.parentKeys = ["pA": "t:1", "pB": "t:1"]
            suppressor(rig)
            episode(rig, "open", title: "Alpha DE", parent: "pB", key: "t:1")
            return (run(rig), rig.joinCalls)
        }
        let unstamped = cards { episode($0, "x", title: "Alpha DE", removed: true) }
        #expect(unstamped.0 == ["open"], "ungestempelt zählt unter Sperre nicht")
        #expect(unstamped.1.isEmpty, "keine Xtream-Folge im Join")
        #expect(cards { episode($0, "x", title: "Alpha", parent: "pA", key: "t:1", removed: true) }.0.isEmpty, "freie Elternserie zählt")
        #expect(cards { episode($0, "x", title: "Alpha", parent: "pL", key: "t:1", removed: true) }.0 == ["open"], "gesperrte nicht")
    }

    /// Katalog mit der ausgeblendeten Elternserie `pH` (Kategorie „Versteckt“) und der freien `pF`, beide Kennung `t:1`.
    private func hiddenParentCatalog() throws -> ModelContainer {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let context = container.mainContext
        let generation = UUID()
        let meta = CachedSourceMeta(sourceID: source, lastRefreshedAt: Date())
        for kind in ChannelKind.allCases { meta.setActiveChannelGeneration(generation, for: kind) }
        meta.setTitleKeyVersion(TitleIdentity.ruleVersion, for: .series)
        context.insert(meta)
        for (id, group) in [("pH", "Versteckt"), ("pF", "Frei")] {
            context.insert(CachedChannelGroup(sourceID: source, kind: .series, groupTitle: group, channelCount: 1, generation: generation))
            context.insert(CachedChannel(
                streamID: id, name: "Alpha", groupTitle: group, kind: .series, sourceID: source, generation: generation, titleKey: "t:1"
            ))
        }
        context.insert(HiddenGroup(sourceID: source, kind: .series, groupTitle: "Versteckt"))
        try context.save()
        return container
    }

    private func runWithRealParents(_ rig: Rig, in context: ModelContext) -> [String] {
        let mode = TitleListMode(isGrouping: true, gate: .init(isOpen: true, generation: 0))
        var live = hands(rig)
        live.parents = { rows, sourceID in
            try HomeContinueTitles.parentReading(in: context, rows: rows, sourceID: sourceID, locks: .off, mode: mode)
        }
        let inputs = HomeContinueTitles.Inputs(
            rows: rig.rows, prepared: prepared(rig), visibleKinds: Set(ChannelKind.allCases), visibleSources: [source], limit: 40
        )
        return HomeContinueTitles.entries(inputs, hands: live).map(name)
    }

    /// CH5-S (F-5, L-27): Die Elternserie einer Xtream-Folge liegt in einer ausgeblendeten Kategorie: Sie **vertritt** nicht und
    /// **unterdrückt** nicht; die Karten sind, als gäbe es diese Elternserie nicht. Echter Anker mit echtem Katalog. Rot: Die
    /// Elternserien werden mit `.rowsAreListed` aufgelöst (dann bündelt die ausgeblendete mit der freien bzw. unterdrückt sie).
    @Test func ch5SAParentInAHiddenCategoryRepresentsAndSuppressesNothing() throws {
        let container = try hiddenParentCatalog()
        let context = container.mainContext
        let representing = Rig()
        episode(representing, "eH", title: "Alpha", parent: "pH", key: "t:1")
        episode(representing, "eF", title: "Alpha DE", parent: "pF", key: "t:1")
        #expect(runWithRealParents(representing, in: context) == ["eH", "eF"], "vertritt nicht: wie ohne die ausgeblendete Elternserie")
        let suppressing = Rig()
        episode(suppressing, "eH", title: "Alpha", parent: "pH", key: "t:1", removed: true)
        episode(suppressing, "eF", title: "Alpha DE", parent: "pF", key: "t:1")
        #expect(runWithRealParents(suppressing, in: context) == ["eF"], "unterdrückt nicht")
    }

    /// CW-M: Zwei M3U-Fassungen einer Serie (Verzeichniszeilen gleicher Kennung, je eine offene Folge ohne Stempel) werden über
    /// das Verzeichnis zu **einer** Karte (die jüngste); der Anker ist der echte (`directoryReading`) mit echtem Katalog. Rot: Die
    /// Verzeichnis-Identität wird nicht genutzt (zwei Karten wie in der Basis).
    @Test func cwMTwoM3UVersionsFoldViaTheDirectory() throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let context = container.mainContext
        let generation = UUID()
        let meta = CachedSourceMeta(sourceID: source, lastRefreshedAt: Date())
        for kind in ChannelKind.allCases { meta.setActiveChannelGeneration(generation, for: kind) }
        meta.setTitleKeyVersion(TitleIdentity.ruleVersion, for: .series)
        meta.seriesDirectoryTitleKeyVersion = TitleIdentity.ruleVersion
        context.insert(meta)
        var channels: [ChannelLookupKey: CachedChannel] = [:]
        for (index, (key, group)) in [("fa", "DE | Serien"), ("fb", "EN | Serien")].enumerated() {
            context.insert(CachedChannelGroup(sourceID: source, kind: .series, groupTitle: group, channelCount: 1, generation: generation))
            context.insert(CachedSeries(
                sourceID: source, groupTitle: group, seriesKey: key, displayTitle: "Alpha", importOrder: index, generation: generation,
                titleKey: "n:alpha|2020"
            ))
            let episode = CachedChannel(
                streamID: "\(key)-1", name: "Alpha S01E01", groupTitle: group, kind: .series, sourceID: source, seriesKey: key,
                seasonNumber: 1, episodeNumber: 1, importOrder: index, generation: generation, titleKey: ""
            )
            context.insert(episode)
            channels[ChannelLookupKey(streamID: episode.streamID, sourceID: source, kindRawValue: "series")] = episode
        }
        try context.save()
        let rig = Rig()
        episode(rig, "fb-1", title: "Alpha")
        episode(rig, "fa-1", title: "Alpha")
        let mode = TitleListMode(isGrouping: true, gate: .init(isOpen: true, generation: 0))
        var live = hands(rig)
        live.directories = { refs, sourceID in
            try HomeContinueTitles.directoryReading(in: context, refs: refs, sourceID: sourceID, locks: .off, mode: mode)
        }
        let world = ContinueCandidates(
            candidates: prepared(rig).candidates, lookup: ChannelLookupResult(visible: channels, sourceHiddenKeys: []),
            sourceHiddenSeriesTitles: []
        )
        let inputs = HomeContinueTitles.Inputs(
            rows: rig.rows, prepared: world, visibleKinds: Set(ChannelKind.allCases), visibleSources: [source], limit: 40,
            hasEpisodeRows: { _ in true }
        )
        #expect(HomeContinueTitles.entries(inputs, hands: live).map(name) == ["fb-1"])
    }
}
