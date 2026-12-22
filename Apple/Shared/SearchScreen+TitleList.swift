import SwiftUI
import SwiftData
import OSLog
import IPTVModels
import IPTVSync

// B-908 P6-2 (Plan §30.b B): Erfassung, Auslöser und Listen-Tipp der Suchseite. Der Ablauf des Suchlaufs
// (`runSearch`) bleibt in `SearchScreen.swift`; hier stehen die Rechnungen, die er und der Tipp brauchen.
extension SearchContent {
    // MARK: - Auslöser und Erfassung

    /// **Der Auslöser der Suche** (O10): Betriebsart, Katalogzähler und Katalog-Generation, `nil` ohne Betriebsart. Die
    /// beiden Wecker stoßen nur das Neuzeichnen an; der Wert kommt aus `TitleListMode.current`.
    var titleListTrigger: TitleListTrigger? {
        _ = observedGroupingSwitch
        #if DEBUG
        _ = observedDebugGate
        #endif
        return TitleListTrigger.current(sourceID: activeSourceID, parentalControl: parentalControl)
    }

    /// Gilt die Erfassung vom Beginn des Laufs noch? **Synchron frisch gelesen**, an der Wirkstelle: Sperrzähler (auch die
    /// Rückkehr A→B→A), Tor, Schalter, Katalogzähler.
    func titleListCaptureHolds(_ requested: TitleListCapture) -> Bool {
        TitleListCapture.fresh(sourceID: activeSourceID, parentalControl: parentalControl) == requested
    }

    /// Die Ausblendungsmarke von jetzt über den Schlüsselbauer des Suchlaufs; `nil` bei Abruffehler.
    func freshHiddenMark(sources: Set<UUID>) -> Set<HiddenGroupKey>? {
        guard let sourceID = sources.first else { return [] }
        #if DEBUG
        if let read = probeHooks?.markRead { return TitleListHiddenMark.fresh(sourceID: sourceID, in: modelContext, read: read) }
        #endif
        return TitleListHiddenMark.fresh(sourceID: sourceID, in: modelContext)
    }

    // MARK: - Lauf

    /// Sucht und prüft an der Wirkstelle; `nil` heißt verworfen. Die Betriebsart ist **einmal je Lauf** gelesen
    /// (`SearchRun`); ohne sie bleibt jede Zeile wie heute (`titleMode == nil`, keine Erfassung, keine Marke).
    ///
    /// Nach dem `await` und **vor** jeder Zuweisung gelten zusätzlich zu den heutigen Prüfungen (Async-Tabelle R1/R2):
    /// (1) und (2) die Erfassung (Sperrzähler samt A→B→A, Betriebsart, Katalogzähler) gleich der von jetzt, (3) die Marke
    /// des Laufs gleich der frisch gelesenen. Die Seite sucht bei Abweichung **nicht** selbst neu: Den Nachlauf löst der
    /// Speicher-Tick auf `HiddenGroup` aus.
    func adoptedResults(_ run: SearchRun, searcher: Task<CatalogSearcher, Never>) async -> SearchResults? {
        var searched = await search(run, titleMode: run.titleMode, searcher: searcher)
        guard isCurrent(run) else { return nil }
        guard let capture = run.capture else {
            // Der Lauf begann ohne Betriebsart (Tor zu oder Schalter aus). Ist sie inzwischen an, gehört sein ungebündeltes
            // Ergebnis nicht mehr zum Auslöser der Seite; der Schlüsselwechsel hat den Lauf mit Betriebsart ohnehin angestoßen.
            return TitleListMode.current.isGrouping ? nil : (searched ?? .empty)
        }
        guard titleListCaptureHolds(capture) else { return nil }
        // „Alles gesperrt“: Der Sucher antwortet leer und **ohne** Marke (L-17); es gibt nichts zu vergleichen, und leer
        // ist die richtige Antwort. Ein Vergleich nur bei vorhandener Marke wäre umgehbar und kommt nicht in Frage.
        if case .lockEverything = run.epoch.snapshot { return .empty }
        // Ein Fehler des Suchers (`nil`) ergibt wie heute „leer“; es gibt keine Marke zu vergleichen.
        if let found = searched {
            if let freshMark = freshHiddenMark(sources: run.sources) {
                guard found.hiddenMark == freshMark else { return nil }
            } else {
                // Die Marke ließ sich nicht lesen: einmal ohne Betriebsart suchen und das Basisergebnis übernehmen,
                // statt bei der ersten Suche „Keine Treffer“ stehen zu lassen (Plan §30.l Q5).
                searched = await search(run, titleMode: nil, searcher: searcher)
                guard isCurrent(run), titleListCaptureHolds(capture) else { return nil }
            }
        }
        return searched ?? .empty
    }

