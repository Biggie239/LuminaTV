import SwiftUI
import SwiftData
import IPTVModels
import IPTVSync

// B-908 P6-3b (Plan §30.b C „Tab“, §30.o): Der Favoriten-Tab mit einer Karte je Titel. Hinter dem Lese-Tor und dem
// Nutzerschalter („Doppelte Titel zusammenfassen“) erscheinen mehrere Fassungen desselben Titels als **eine** Karte; ohne
// Betriebsart bleibt jede Zeile wörtlich der heutige Weg und der neue Weg wird nicht betreten. Die Live-Liste ist ohne Diff.

/// Der Zustand der Titel-Liste des Tabs. `entries == nil` heißt: Die Karten kommen wie heute aus den Favoriten-Zeilen.
struct FavoritesTitleList {
    /// Was die Lesung festhält und ein Entfernen später braucht (Plan §30.b C, Ticket): Erfassung vom Beginn des Laufs,
    /// Generation der Klammer und die Ausblendungsmarke der Lesung (`nil` = ungebündelt gelesen).
    struct Held: Equatable {
        let capture: TitleListCapture
        let generation: UUID?
        let hiddenMark: Set<HiddenGroupKey>?
    }

    var entries: [TitleFavoriteListing.Entry]?
    var held: Held?
    /// Zähler der Zuweisungen: Dieselbe Karte in einer neuen Liste ist ein anderer Auslöser des Tipps.
    var listGeneration = 0
    /// Zähler der Ausblendungs-Ticks und des ausdrücklichen Neuladens (Teil des Ladeschlüssels).
    var hiddenTick = 0
    /// B-908 G2: Der Ladezähler **nur** der einen Wiederholung bei abweichender Marke (`TitleFavoriteSettle.Outcome.retry`). Er steht im
    /// Schlüssel des Laufs, nie im fachlichen Schlüssel der Wiederholung (`FavoritesRunSubject`): Er setzt deren Grenze nicht zurück.
    var retryCount = 0
    var retry = TitleFavoriteRetry<FavoritesRunSubject>()
    /// Die übernommene Lesung als gehaltener Wert (Schlüssel und Sperr-Epoche des Laufs): Er gilt nur unter beiden (`TitleFavoriteHeld`).
    var shown: TitleFavoriteHeld<FavoritesTitleRun.Key?, TitleFavoriteListing.Reading>?
    /// Beide Zähler für den Ladeschlüssel.
    var counters: FavoritesLoadCounters { FavoritesLoadCounters(hiddenTick: hiddenTick, retryCount: retryCount) }
    var reservation = GroupedEntryReservation()
    /// Die Runden der Stern-Geste des Tabs, **je Deckform eine**: Ein zweites `begin()` an derselben Zelle entwertete das
    /// erste Ticket eines verschmolzenen Eintrags (Stream-Deck und Verzeichnis-Deck).
    let streamRounds = TitleFavoriteRounds()
    let directoryRounds = TitleFavoriteRounds()

    /// Der heutige Weg hat geladen: keine Einträge, keine Lesung.
    mutating func adoptBase() { clear() }

    /// **Der beobachtete Austritt aus der Betriebsart**: Mit der Betriebsart endet der Wiederholungszustand
    /// (`TitleFavoriteRetry`) **sofort und synchron**, unabhängig davon, ob, wann oder wie die Einzelkartenlesung endet; die Rückkehr gilt als
    /// neuer Auftrag. Übergänge, an denen der Zustand sonst vererbt würde: Betriebsart aus (hier), Rückkehr (neuer fachlicher Auftrag), ersetzter
    /// oder abgebrochener Lauf und verworfene Basislesung (schreiben nichts zurück, `loadTitleList`), späte Rückläufe des Basisweges
    /// (`adoptBase` fasst den Zustand nicht an).
    mutating func noteGroupingMode(_ grouping: Bool) {
        if !grouping { retry = TitleFavoriteRetry() }
    }

