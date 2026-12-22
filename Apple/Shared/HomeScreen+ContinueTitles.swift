import SwiftUI
import OSLog
import SwiftData
import IPTVModels
import IPTVSync

// B-908 P6-4a-2 und P6-4b (Plan §30.b D, §30.o): Weiterschauen mit **einer Karte je Titel**. Hinter dem Lese-Tor und dem
// Nutzerschalter („Doppelte Titel zusammenfassen“) vertritt die jüngste sichtbare, freie Fassung eines Titels (Film oder
// Serie) den Titel; ein jüngerer Stand „fertig“ (nur Film) oder „entfernt“ unterdrückt ältere offene Fassungen. Die Serien
// ruft der Blocklauf über `seriesVerdicts` (`HomeScreen+ContinueSeriesTitles.swift`). Ohne Betriebsart bleibt jede Zeile
// wörtlich der heutige Weg (`continueWatchingEntries(from:unresolvedEpisodeAllowed:)`).

/// Die Betriebsart der Weiterschauen-Reihe samt dem Sperrstand des Aufbaus (`nil` = der heutige Weg). Beides wird **einmal je
/// Reihenbau** gelesen und reist mit (Grundsatz 3).
struct ContinueTitleMode {
    let mode: TitleListMode
    let locks: ContentLockSnapshot
    /// B-908 P6-5-2a: Nur der eigene Durchlauf der Top-Shelf-Bühne setzt sie (derselbe Code, andere Grenzen).
    var stage: ContinueStageBound?
}

/// Die Grenzen des Durchlaufs für die Top-Shelf-Bühne: nur Filme (Folgen haben kein Sprungziel), und der Lauf endet, sobald
/// `limit` Karten stehen, die `accepts` (bühnentauglich) besteht. Eine Karte, die sie nicht besteht, vertritt ihren Titel
/// trotzdem (die Faltung bleibt dieselbe), zählt aber nicht und steht nicht im Ergebnis.
struct ContinueStageBound {
    let limit: Int
    let accepts: (ContinueWatchingEntry) -> Bool

    /// Nur Filme haben auf der Bühne ein Sprungziel (Folgen und Serien-Verzeichnisse nie).
    static let kinds: Set<ChannelKind> = [.vod]

    /// Die Arten, über die der eigene Durchlauf liest: die sichtbaren, beschränkt auf `kinds`.
    func allowedKinds(_ visible: Set<ChannelKind>) -> Set<ChannelKind> { visible.intersection(Self.kinds) }
}

extension HomeContent {
    /// Die Karten der Reihe in Betriebsart, **vor** dem Nachreichen der Serientitel (das macht der Aufrufer wie im heutigen
    /// Weg). Synchron, ohne `await` zwischen Join, Anker und Ergebnis.
    func foldedContinueEntries(
        from prepared: ContinueCandidates, unresolvedEpisodeAllowed: ((ProgressKey) -> Bool)?, titles: ContinueTitleMode
    ) -> [ContinueWatchingEntry] {
        notifyProbeContinueBlockRun()
        let visible = Set(ContentSectionVisibility.visibleKinds())
        let signpost = HomeContinueTitles.Signpost.begin()
        defer { HomeContinueTitles.Signpost.end(signpost) }
        let hiddenKeys = hiddenGroupKeys
        let hands = HomeContinueTitles.Hands(
            emit: { row, key, prepared, ignoresVerdict in
                continueEmission(
                    row: row, lookupKey: key, prepared: prepared, hiddenKeys: hiddenKeys,
                    unresolvedEpisodeAllowed: ignoresVerdict ? nil : unresolvedEpisodeAllowed
                )
            },
            join: { channelLookupResult(keys: $0, locks: titles.locks) },
            channels: { rows, sourceID in
                notifyProbeAnchorCall(isChannels: true)
                return try TitleListAnchors.channels(
                    in: modelContext, rows: rows, sourceID: sourceID, kind: .vod, locks: titles.locks, mode: titles.mode,
                    listing: .rowsAreListed
                )
            },
            parents: { rows, sourceID in
                notifyProbeAnchorCall(isChannels: true)
                return try HomeContinueTitles.parentReading(
                    in: modelContext, rows: rows, sourceID: sourceID, locks: titles.locks, mode: titles.mode
                )
            },
            directories: { refs, sourceID in
                notifyProbeAnchorCall(isChannels: false)
                return try HomeContinueTitles.directoryReading(
                    in: modelContext, refs: refs, sourceID: sourceID, locks: titles.locks, mode: titles.mode
                )
            }
        )
        return HomeContinueTitles.entries(
            HomeContinueTitles.Inputs(
                rows: watchProgressRows, prepared: prepared,
                visibleKinds: titles.stage.map { $0.allowedKinds(visible) } ?? visible,
                visibleSources: visibleSourceIDs, limit: titles.stage?.limit ?? Self.continueWatchingLimit,
                hasEpisodeRows: { sourceKind(for: $0) == .m3uURL }, isEnforcing: titles.locks.isEnforcing,
                accepts: titles.stage?.accepts ?? { _ in true }
            ),
            hands: hands
        )
    }
}