    private func search(_ run: SearchRun, titleMode: TitleListMode?, searcher: Task<CatalogSearcher, Never>) async -> SearchResults? {
        #if DEBUG
        probeHooks?.searched?(titleMode)
        #endif
        let (query, sources, m3uSources) = (run.query, Array(run.sources), Array(run.m3uSources))
        let (excludesAdult, kinds, locks) = (run.excludesAdult, Set(run.kinds), run.epoch.snapshot)
        let results = try? await CatalogBackgroundRead.detached {
            try await searcher.value.search(
                query: query, visibleSourceIDs: sources, m3uSourceIDs: m3uSources,
                excludesAdultGroups: excludesAdult, kinds: kinds, locks: locks, titleMode: titleMode
            )
        }
        #if DEBUG
        await probeHooks?.afterSearch?()
        #endif
        return results
    }

    /// Die heutigen Drift-Prüfungen: Der Lauf gilt nur unter den Werten, mit denen er begann.
    private func isCurrent(_ run: SearchRun) -> Bool {
        !Task.isCancelled && RestartingTaskRun.isCurrentRun && run.query == queryText && run.sources == visibleSourceIDs
            && run.excludesAdult == excludesAdult && run.kinds == visibleKinds && run.epoch == parentalControl.lockEpoch
    }

    // MARK: - Tipp

    /// **Der Plan einer Karte mit Detailweg**, beim Tipp gebildet: Kandidat und Basisweg aus **einer** Zuordnung
    /// Route → Ziel (`GroupedEntryListTap.plan`), gerechnet aus Werten (Snapshot der Karte), nicht aus dem lebenden
    /// `@Model`. `nil` bei Direktwiedergabe oder verwaister Quelle.
    func listPlan(for card: SearchResultCard) -> GroupedEntryListTap.Plan? {
        switch card.target {
        case .channel(let channel):
            let snapshot = CachedChannelSnapshot(copying: channel)
            return GroupedEntryListTap.plan(
                route: ChannelRouting.route(for: snapshot, source: sourceForChannel(channel)), snapshot: snapshot
            )
        case .series(let series):
            guard series.sourceID.flatMap({ sourcesByID[$0] }) != nil else { return nil }
            return GroupedEntryListTap.plan(series: series)
        }
    }

    /// Ob die Karte in der **tatsächlich angezeigten** Liste steht — über die Kennungen der Treffer, ohne Karten zu bauen.
    func isCardShown(_ id: String) -> Bool {
        movieHits.contains { cardIdentity($0) == id } || seriesHits.contains { cardIdentity($0.channel) == id }
            || seriesDirectoryHits.contains { seriesDirectoryCardID($0) == id }
    }

    /// Alles, was der Listen-Tipp von der Seite liest und schreibt (frisch, auf dem Hauptakteur).
    func listSurface(for card: SearchResultCard, plan: GroupedEntryListTap.Plan) -> GroupedEntryListSurface {
        let (sourceID, container) = (activeSourceID, modelContext.container)
        return GroupedEntryListSurface(
            world: {
                GroupedEntryWorld.current(
                    sourceID: sourceID ?? ActiveSourceStore.noActiveSourceSentinel, parentalControl: parentalControl,
                    coordinator: sourceSwitchCoordinator, router: router
                )
            },
            reserve: { listReservation.reserve() },
            holder: { listReservation.holder },
            release: { listReservation.release($0); notifyProbeTapEnded() },
            listGeneration: { hitsGeneration },
            isShown: { isCardShown($0) },
            isTargetFree: { movieTarget == nil && seriesTarget == nil && m3uSeriesTarget == nil && selectedChannel == nil },
            hiddenRows: { sourceID.flatMap { GroupedEntryHidden.rows(sourceID: $0, in: modelContext) } },
            source: { freshSource(sourceID).map { SourceSnapshot(copying: $0) } },
            read: { [parentalControl] candidates in
                #if DEBUG
                if let reader = probeHooks?.reader { return await reader(candidates) }
                #endif
                return await GroupedEntryReading.live(
                    container: container, locks: parentalControl.lockEpoch.snapshot, candidates: candidates
                )
            },
            // Der Basisweg von jetzt: Quelle von jetzt, Ziel aus dem Plan vom Tipp (Werte, kein `@Model` nach dem Warten).
            base: { plan.sourceID.flatMap(freshSource).map { plan.target(SourceSnapshot(copying: $0)) } },
            apply: { applyListTarget($0) },
            immediate: { selectPlain(card) }
        )
    }