    /// Leert die Liste (heutiger Weg geladen oder die Epoche lässt die Daten nicht mehr zu): keine Einträge, **keine gemerkte
    /// Lesung**, und der Zähler steigt, wie `GroupedEntryListSurface.listGeneration` es für jedes Leeren verlangt.
    mutating func clear() {
        entries = nil
        held = nil
        shown = nil
        listGeneration += 1
    }
}

/// Die Zähler im Ladeschlüssel des Tabs: Ausblendungs-Ticks (und ausdrückliches Neuladen) sowie der Ladezähler der Wiederholung.
struct FavoritesLoadCounters: Equatable {
    let hiddenTick: Int
    let retryCount: Int
}

/// Der Abdruck einer Favoritenzeile (Plan F-9): ID, Anker (Kanal-Kennung, Serienschlüssel samt Gruppe), Titelkennung und Datum. Eine Zeile mit
/// gleicher ID, aber geändertem Anker, geänderter Kennung oder geändertem Datum ist ein **anderer** Auftrag.
struct FavoriteRowSignature: Equatable {
    let id: UUID
    let streamID: String
    let seriesKey: String?
    let seriesGroupTitle: String?
    let titleKey: String?
    let addedAt: Date

    init(_ row: FavoriteChannel) {
        id = row.id
        streamID = row.channelStreamID
        seriesKey = row.seriesKey
        seriesGroupTitle = row.seriesGroupTitle
        titleKey = row.titleKey
        addedAt = row.addedAt
    }

    /// Die Abdrücke je ID geordnet: Der Vergleich hängt nicht an der Reihenfolge der Abfrage.
    static func signatures(of rows: [FavoriteChannel]) -> [FavoriteRowSignature] {
        rows.map(FavoriteRowSignature.init).sorted { $0.id.uuidString < $1.id.uuidString }
    }
}

/// Die Favoriten im Ladeschlüssel des Tabs: ohne Betriebsart nur die IDs (der heutige Weg, bitgleich), in Betriebsart die Abdrücke.
struct FavoritesWake: Equatable {
    let ids: [UUID]
    let rows: [FavoriteRowSignature]?
}

/// Das Flächenspezifische eines Laufs des Tabs (`TitleFavoriteRun.extra`). **Jede Größe des Ladeschlüssels (`LoadTaskID`), die einen Lauf
/// ersetzt, steht hier**: Favoritenzeilen (Abdrücke, frisch aus dem Speicher), Ausblendungs-Tick, Ladezähler der einen Wiederholung,
/// Import offen, Quellbestand und die Erfassung vom Beginn des Laufs. Die Erfassung ist in Betriebsart deckungsgleich mit dem Auslöser in
/// der Basis und wird **zusätzlich** an der Schreibstelle verglichen, weil `FavoritesTitleList.Held.capture` das Ticket des Entfernens trägt.
struct FavoritesRunExtra: Equatable {
    let favorites: [FavoriteRowSignature]?
    let hiddenTick: Int
    let retryCount: Int
    let capture: TitleListCapture
    let importPresented: Bool
    let sourceIDs: [UUID]?
}

/// Der fachliche Auftrag der Wiederholung (`TitleFavoriteRetry`): die Basis und alles Flächenspezifische **ohne** den Ladezähler der
/// Wiederholung (und ohne die Erfassung, die in der Basis steckt). Ein echter Auslöser ändert ihn.
struct FavoritesRunSubject: Equatable {
    let basis: TitleFavoriteBasis
    let favorites: [FavoriteRowSignature]?
    let hiddenTick: Int
    let sourceIDs: [UUID]?
}

/// Ein Lauf der Titel-Liste: Basis (mit Betriebsart, Schreib-Tor samt Generation, Quelle und Art), Flächenspezifisches und die Sperr-Epoche.
typealias FavoritesTitleRun = TitleFavoriteRun<FavoritesRunExtra>

extension FavoritesContent {
    // MARK: - Auslöser, Lauf