/// **Der Blocklauf**, statisch über Werte und Hände: Die Ansicht ruft ihn nur. Er läuft synchron und ohne `await` (Plan
/// §30.e R6): Zeilen und Anker eines Laufs stammen aus demselben Zug.
///
/// Reihenfolge je Block: erst der **Sperr- und Ausblendfilter** (`emit`: eine gesperrte oder ausgeblendete Zeile hat keine
/// Emission, verbraucht keine Kennung und unterdrückt nichts), dann die Identität der Filme aus dem Anker, **dann** die
/// Faltung. Die offenen Zeilen urteilen über den Join, der schon vorliegt (`prepared.lookup`, kein zweiter Join); gejoint
/// werden nur die Unterdrücker.
@MainActor
enum HomeContinueTitles {
    struct Inputs {
        /// Alle Fortschrittszeilen der aktiven Quelle, jüngste zuerst.
        let rows: [WatchProgress]
        /// Die offenen Kandidaten samt Join (Ergebnis von `continueCandidates`).
        let prepared: ContinueCandidates
        let visibleKinds: Set<ChannelKind>
        let visibleSources: Set<UUID>
        let limit: Int
        /// Ob die Folgen einer Quelle eigene Katalogzeilen sind (M3U). Sonst (Xtream) tragen sie ihre Elternserie.
        var hasEpisodeRows: (UUID) -> Bool = { _ in false }
        /// Ob eine Sperre greift: Dann zählt ein Serien-Unterdrücker nur über eine freie, gelistete Elternserie (O8).
        var isEnforcing = false
        /// Zählt nur Karten, die das Prädikat besteht (Top-Shelf-Durchlauf, B-908 P6-5-2a); Vorgabe: jede Karte.
        var accepts: (ContinueWatchingEntry) -> Bool = { _ in true }
    }

    /// Die Abrufe des Laufs. Produktiv die Emission der Seite, der Join mit dem Sperr-Urteil und die Anker; in Tests gezählt.
    /// `emit` bekommt `ignoresVerdict` für den Unterdrücker einer Xtream-Serie: Er hat keine Katalogzeile und keinen Urteilsstand
    /// des Resolvers (dem Resolver wird kein Unterdrücker vorgelegt); sein Urteil fällt über die Elternserie (`seriesVerdicts`).
    struct Hands {
        var emit: (WatchProgress, ChannelLookupKey, ContinueCandidates, _ ignoresVerdict: Bool) -> ContinueEmission?
        var join: ([ChannelLookupKey]) -> ChannelLookupResult
        var channels: (_ rows: [TitleListAnchors.Row], _ sourceID: UUID) throws -> TitleListAnchors.Reading
        /// Die Elternserien der Xtream-Folgen (Art `.series`, `.requireListedRow`) in einer eigenen Klammer.
        var parents: (_ rows: [TitleListAnchors.Row], _ sourceID: UUID) throws -> TitleListAnchors.Reading = { _, _ in .none }
        /// Die Verzeichniszeilen der M3U-Serien unter dem Verzeichnis-Stempel (`.rowsAreListed`).
        var directories: (_ refs: [SeriesDirectoryRef], _ sourceID: UUID) throws -> TitleListAnchors.DirectoryReading = { _, _ in .none }
    }