    /// Die Quelle von jetzt (aus dem Speicher, nicht aus einem Stand vor dem Warten).
    func freshSource(_ id: UUID?) -> Source? {
        guard let id else { return nil }
        return try? modelContext.fetch(FetchDescriptor<Source>(predicate: #Predicate { $0.id == id })).first
    }

    /// Die Bindung eines Detailziels. Im Release ist es die Bindung selbst; im Test hält die Prüfnaht die Detailseite zurück
    /// (nur mit `suppressDestinations`), damit ein Tipp das Ziel setzt, ohne eine Seite zu pushen.
    func destination<Target>(_ binding: Binding<Target?>) -> Binding<Target?> {
        #if DEBUG
        probeHooks?.suppressDestinations == true ? .constant(nil) : binding
        #else
        binding
        #endif
    }

    /// Setzt das Ziel — dieselben Wert-Ziele wie der heutige Tipp.
    func applyListTarget(_ target: CatalogHeroPickedTarget) {
        switch target {
        case .movie(let value): movieTarget = value
        case .xtreamSeries(let value): seriesTarget = value
        case .m3uSeries(let value): m3uSeriesTarget = SeriesDetailTarget(series: value.series, source: value.source)
        }
    }
}

/// Die Werte, unter denen ein Suchlauf begann, samt der **einmal je Lauf** gelesenen Betriebsart und — nur in Betriebsart —
/// der Erfassung von damals.
struct SearchRun {
    let query: String
    let sources: Set<UUID>
    let m3uSources: Set<UUID>
    let excludesAdult: Bool
    let kinds: [ChannelKind]
    let epoch: ContentLockEpoch
    /// Die Betriebsart dieses Laufs; `nil` heißt der heutige Weg.
    let titleMode: TitleListMode?
    let capture: TitleListCapture?

    @MainActor
    init(
        query: String, sources: Set<UUID>, m3uSources: Set<UUID>, excludesAdult: Bool, kinds: [ChannelKind],
        epoch: ContentLockEpoch, mode: TitleListMode, capture: (TitleListMode) -> TitleListCapture
    ) {
        (self.query, self.sources, self.m3uSources, self.excludesAdult, self.kinds, self.epoch) =
            (query, sources, m3uSources, excludesAdult, kinds, epoch)
        titleMode = mode.isGrouping ? mode : nil
        self.capture = mode.isGrouping ? capture(mode) : nil
    }
}

/// Messpunkt des Suchlaufs (B-908 P6-2): ein Intervall „Start des Laufs bis Zuweisung“, **auch im Release-Build** (die
/// Messung „Suche höchstens +15 %“ läuft am Release-Build), mit festem Namen, ohne Titel, Kennungen oder Zahlen
/// (Muster `TitleStandSignpost`). Ohne mitlesenden Instruments-Lauf kostet er praktisch nichts.
enum TitleListSignpost {
    struct Interval {
        fileprivate let name: StaticString
        fileprivate let state: OSSignpostIntervalState
    }

    private static let signposter = OSSignposter(subsystem: "de.lokalwerk.iptv", category: "TitleListSearch")

    static func begin(_ name: StaticString) -> Interval {
        Interval(name: name, state: signposter.beginInterval(name, id: signposter.makeSignpostID()))
    }

    static func end(_ interval: Interval) {
        signposter.endInterval(interval.name, interval.state)
    }
}