    /// **Der Auslöser des Tabs** (O10): Betriebsart, Katalogzähler und Katalog-Generation, `nil` ohne Betriebsart und für die
    /// Live-Liste (ohne Diff). Die beiden Wecker stoßen nur das Neuzeichnen an; der Wert kommt aus `TitleListMode.current`.
    var titleListTrigger: TitleListTrigger? {
        _ = observedGroupingSwitch
        #if DEBUG
        _ = observedDebugGate
        #endif
        notifyProbeKeyEvaluated()
        guard kind != .live else { return nil }
        return TitleListTrigger.current(sourceID: activeSourceID, parentalControl: parentalControl, repair: .shared)
    }

    /// Der Lauf von jetzt, oder `nil` für den heutigen Weg (Live, keine aktive Quelle, Tor zu oder Schalter aus). Die Basis wird **einmal**
    /// gelesen; ihr Auslöser ist `nil` ohne Betriebsart, dann gibt es keinen Lauf der Titel-Liste.
    func titleListRun(lockEpoch: ContentLockEpoch) -> FavoritesTitleRun? {
        guard let basis = currentBasis(), let trigger = basis.trigger else { return nil }
        return FavoritesTitleRun(
            basis: basis,
            extra: currentRunExtra(basis: basis, mode: trigger.mode),
            lockEpoch: lockEpoch
        )
    }

    /// **Der Einstieg der Ladeaufgabe** (`.restartingTask(id:)`): zuerst der beobachtete Moduswechsel (`noteGroupingMode`), und zwar vor der Startbedingung
    /// „Import geschlossen“, damit auch ein Austritt bei geöffnetem Import zählt; dann die Ladung.
    func runLoad() async {
        titleList.noteGroupingMode(currentBasis()?.trigger != nil)
        guard !importController.isPresented else { return }
        await load()
    }

    /// Die Basis von jetzt: Quelle, Art, Auslöser und Schreib-Tor samt Generation, synchron gelesen.
    private func currentBasis() -> TitleFavoriteBasis? {
        TitleFavoriteBasis.current(sourceID: activeSourceID, kind: kind, parentalControl: parentalControl, gate: { goneGate })
    }