    /// Eine Zeile der Folge: die Fortschrittszeile, ihr Schlüssel und ob sie eine Karte oder ein Unterdrücker ist.
    struct Slot {
        let row: WatchProgress
        let key: ChannelLookupKey
        let state: TitleContinueFold.State
    }

    static func entries(_ inputs: Inputs, hands: Hands) -> [ContinueWatchingEntry] {
        let slots = slots(of: inputs)
        let plan = TitleContinueFold.walkPlan(
            slots.enumerated().map { TitleContinueFold.Item(index: $0, kind: $1.row.kind, storedTitleKey: $1.row.titleKey, state: $1.state) },
            blockSize: TitleContinueFold.blockSize, maxBlocks: TitleContinueFold.maxBlocks
        )
        var folder = TitleContinueFold.Folder()
        var cards: [ContinueWatchingEntry] = []
        let siblings = stampedParents(in: (plan.blocks.flatMap { $0 } + plan.tail).map { slots[$0] })
        for block in plan.blocks {
            let inBlock = block.map { slots[$0] }
            let emissions = emissions(of: inBlock, inputs: inputs, hands: hands)
            let identities = filmIdentities(of: inBlock, emissions: emissions, hands: hands)
            let verdicts = seriesVerdicts(of: inBlock, emissions: emissions, siblings: siblings, inputs: inputs, hands: hands)
            for (position, slot) in inBlock.enumerated() {
                guard let emission = emissions[position] else { continue }
                // Ein Serienplatz ohne Urteil zählt nicht (Unterdrücker unter greifender Sperre ohne freie Elternserie).
                if slot.row.kind == .series, verdicts[position]?.counts != true { continue }
                let identity: AnyHashable? = slot.row.kind == .series
                    ? verdicts[position]?.identity : identities[position].map { AnyHashable($0) }
                if folder.take(identity: identity, state: slot.state), inputs.accepts(emission.entry) {
                    cards.append(emission.entry)
                    if cards.count == inputs.limit { return cards }
                }
            }
        }
        // Hinter dem Not-Ventil gilt die heutige Regel je Stream (Serien bündeln weiter über ihre Serien-Identität).
        for index in plan.tail {
            let slot = slots[index]
            guard slot.state == .open, let emission = hands.emit(slot.row, slot.key, inputs.prepared, false) else { continue }
            if folder.take(identity: emission.seriesIdentity.map { AnyHashable($0) }, state: .open), inputs.accepts(emission.entry) {
                cards.append(emission.entry)
                if cards.count == inputs.limit { return cards }
            }
        }
        return cards
    }

    /// Die Zeilen der Folge, jüngste zuerst, je Stream nur die jüngste. Eine fertige oder entfernte **Film**-Zeile und eine
    /// **entfernte Serien**-Zeile sind Unterdrücker; eine fertige Folge und fertige oder entfernte Zeilen anderer Arten
    /// verbrauchen nur ihren Stream (wie heute).
    private static func slots(of inputs: Inputs) -> [Slot] {
        let open = Dictionary(
            inputs.prepared.candidates.map { (progressKey($0.row, $0.key.sourceID), $0) }, uniquingKeysWith: { first, _ in first }
        )
        var seen = Set<ProgressKey>()
        var slots: [Slot] = []
        for row in inputs.rows {
            guard inputs.visibleKinds.contains(row.kind), let sourceID = row.sourceID, inputs.visibleSources.contains(sourceID) else { continue }
            let key = progressKey(row, sourceID)
            guard seen.insert(key).inserted else { continue }
            if row.finished || row.hiddenFromContinueWatching {
                guard row.kind == .vod || (row.kind == .series && row.hiddenFromContinueWatching && !row.finished) else { continue }
                slots.append(Slot(
                    row: row, key: ChannelLookupKey(streamID: row.streamID, sourceID: sourceID, kindRawValue: row.kind.rawValue),
                    state: .done
                ))
            } else if let candidate = open[key] {
                slots.append(Slot(row: candidate.row, key: candidate.key, state: .open))
            }
        }
        return slots
    }

