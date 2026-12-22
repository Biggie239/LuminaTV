import Foundation
import SwiftData
import IPTVModels

/// **Nachstempeln der Titel-Kennung an Altzeilen** (B-908 P7-3a-1, Plan §31.2 Grundsätze 4 bis 9, Teil C):
/// Fortschritte und Favoriten, die ohne Kennung entstanden sind (vor dem Update oder von einem alten Build), bekommen sie
/// **lokal und ohne Netz** aus dem Katalog. Dieser Stand deckt **Filme**, **Stream-Favoriten** (Film, Xtream-Serie) und
/// (P7-3a-2) die **M3U-Folge** und den **M3U-Serien-Favoriten**; dazu Xtream-Folgen (3b-1). Das eigene Tor ist
/// seit P7-6 offen. Der Koordinator prüft es vor dem Aufruf.
///
/// **Ein Stempel ist nicht rückholbar.** Deshalb gelten, in dieser Reihenfolge ihrer Schärfe:
/// 1. **Alles an der Schreibstelle.** Je Stapel, im Nutzerdatentor, synchron und ohne `await`: Reset-Epoche, Quelle,
///    Import, Schreib-Tor samt Generation, Nachstempel-Tor, Nutzerschalter (E42) — und noch einmal unmittelbar vor dem
///    ersten Zuweisen. Bei Fehler oder Abbruch wird nichts geschrieben.
///    **Die Regel für Titelfelder (Katalogklammer):** Geschrieben wird nur unter dem Nutzerdaten-Tor **und** der
///    Katalog-Schreibklammer der Quelle, genommen per Sofortversuch (`SourceWriteGate.withCatalogBracketIfFree`, kein Warten).
///    Der Beleg gilt mit der Katalog-Revision (`CatalogRevision`): vor den Belegen gerade gemerkt, in der Klammer
///    unverändert. Besetzt heißt: kein Stempel (`EndReason.busy`), und der Lauf hält nie ein Tor, während er auf eines wartet.
/// 2. **Eine Belegregel:** Der Nachweis ist ausschließlich `TitleProof` (Anker mit eindeutiger Kennung, in der Klammer mit
///    Kennungs-Stempel davor und danach). Keine zweite Regel, kein Raten aus Titeln (`displayTitle` zählt nie).
/// 3. **Je Identität alles oder nichts.** Alle Zeilen einer Identität (auch vollständige Duplikate) werden im Tor frisch
///    gelesen; widerspricht eine dem Beleg, wird für die ganze Identität nichts ergänzt.
/// 4. **Nur Leeres, nur über `SyncedTitleFields.fill` (K1).** `updatedAt`, `addedAt` und `sortIndex` bleiben unberührt.
/// 5. **Frischer `ModelContext` je Stapel.** Nichts aus der Planphase oder einem früheren Lauf wird wiederverwendet.
/// 6. **Gedeckelt (Regel 7):** Die Planphase liest nur Kennungen und Sortierfelder (`propertiesToFetch`; `fetchIdentifiers` verträgt keine Sortierung), seitenweise; höchstens `scanCap` gelesene und `stampCap`
///    gestempelte Zeilen je Lauf. Nicht belegbare Zeilen verbrauchen nur Lesebudget.
/// 7. **Sperrblind, ohne Wirkung auf das Sperr-Urteil (K1, E4):** Der Katalog wird mit `filter: .open` gelesen, nichts wird
///    gezeigt; ob eine gestempelte Zeile zählt, entscheiden weiter die Leser über freie Anker.
/// 8. **Nichts im Protokoll:** keine Titel, Kennungen oder Nummern; die Standangaben im Bericht bleiben im Speicher.
@ModelActor
public actor TitleStamping {
    /// Die Deckel eines Laufs. Tests setzen kleinere über `Probe.limits`.
    struct Limits: Sendable, Equatable {
        var pageSize = 500
        var scanCap = 20_000
        var stampCap = 2_000
        var batchSize = 30
        var listDecodeCap = 300
    }

    public enum StampClass: Sendable, Hashable { case film, streamFavorite, m3uEpisode, m3uSeriesFavorite, xtreamEpisode }

    /// Warum ein Lauf vorzeitig endete (Fehler und Abbruch werfen, sie stehen hier nicht).
    public enum EndReason: Sendable, Equatable {
        /// Schreib-Tor oder Nachstempel-Tor zu.
        case gate
        /// Nutzerschalter „aus“ (E42).
        case switchOff
        /// Die Generation des Schreib-Tors hat gewechselt.
        case generation
        /// Quelle gelöscht.
        case source
        /// Reset läuft oder hat begonnen.
        case reset
        /// Ein Import der Quelle läuft oder lag seit Laufbeginn dazwischen.
        case importing
        /// Der Katalog, unter dem ein Beleg gelesen wurde, ist überholt (Katalog-Revision der Quelle, auch unter gleicher
        /// Generation; oder ein Katalogschreiber läuft schon beim Beleg).
        case catalog
        /// Die Katalog-Schreibklammer der Quelle war besetzt (Sofortversuch, kein Warten): ein Katalogschreiber der Quelle
        /// oder ein Tabellen-Scan läuft. Nichts wird gestempelt und nichts gemerkt.
        case busy
        case lists
    }

    public struct Report: Sendable, Equatable {
        public var progressStamped = 0
        public var favoritesStamped = 0
        /// Gelesene Kennungen der Planphase.
        public var scanned = 0
        /// Ein Deckel (Lese- oder Stempelbudget) hat den Lauf begrenzt.
        public var cappedEarly = false
        public var ended: EndReason?
        var keys: [StampClass: StampKey] = [:]
        var windowEpoch = 0

        mutating func add(_ stamped: Int, to cls: StampClass) {
            switch cls {
            case .film, .m3uEpisode, .xtreamEpisode: progressStamped += stamped
            case .streamFavorite, .m3uSeriesFavorite: favoritesStamped += stamped
            }
        }
    }

    // MARK: - Lauf

    /// Stempelt die Altzeilen einer Quelle.
    /// Wirft nur Abbruch und Fehler des Nachweises oder des Speicherns (der Stapel ist dann zurückgerollt).
    @discardableResult
    public func stamp(sourceID: UUID) async throws -> Report {
        try await stamp(sourceID: sourceID, skipping: [])
    }

    func stamp(sourceID: UUID, skipping: Set<StampClass>) async throws -> Report {
        var report = Report()
        // 1. Tore und Schalter, vor jedem Zugriff.
        let writeGate = TitleGroupingReleaseGate.snapshot
        let quiesce = ActivityQuiesce.current
        var draft = Run(
            sourceID: sourceID, sourceKind: .m3uURL, quiesce: quiesce, resetEpoch: quiesce.epoch,
            windowEpoch: ImportActivityRegistry.shared.windowEpoch(sourceID: sourceID), writeGate: writeGate,
            limits: Self.limits, defaults: Self.defaults
        )
        // 2. Reset, Import, Quelle.
        try Task.checkCancellation()
        if let reason = admission(draft) { report.ended = reason; return try finished(report) }  // vor jedem Zugriff
        let planContext = ModelContext(modelContainer)
        planContext.autosaveEnabled = false
        guard let source = try Self.lookupSource(sourceID, in: planContext) else { report.ended = .source; return try finished(report) }
        guard source.kind != .stalker else { return try finished(report) }
        draft.sourceKind = source.kind
        let run = draft

        // 3. Planen: nur Kennungen, seitenweise, neueste zuerst.
        let classes = Self.classes(for: run.sourceKind).filter { !skipping.contains($0) }
        report.keys = try Self.currentKeys(sourceID: sourceID, in: planContext).filter { classes.contains($0.key) }
        report.windowEpoch = run.windowEpoch
        var budget = run.limits.scanCap
        var plans: [(StampClass, [PersistentIdentifier])] = []
        for cls in classes {
            let planned = try plan(cls, run: run, budget: &budget, context: planContext)
            plans.append((cls, planned.ids))
            report.scanned += planned.read
            report.cappedEarly = report.cappedEarly || planned.capped
        }
        Self.seam(.afterPlan)

        // 4. Stapel im Nutzerdatentor. Das Verzeichnis (M3U) lebt über Stapel, solange die Katalog-Revision gleich bleibt.
        var cache = EvidenceCache()
        for (cls, ids) in plans {
            let done = try await runClass(cls, ids, run: run, cache: &cache, report: &report)
            if done { break }
        }
        return try finished(report)
    }

    private static func lookupSource(_ sourceID: UUID, in context: ModelContext) throws -> Source? {
        seam(.source)
        var query = FetchDescriptor<Source>(predicate: #Predicate { $0.id == sourceID })
        query.fetchLimit = 1
        return try context.fetch(query).first
    }

    /// Jeder Rückgabeweg: Ein Abbruch seit dem letzten Stapel wirft, statt einen Bericht zu liefern.
    private func finished(_ report: Report) throws -> Report {
        try Task.checkCancellation()
        return report
    }

    // MARK: - Planen

    /// Alles, was ein Lauf festhält und im Tor erneut mit der Welt von jetzt vergleicht.
    struct Run: Sendable {
        let sourceID: UUID
        var sourceKind: SourceKind
        let quiesce: ActivityQuiesce
        let resetEpoch: UInt64
        /// Importfenster der Quelle bei Laufbeginn: Jeder Import seit dann (auch ein ganz beendeter) überholt den Lauf.
        let windowEpoch: Int
        let writeGate: TitleGroupingReleaseGate.Snapshot
        let limits: Limits
        let defaults: UncheckedDefaults
        /// Katalog-Revision der Quelle, vor den Belegen des Stapels gemerkt (`runBatch` setzt sie je Stapel).
        var revision: UInt64 = 0
    }

    /// Die Tore und der Schalter von jetzt gegen die des Laufbeginns, synchron. `nil` heißt: weiter.
    func admission(_ run: Run) -> EndReason? {
        guard TitleGroupingReleaseGate.snapshot.isOpen, TitleStampingReleaseGate.isOpen else { return .gate }
        guard TitleGroupingUserSetting.isEnabled(in: run.defaults.value) else { return .switchOff }
        guard TitleGroupingReleaseGate.snapshot.generation == run.writeGate.generation, run.writeGate.isOpen else {
            return .generation
        }
        guard run.quiesce.mayStart(), run.quiesce.epoch == run.resetEpoch else { return .reset }
        guard ImportActivityRegistry.shared.isWindowQuiet(sourceID: run.sourceID, since: run.windowEpoch) else {
            return .importing
        }
        return nil
    }

    private struct PlanPage {
        var ids: [PersistentIdentifier]
        var read: Int
        var capped: Bool
    }

    /// Eine Seite nach der anderen, solange das Lesebudget reicht.
    private func plan(
        _ cls: StampClass, run: Run, budget: inout Int, context: ModelContext
    ) throws -> PlanPage {
        var ids: [PersistentIdentifier] = []
        var seen = Set<PersistentIdentifier>()
        var offset = 0
        var read = 0
        var capped = false
        while budget > 0 {
            try Task.checkCancellation()
            let take = min(run.limits.pageSize, budget)
            Self.seam(.plan)
            let page = try fetchPlanPage(cls, run: run, limit: take, offset: offset, context: context)
            budget -= page.count
            read += page.count
            offset += page.count
            for id in page where seen.insert(id).inserted { ids.append(id) }
            if page.count < take { break }
            if budget == 0 { capped = true }
        }
        return PlanPage(ids: ids, read: read, capped: capped)
    }

    /// Die Klassen einer Quellart: M3U-Folgen und -Serien-Favoriten gibt es nur auf M3U (Xtream-Folgen: 3b).
    static func classes(for kind: SourceKind) -> [StampClass] {
        guard kind != .stalker else { return [] }
        return kind == .m3uURL ? [.film, .streamFavorite, .m3uEpisode, .m3uSeriesFavorite] : [.film, .streamFavorite, .xtreamEpisode]
    }

    static func isM3U(_ cls: StampClass) -> Bool { cls == .m3uEpisode || cls == .m3uSeriesFavorite }

    /// Kandidaten: nur Zeilen dieser Quelle, nie `.live`, Kennung leer (`nil` oder `""`). Das Prädikat bildet
    /// `TitleProof.isComplete` für Film und Stream-Favorit ab (nur die Kennung zählt).
    private func fetchPlanPage(
        _ cls: StampClass, run: Run, limit: Int, offset: Int, context: ModelContext
    ) throws -> [PersistentIdentifier] {
        let sourceID = run.sourceID
        switch cls {
        case .film:
            let vod = ChannelKind.vod.rawValue
            var query = FetchDescriptor<WatchProgress>(
                predicate: #Predicate {
                    $0.sourceID == sourceID && $0.kindRawValue == vod && ($0.titleKey == nil || $0.titleKey == "")
                },
                sortBy: [SortDescriptor(\.updatedAt, order: .reverse), SortDescriptor(\.streamID)]
            )
            query.fetchLimit = limit
            query.fetchOffset = offset
            query.propertiesToFetch = [\.updatedAt, \.streamID]
            return try context.fetch(query).map(\.persistentModelID)
        case .streamFavorite:
            let kinds = Self.favoriteKinds(run.sourceKind).map(\.rawValue)
            var query = FetchDescriptor<FavoriteChannel>(
                predicate: Self.favoritePredicate(sourceID: sourceID, first: kinds[0], second: kinds.last ?? kinds[0]),
                sortBy: [SortDescriptor(\.addedAt, order: .reverse), SortDescriptor(\.channelStreamID)]
            )
            query.fetchLimit = limit
            query.fetchOffset = offset
            query.propertiesToFetch = [\.addedAt, \.channelStreamID]
            return try context.fetch(query).map(\.persistentModelID)
        case .m3uEpisode, .xtreamEpisode:
            return try Self.fetchEpisodePage(xtream: cls == .xtreamEpisode, run: run, limit: limit, offset: offset, context: context)
        case .m3uSeriesFavorite:
            return try Self.fetchSeriesFavoritePage(run: run, limit: limit, offset: offset, context: context)
        }
    }

    /// Als eigene Funktion mit ausdrücklichem Typ: Der Prädikat-Typprüfer scheitert sonst an der Länge.
    private static func favoritePredicate(sourceID: UUID, first: String, second: String) -> Predicate<FavoriteChannel> {
        let source: Predicate<FavoriteChannel> = #Predicate { $0.sourceID == sourceID && $0.seriesKey == nil }
        let kind: Predicate<FavoriteChannel> = #Predicate { $0.kindRawValue == first || $0.kindRawValue == second }
        let empty: Predicate<FavoriteChannel> = #Predicate { $0.titleKey == nil || $0.titleKey == "" }
        return #Predicate { source.evaluate($0) && kind.evaluate($0) && empty.evaluate($0) }
    }

    /// Stream-Favoriten tragen die Kennung ihres Ankers: ein Film immer, eine Serie nur auf Xtream (dort hat sie eine
    /// Katalogzeile unter ihrer Nummer; M3U-Serien hängen am Verzeichnis, 3a-2).
    private static func favoriteKinds(_ source: SourceKind) -> [ChannelKind] {
        source == .xtream ? [.vod, .series] : [.vod]
    }

    // MARK: - Ein Stapel (im Tor)

    struct BatchResult {
        var stamped = 0
        /// Mindestens eine Identität passte nicht mehr ins Restbudget.
        var capped = false
        var ended: EndReason?
        /// Die vorab gelesenen M3U-Belege (Revision) galten am Tor nicht mehr: neu lesen, nichts wurde geprüft.
        var stale = false
    }

    /// Ein Stapel, synchron und ohne `await`: prüfen, belegen, **noch einmal prüfen**, zuweisen, speichern. Ein frischer
    /// Kontext je Stapel; ein Wurf rollt ihn zurück und endet den Lauf.
    func runBatch(
        _ cls: StampClass, _ ids: [PersistentIdentifier], run: Run, remaining: Int, inputs: BatchInputs
    ) async throws -> BatchResult {
        if let reason = admission(run) { return BatchResult(ended: reason) }
        let context = ModelContext(modelContainer)
        context.autosaveEnabled = false
        do {
            do { try requireSourceExists(run.sourceID, in: context) } catch ImportError.sourceRemoved {
                return BatchResult(ended: .source)
            }
            Self.seam(.batchStarted)
            let evidence = inputs.m3u
            // Die Revision vor den Belegen: ungerade heißt, ein Katalogschreiber ist gerade im Tor, der Beleg wäre halbfertig.
            // M3U: Sie ist die Revision, unter der die Belege vor den Toren gelesen wurden; hat sie sich bewegt, gelten sie nicht.
            var run = run
            run.revision = CatalogRevision.shared.value(sourceID: run.sourceID)
            guard CatalogRevision.isQuiet(run.revision) else { return BatchResult(ended: .catalog) }
            if let evidence, evidence.directory?.catalogRevision != run.revision {
                // Ohne Verzeichnis (Stempel nicht aktuell) gibt es nichts zu belegen; sonst gelten die Belege nicht mehr.
                return evidence.directory == nil ? BatchResult() : BatchResult(stale: true)
            }
            if let index = inputs.index, index.revision != run.revision { return BatchResult(ended: .lists) }
            var result = BatchResult()
            let groups = try prove(cls, ids, run: run, context: context, inputs: inputs)
            try await commit(groups, run: run, context: context, remaining: remaining, into: &result)
            return result
        } catch is ActivityQuiesced {
            context.rollback()
            return BatchResult(ended: .reset)
        } catch {
            context.rollback()
            throw error
        }
    }

}