    /// Das Flächenspezifische von jetzt, **frisch** gelesen: Favoritenzeilen und Quellbestand aus dem Speicher des Hauptkontexts (nicht aus
    /// dem `@Query`, der dem Speichern hinterherläuft), dazu Tick, Ladezähler, Importzustand und Erfassung. Ein Fehler beim Lesen ist `nil`
    /// und gleicht nie einem Wert.
    private func currentRunExtra(basis: TitleFavoriteBasis, mode: TitleListMode) -> FavoritesRunExtra {
        let (sourceID, kindRaw) = (basis.sourceID, basis.kind.rawValue)
        let rows = try? modelContext.fetch(FetchDescriptor<FavoriteChannel>(
            predicate: #Predicate { $0.kindRawValue == kindRaw && $0.sourceID == sourceID }
        ))
        let owners = try? modelContext.fetch(FetchDescriptor<Source>(predicate: #Predicate { $0.id == sourceID }))
        return FavoritesRunExtra(
            favorites: rows.map(FavoriteRowSignature.signatures), hiddenTick: titleList.hiddenTick, retryCount: titleList.retryCount,
            capture: TitleListCapture.fresh(sourceID: sourceID, parentalControl: parentalControl, mode: mode, repair: .shared),
            importPresented: importController.isPresented, sourceIDs: owners.map { $0.map(\.id) }
        )
    }

    /// Die Favoriten für den Ladeschlüssel (`LoadTaskID`): in Betriebsart mit Abdrücken (F-9), sonst nur die IDs wie heute. Aus dem `@Query`,
    /// damit eine Änderung die Seite neu auswertet; die Übernahmestelle liest dagegen frisch (`currentRunExtra`).
    var favoritesWake: FavoritesWake {
        let grouping = kind != .live && TitleListMode.current.isGrouping
        return FavoritesWake(ids: favorites.map(\.id), rows: grouping ? FavoriteRowSignature.signatures(of: favorites) : nil)
    }

    /// **Das Schreib-Tor für die entfernten Fassungen** (Grundsatz 5, F-8): Eine Karte, die nur über eine entfernte Fassung besteht, lässt
    /// sich nur titelweit entfernen; der Basisweg würde dort eine neue Zeile anlegen. Die Generation steht im Ladeschlüssel (und in der
    /// Basis jedes Laufs). **Der Wecker (nur Debug):** Der Öffner zählt seine Generation in einer beobachtbaren Box
    /// (`TitleGroupingReleaseGate.debugWriteWake`); wer sie im `body` liest, wird bei einem Wechsel des Öffners neu ausgewertet und lädt
    /// ohne fremden Auslöser neu. Im Release-Build ist das Tor konstant, es gibt nichts zu wecken.
    var goneGate: TitleGroupingReleaseGate.Snapshot {
        #if DEBUG
        _ = TitleGroupingReleaseGate.debugWriteWake.generation
        if let gate = probeHooks?.writeGate { return gate() }
        #endif
        return TitleGroupingReleaseGate.snapshot
    }

    /// Der Tick-Lauscher (R11): nur in Betriebsart, nur Wecker. Er zählt und liest nichts.
    func listenForHiddenChanges(_ ticks: ModelSaveTickSource) async {
        guard titleListTrigger != nil else { return }
        notifyProbeListening()
        for await _ in ticks.stream(["HiddenGroup"]) {
            titleList.hiddenTick += 1
        }
    }

    // MARK: - Laden

    /// Die Größen von jetzt für die Übernahme (`TitleFavoriteSettle`), bei jedem Aufruf **synchron frisch** gelesen: der Schlüssel des
    /// Laufs (Basis und Flächenspezifisches), die Lese-Epoche und die Ausblendungsmarke.
    private func settleNow() -> TitleFavoriteSettle.Now<FavoritesTitleRun.Key?> {
        TitleFavoriteSettle.Now(
            key: {
                guard let basis = currentBasis(), let trigger = basis.trigger else { return nil }
                return FavoritesTitleRun.Key(basis: basis, extra: currentRunExtra(basis: basis, mode: trigger.mode))
            },
            lockEpoch: { parentalControl.lockEpoch },
            mark: { activeSourceID.flatMap { freshHiddenMark($0) } }
        )
    }

    /// Die Ausblendungsmarke von jetzt über den Schlüsselbauer der Lesung; `nil` bei Abruffehler.
    func freshHiddenMark(_ sourceID: UUID) -> Set<HiddenGroupKey>? {
        #if DEBUG
        if let read = probeHooks?.markRead { return TitleListHiddenMark.fresh(sourceID: sourceID, in: modelContext, read: read) }
        #endif
        return TitleListHiddenMark.fresh(sourceID: sourceID, in: modelContext)
    }

    /// **Die eine Gruppenlesung** des Tabs (`.cards(limit: nil)`) auf einem Hintergrund-Repository, als `Result`: Der Fehler geht
    /// ungeprüft an `TitleFavoriteSettle`, nie über `try?` in einen leeren Stand.
    private func readGroup(_ run: FavoritesTitleRun, star: TitleStarMode) async -> Result<TitleFavoriteGroupReading, any Error> {
        let request = TitleFavoriteGroupRequest(
            sourceID: run.basis.sourceID, kind: kind, locks: run.lockEpoch.snapshot, star: star, demand: .cards(limit: nil)
        )
        #if DEBUG
        if let hook = probeHooks?.groupRead {
            do { if let reading = try await hook(request) { return .success(reading) } } catch { return .failure(error) }
        }
        #endif
        let cache = await ChannelCacheRepository.makeBackground(modelContainer: modelContext.container)
        do { return .success(try await cache.titleFavoriteGroup(request)) } catch { return .failure(error) }
    }

    /// Der Ladelauf in Betriebsart. Jede Antwort der Lesung geht durch `TitleFavoriteSettle` (30.r.5): Abbruch, Sperr-Epoche, Schlüssel,
    /// Fehler, ungebündelt, Marke.
    /// - Übernehmen: auch ein Gruppenfehler der entfernten Fassungen (nur der eigene Stand, E46).
    /// - Marke abweichend: **einmal** eine Wiederholung (Ladezähler +1), danach die Basislesung.
    /// - Fehler oder unlesbare Marke: **einmal** die sperrbewusste Basislesung (Einzelkarten, E47) und nach ihr dieselben Prüfungen erneut.
    func loadTitleList(_ run: FavoritesTitleRun) async {
        let sourceIDs = [run.basis.sourceID]
        notifyProbeLoadStarted()
        if kind == .series {
            // Wie der heutige Weg: erst Heilung und Migration, dann lesen (die Migration ändert Zeilen an Ort und Stelle).
            await SeriesDirectoryHealCoordinator.shared.ensureHealed(container: modelContext.container, sourceIDs: sourceIDs)
            await FavoriteEpisodeMigrationCoordinator.shared.ensureMigrated(container: modelContext.container, sourceIDs: sourceIDs)
        }
        let result = await readGroup(run, star: run.basis.star)
        #if DEBUG
        await probeHooks?.afterRead?()
        #endif
        let subject = FavoritesRunSubject(
            basis: run.basis, favorites: run.extra.favorites, hiddenTick: run.extra.hiddenTick, sourceIDs: run.extra.sourceIDs
        )
        var retry = titleList.retry
        let outcome = TitleFavoriteSettle.settle(
            result, runKey: run.key, runEpoch: run.lockEpoch, fach: subject, now: settleNow(), retry: &retry, map: { $0.listing }
        )
        // Nur ein aktueller Lauf schreibt den Wiederholungszustand zurück; ein verworfener lässt ihn unberührt.
        if case .discard = outcome {} else { titleList.retry = retry }
        switch outcome {
        case .adopt(let listing):
            adopt(listing, run: run)
            notifyProbeLoaded(.adopted, isGrouping: true)
        case .retry:
            titleList.retryCount += 1
            notifyProbeLoaded(.discarded(.retry), isGrouping: true)
        case .discard(let reason):
            notifyProbeLoaded(.discarded(FavoritesDiscard(reason)), isGrouping: true)
        case .needsBase:
            await loadBase(run)
        }
    }

    /// Der Rückfall: **genau eine** Lesung mit `star = .base` (die sperrbewussten Basisleser, eine Karte je Anker). Nach dem zweiten `await`
    /// gelten Abbruch, Sperr-Epoche und Schlüssel erneut (`settleBase`); ein zweiter Lesefehler setzt keinen Nachfolger.
    private func loadBase(_ run: FavoritesTitleRun) async {
        let result = await readGroup(run, star: .base(run.basis.writeGate))
        notifyProbeBaseRead()
        #if DEBUG
        await probeHooks?.afterFallback?()
        #endif
        switch TitleFavoriteSettle.settleBase(result, runKey: run.key, runEpoch: run.lockEpoch, now: settleNow(), map: { $0.listing }) {
        case .adopt(let listing):
            adopt(listing, run: run)
            notifyProbeLoaded(.fallback, isGrouping: true)
        case .discard(.baseFailed), .needsBase, .retry:
            showAfterBaseFailure(run)
            notifyProbeLoaded(.discarded(.baseFailed), isGrouping: true)
        case .discard(let reason):
            notifyProbeLoaded(.discarded(FavoritesDiscard(reason)), isGrouping: true)
        }
    }

    /// Auch die Basislesung scheiterte: Gültig bleibt nur, was schon gezeigt wird (`TitleFavoriteHeld`: Epoche zuerst, dann Schlüssel);
    /// sonst der heutige Zustand des Basiswegs bei Lesefehler (leer geladen). Kein Nachfolger aus dem Ladezähler: Der nächste echte
    /// Auslöser (Tick, Favoriten, Katalog, Sperre, Tor) liest neu.
    private func showAfterBaseFailure(_ run: FavoritesTitleRun) {
        if let held = titleList.shown, held.value(under: settleNow().key(), lockEpoch: parentalControl.lockEpoch) != nil { return }
        adopt(.unbundled(rows: [], channels: [], series: []), run: run)
    }

    private func adopt(_ reading: TitleFavoriteListing.Reading, run: FavoritesTitleRun) {
        loadedLockEpoch = run.lockEpoch
        favoriteSeries = reading.series
        channels = reading.channels
        titleList.entries = reading.entries
        titleList.held = FavoritesTitleList.Held(
            capture: run.extra.capture, generation: reading.generation, hiddenMark: reading.hiddenMark
        )
        titleList.shown = TitleFavoriteHeld(key: run.key, builtFor: run.lockEpoch, value: reading)
        titleList.listGeneration += 1
        isLoading = false
    }

    // MARK: - Tipp

    /// Tipp auf eine Kanal-Karte (Film, Xtream-Serie, Direktwiedergabe). Betriebsart aus oder Direktwiedergabe: der heutige
    /// Weg ohne Reservierung und ohne Leser. Sonst der gruppierte Einstieg mit der Karte als einzigem Kandidaten.
    func selectCard(_ channel: CachedChannelSnapshot) {
        let plan = TitleListMode.current.isGrouping
            ? GroupedEntryListTap.plan(route: ChannelRouting.route(for: channel, source: source(for: channel.sourceID)), snapshot: channel)
            : nil
        select(cardID: FavoriteGridEntry.channel(channel).id, plan: plan) {
            routedCardSelection(
                snapshot: channel, source: source(for: channel.sourceID),
                seriesTarget: $seriesTarget, movieTarget: $movieTarget, selectedChannel: $selectedChannel
            )
        }
    }

    /// Tipp auf eine M3U-Serienkarte (Verzeichnis-Eintrag).
    func selectCard(_ series: CachedSeriesSnapshot) {
        let plan = TitleListMode.current.isGrouping && source(for: series.sourceID) != nil
            ? GroupedEntryListTap.plan(series: series) : nil
        select(cardID: FavoriteGridEntry.series(series).id, plan: plan) {
            m3uSeriesTarget = SeriesDetailTarget(
                series: series, source: source(for: series.sourceID).map { SourceSnapshot(copying: $0) }
            )
        }
    }

    private func select(cardID: String, plan: GroupedEntryListTap.Plan?, plain: @escaping @MainActor () -> Void) {
        guard let plan else { return plain() }
        GroupedEntryListTap.tap(
            cardID: cardID, candidates: plan.candidates, isGrouping: true, surface: listSurface(plan: plan, plain: plain)
        )
    }

    /// Alles, was der Listen-Tipp vom Tab liest und schreibt (frisch, auf dem Hauptakteur).
    private func listSurface(plan: GroupedEntryListTap.Plan, plain: @escaping @MainActor () -> Void) -> GroupedEntryListSurface {
        let (sourceID, container) = (activeSourceID, modelContext.container)
        return GroupedEntryListSurface(
            world: {
                GroupedEntryWorld.current(
                    sourceID: sourceID ?? ActiveSourceStore.noActiveSourceSentinel, parentalControl: parentalControl,
                    coordinator: sourceSwitchCoordinator, router: router
                )
            },
            reserve: { titleList.reservation.reserve() },
            holder: { titleList.reservation.holder },
            release: { titleList.reservation.release($0); notifyProbeTapEnded() },
            listGeneration: { titleList.listGeneration },
            isShown: { cardIDs.contains($0) },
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
            immediate: plain
        )
    }

    private func freshSource(_ id: UUID?) -> Source? {
        guard let id else { return nil }
        return try? modelContext.fetch(FetchDescriptor<Source>(predicate: #Predicate { $0.id == id })).first
    }

    /// Setzt das Ziel — dieselben Wert-Ziele wie der heutige Tipp.
    private func applyListTarget(_ target: CatalogHeroPickedTarget) {
        switch target {
        case .movie(let value): movieTarget = value
        case .xtreamSeries(let value): seriesTarget = value
        case .m3uSeries(let value): m3uSeriesTarget = SeriesDetailTarget(series: value.series, source: value.source)
        }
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
}