    private static func progressKey(_ row: WatchProgress, _ sourceID: UUID) -> ProgressKey {
        ProgressKey(streamID: row.streamID, sourceID: sourceID, kindRawValue: row.kind.rawValue)
    }

    /// Die Emission je Zeile des Blocks. Offene Zeilen urteilen über den vorhandenen Join, die Unterdrücker des Blocks
    /// werden **einmal gebündelt** gejoint (mit dem Sperr-Urteil des Aufbaus) und zählen nur, wenn ihre Zeile sichtbar und
    /// frei wäre.
    private static func emissions(of block: [Slot], inputs: Inputs, hands: Hands) -> [ContinueEmission?] {
        // Die Folgen einer Xtream-Quelle haben keine Katalogzeile unter ihrer Nummer: Sie gehen nie in den Join (B-876 PR 8).
        let suppressors = block.filter { $0.state == .done && ($0.row.kind != .series || inputs.hasEpisodeRows($0.key.sourceID)) }
        let joined = suppressors.isEmpty ? ChannelLookupResult(visible: [:], sourceHiddenKeys: []) : hands.join(suppressors.map(\.key))
        let suppressorWorld = ContinueCandidates(candidates: [], lookup: joined, sourceHiddenSeriesTitles: [])
        return block.map { slot in
            let world = slot.state == .open ? inputs.prepared : suppressorWorld
            return hands.emit(slot.row, slot.key, world, isXtreamSuppressor(slot, inputs: inputs))
        }
    }

    private static func isXtreamSuppressor(_ slot: Slot, inputs: Inputs) -> Bool {
        slot.state == .done && slot.row.kind == .series && !inputs.hasEpisodeRows(slot.key.sourceID)
    }

    /// Die Titel-Identität je Position des Blocks, nur für Filme **mit Emission** (Filter vor dem Bündeln) und über den
    /// Anker (`.rowsAreListed`, ein Abruf je Quelle). Ein Lesefehler oder ein nicht aktueller Stempel heißt: keine Identität,
    /// also die heutige Regel je Stream.
    private static func filmIdentities(of block: [Slot], emissions: [ContinueEmission?], hands: Hands) -> [Int: TitleListIdentity] {
        var bySource: [UUID: [(position: Int, row: TitleListAnchors.Row)]] = [:]
        for (position, slot) in block.enumerated() where slot.row.kind == .vod && emissions[position] != nil {
            bySource[slot.key.sourceID, default: []].append((
                position, TitleListAnchors.Row(streamID: slot.row.streamID, storedTitleKey: slot.row.titleKey)
            ))
        }
        var result: [Int: TitleListIdentity] = [:]
        for (sourceID, items) in bySource {
            guard let reading = try? hands.channels(items.map(\.row), sourceID) else { continue }
            for item in items {
                if let identity = reading.identities[item.row.streamID] { result[item.position] = identity }
            }
        }
        return result
    }

    /// Messpunkt „Blocklauf der Weiterschauen-Reihe“ (`HomeTitleBundling`): ein fester Name, keine Inhalte (Plan §30.o).
    enum Signpost {
        private static let signposter = OSSignposter(subsystem: "de.lokalwerk.iptv", category: "HomeTitleBundling")

        static func begin() -> OSSignpostIntervalState {
            signposter.beginInterval("ContinueBlockRun", id: signposter.makeSignpostID())
        }

        static func end(_ state: OSSignpostIntervalState) { signposter.endInterval("ContinueBlockRun", state) }
    }
}