extension TitleStamping {
    /// Eine belegte Identität: wie viele Zeilen sie schreibt und das Zuweisen selbst (nur Leeres, K1; zählt die Zeilen,
    /// die sich wirklich geändert haben). Den Katalogstand des Belegs trägt die Revision des Stapels, nicht die Gruppe.
    /// `@unchecked Sendable`: Die Gruppe entsteht und endet im Aktor, ihr Zuweisen läuft nur dort (synchron, im Stapelabschluss).
    struct ProvedGroup: @unchecked Sendable {
        var count: Int
        var apply: () -> Int
    }

    /// Film (`.vod`) und M3U-Folge (`.series`): je Stream eine Identität, deren Zeilen alle im Tor frisch gelesen werden.
    private func proveProgress(
        _ cls: StampClass, _ ids: [PersistentIdentifier], run: Run, context: ModelContext, evidence: M3UEvidence?
    ) throws -> [ProvedGroup] {
        let sourceID = run.sourceID
        let kind: ChannelKind = cls == .m3uEpisode ? .series : .vod
        let (streams, identities) = try progressIdentities(ids, kind: kind, sourceID: sourceID, context: context)
        var proved: [ProvedGroup] = []
        for streamID in streams {
            let rows = identities[streamID] ?? []
            let incomplete = rows.filter { !TitleProof.isComplete($0, episode: kind == .series, parent: false) }
            guard !incomplete.isEmpty else { continue }
            let key: String
            var numbering: EpisodeNumbering?
            if cls == .m3uEpisode {
                // Beleg aus den Momentaufnahmen vor den Toren; keine Lesung im Tor.
                guard let directory = evidence?.directory, let catalog = evidence?.episodes,
                      let found = TitleProof.m3uEpisodeKey(
                        streamID: streamID, catalog: catalog, directory: directory, hooks: Self.proofHooks
                      ) else { continue }
                (key, numbering) = (found.titleKey, found.numbering)
            } else {
                guard case .key(let anchored) = try anchor(kind: .vod, streamID: streamID, run: run, context: context) else { continue }
                key = anchored
            }
            guard let claim = Self.progressClaim(key: key, numbering: numbering, streamID: streamID, kind: kind, sourceID: sourceID),
                  rows.allSatisfy({ TitleProof.agrees($0, with: claim) }) else { continue }
            proved.append(ProvedGroup(count: incomplete.count) {
                incomplete.filter {
                    SyncedTitleFields.fill($0, titleKey: key, seasonNumber: numbering?.season, episodeNumber: numbering?.episode)
                }.count
            })
        }
        return proved
    }

    func progressIdentities(
        _ ids: [PersistentIdentifier], kind: ChannelKind, sourceID: UUID, context: ModelContext
    ) throws -> (streams: [String], identities: [String: [WatchProgress]]) {
        let kindRaw = kind.rawValue
        let candidates = try context.fetch(FetchDescriptor<WatchProgress>(
            predicate: #Predicate { ids.contains($0.persistentModelID) }
        )).filter { $0.sourceID == sourceID && $0.kind == kind }
        Self.seam(.rows)
        let streams = Self.unique(candidates.map(\.streamID))
        // Ohne Schlüssel-Prädikat (Nutzerentscheid): Quelle und Art lesen, die Identität ordnet Swift zu (kanonische Gleichheit).
        Self.seam(.rows)
        let wanted = Set(streams)
        var identities: [String: [WatchProgress]] = [:]
        for row in try context.fetch(FetchDescriptor<WatchProgress>(predicate: #Predicate {
            $0.sourceID == sourceID && $0.kindRawValue == kindRaw
        })) where wanted.contains(row.streamID) { identities[row.streamID, default: []].append(row) }
        return (streams, identities)
    }

    private func proveFavorites(_ ids: [PersistentIdentifier], run: Run, context: ModelContext) throws -> [ProvedGroup] {
        let sourceID = run.sourceID
        let allowed = Self.favoriteKinds(run.sourceKind)
        let candidates = try context.fetch(FetchDescriptor<FavoriteChannel>(
            predicate: #Predicate { ids.contains($0.persistentModelID) }
        )).filter { $0.sourceID == sourceID && $0.seriesKey == nil && allowed.contains($0.kind) }
        Self.seam(.rows)
        var proved: [ProvedGroup] = []
        for kind in allowed {
            let kindRaw = kind.rawValue
            let streams = Self.unique(candidates.filter { $0.kind == kind }.map(\.channelStreamID))
            var identities: [String: [FavoriteChannel]] = [:]
            guard !streams.isEmpty else { continue }
            Self.seam(.rows)
            let wanted = Set(streams)
            for row in try context.fetch(FetchDescriptor<FavoriteChannel>(predicate: #Predicate {
                $0.sourceID == sourceID && $0.kindRawValue == kindRaw && $0.seriesKey == nil
            })) where wanted.contains(row.channelStreamID) { identities[row.channelStreamID, default: []].append(row) }
            for streamID in streams {
                let rows = identities[streamID] ?? []
                let incomplete = rows.filter { Self.isEmpty($0.titleKey) }
                guard !incomplete.isEmpty else { continue }
                switch try anchor(kind: kind, streamID: streamID, run: run, context: context) {
                case .skip: continue
                case .key(let key):
                    guard rows.allSatisfy({ Self.isEmpty($0.titleKey) || $0.titleKey == key }) else { continue }
                    proved.append(ProvedGroup(count: incomplete.count) {
                        incomplete.filter { SyncedTitleFields.fill($0, titleKey: key) }.count
                    })
                }
            }
        }
        return proved
    }

    // MARK: - Beleg

    private func prove(
        _ cls: StampClass, _ ids: [PersistentIdentifier], run: Run, context: ModelContext, inputs: BatchInputs
    ) throws -> [ProvedGroup] {
        switch cls {
        case .film, .m3uEpisode: return try proveProgress(cls, ids, run: run, context: context, evidence: inputs.m3u)
        case .xtreamEpisode:
            guard let index = inputs.index else { return [] }
            return try proveXtreamEpisodes(ids, run: run, context: context, index: index)
        case .streamFavorite: return try proveFavorites(ids, run: run, context: context)
        case .m3uSeriesFavorite: return try proveSeriesFavorites(ids, run: run, context: context, evidence: inputs.m3u)
        }
    }

    enum AnchorOutcome {
        /// Die Kennung, die der Anker eindeutig trägt.
        case key(String)
        /// Kein Beleg (kein eindeutiger Anker, Kennungs-Stempel nicht aktuell): Die Identität bleibt unberührt.
        case skip
    }

    func anchor(
        kind: ChannelKind, streamID: String, run: Run, context: ModelContext, alsoInBracket: (() throws -> Bool)? = nil
    ) throws -> AnchorOutcome {
        let sourceID = run.sourceID
        guard try ChannelFetch.hasCurrentTitleKeys(sourceID: sourceID, kind: kind, in: context) else { return .skip }
        if let key = try TitleProof.anchorKey(
            sourceID: sourceID, kind: kind, anchorStreamID: streamID, in: context, hooks: Self.proofHooks, alsoInBracket: alsoInBracket
        ) { return .key(key) }
        return .skip
    }

    /// Die Behauptung aus dem Beleg (Film: ohne Nummern; M3U-Folge: mit dem Paar des Katalogs, ohne Elternserie), damit
    /// `TitleProof.agrees` für alle Zeilen derselben Identität gilt. Das Schreib-Tor ist hier offen (vor dem Aufruf geprüft);
    /// sonst gibt es keine Behauptung (`nil`).
    static func progressClaim(
        key: String, numbering: EpisodeNumbering?, streamID: String, kind: ChannelKind, sourceID: UUID,
        parent: String? = nil
    ) -> ProgressTitleClaim? {
        ProgressTitleClaim(item: PlayableItem(
            streamID: streamID, title: "", kind: kind, sourceID: sourceID, parentSeriesStreamID: parent,
            episodeNumbering: numbering, titleKey: key
        ))
    }

    static func isEmpty(_ value: String?) -> Bool { value?.isEmpty ?? true }

    static func unique(_ values: [String]) -> [String] {
        var seen = Set<String>()
        return values.filter { seen.insert($0).inserted }
    }
}
