import SwiftUI
import SwiftData
import IPTVModels
import IPTVSync
import IPTVDesignSystem

/// Globaler „Favoriten"-Einstieg der Gruppen-Navigation (B-428):
/// EIN Screen für alle drei Kinds —
/// Live als Kanalliste (mit Now/Next je Quelle), Filme/Serien als Poster-Grid. B-440 „Quelle =
/// Space": gescoped auf die EINE aktive Quelle (kein Vermischen mehr), Reihenfolge „zuletzt
/// favorisiert zuerst" (`favoriteChannelSnapshots`, Punkt-Lookups über den streamID-Index aus
/// PR #51). Keine Pagination: Favoriten sind Nutzer-Auswahl (Dutzende), der Lese-Deckel sitzt in
/// der API.
struct FavoritesScreen: View {
    let kind: ChannelKind

    // Muster `HomeScreen`: @Query-Filter leitet sich nicht aus geänderten init-Parametern neu ab
    // — ein Quellwechsel erzwingt Neuaufbau über .id(active).
    @AppStorage("activeSourceID") private var activeSourceIDRaw: String = ""
    @Query(sort: [SortDescriptor(\Source.createdAt)]) private var allSources: [Source]
    @Environment(SourceSwitchCoordinator.self) private var sourceSwitchCoordinator

    var body: some View {
        let committed = UUID(uuidString: activeSourceIDRaw)
        let active = sourceSwitchCoordinator.effectiveSourceID(committedSourceID: committed)
        FavoritesContent(kind: kind, activeSourceID: active)
            .id(active)
    }
}

struct FavoritesContent: View {
    let kind: ChannelKind
    let activeSourceID: UUID?

    /// Die eine aktive Quelle (B-440) — liefert `Source` fürs Routing/Playback je Zeile.
    @Query var sources: [Source]
    /// Klein (Nutzer-Auswahl) — treibt als Task-ID das Nachladen: Entfernen/Hinzufügen (auch via
    /// CloudKit-Sync) aktualisiert die Seite sofort.
    @Query var favorites: [FavoriteChannel]

    @Environment(\.modelContext) var modelContext
    @Environment(ImportFlowController.self) var importController
    @Environment(ArtworkLoaderProvider.self) private var artworkLoaderProvider
    /// B-876 PR 7a (A9): Favoriten aus gesperrten oder erkannten Erwachsenen-Kategorien fehlen unter
    /// greifender Sperre; Zeilen und Urteil stammen aus derselben Klammer, und die Zeilen leben nur
    /// unter der Lese-Epoche, für die sie gelesen wurden.
    @Environment(ParentalControlModel.self) var parentalControl
    /// B-908 P6-3b: Welt des gruppierten Einstiegs (Tipp) und Nachlauf der Ausblendungen — nur in Betriebsart gebraucht.
    @Environment(SourceSwitchCoordinator.self) var sourceSwitchCoordinator
    @Environment(AppRouter.self) var router
    @Environment(\.modelSaveTicks) private var modelSaveTicks
    /// B-908 P6-3b: Wecker für Nutzerschalter und (nur Debug) Lese-Tor, nur zum Neuzeichnen; den Wert liefert
    /// `TitleListMode.current` (`titleListTrigger`).
    @AppStorage(TitleGroupingUserSetting.key) var observedGroupingSwitch = TitleGroupingUserSetting.defaultValue
    #if DEBUG
    @AppStorage(TitleGroupingReadGate.debugKey) var observedDebugGate: Bool?
    #endif
    /// CINÉ-Redesign (B-460 Hellmodus-Fix): warmer Neutral-Hintergrund statt System-Weiß/-Schwarz
    /// — trägt sowohl die Live-Liste (`leinwandFormBackground` versteckt deren System-Hintergrund)
    /// als auch das Poster-Grid (ScrollView ist ohnehin transparent, reiner Farbtausch dahinter).
    @Environment(\.colorScheme) private var colorScheme
    @State var channels: [CachedChannelSnapshot] = []
    /// B-463: M3U-Serienfavoriten der aktiven Quelle, über das Verzeichnis aufgelöst.
    @State var favoriteSeries: [CachedSeriesSnapshot] = []
    @State var isLoading = true
    /// B-876: Für welche Lese-Epoche `channels` und `favoriteSeries` gelesen wurden (`isDataPermitted`).
    @State var loadedLockEpoch: ContentLockEpoch?
    /// B-908 P6-3b: Zustand der Titel-Liste (Einträge der Lesung, Zähler, Reservierung des Tipps); nur in Betriebsart befüllt.
    @State var titleList = FavoritesTitleList()
    @State var selectedChannel: CachedChannelSnapshot?
    /// Wert-Ziele (B-432) — siehe Schleifen-Doku an `routedCardSelection`.
    @State var seriesTarget: ChannelDetailTarget?
    @State var movieTarget: ChannelDetailTarget?
    /// B-463: Wert-Ziel für M3U-Serienkarten (Muster `SeriesGroupGridScreen.seriesTarget`).
    @State var m3uSeriesTarget: SeriesDetailTarget?
    @State var artworkStore: RailArtworkStore?
    /// B-972: Plakat und Wertung einer gezeigten Karte bleiben stehen, solange die Seite offen ist.
    @State var cardFaces = CardFaceHolds()
    /// Now/Next braucht einen Store JE Quelle (Bestand: `NowNextViewStore(container:sourceID:)`)
    /// — quellübergreifende Liste ⇒ lazy Verzeichnis, befüllt in `load()` (nie im View-Aufbau).
    @State private var nowNextStores: [UUID: NowNextViewStore] = [:]
    #if !os(tvOS)
    /// B-898 R7d: gemessene Fensterbreite; Rand und Titel rechnen nach ihr, nie nach der Size Class.
    @State private var windowWidth: CGFloat = 0
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    #endif

    init(kind: ChannelKind, activeSourceID: UUID?) {
        self.kind = kind
        self.activeSourceID = activeSourceID
        let sid = activeSourceID ?? ActiveSourceStore.noActiveSourceSentinel
        _sources = Query(
            filter: #Predicate<Source> { $0.id == sid },
            sort: [SortDescriptor(\Source.createdAt)]
        )
        let kindRaw = kind.rawValue
        _favorites = Query(
            filter: #Predicate<FavoriteChannel> {
                $0.kindRawValue == kindRaw && $0.sourceID == sid
            },
            sort: [SortDescriptor(\FavoriteChannel.addedAt, order: .reverse)]
        )
    }

    /// Lädt neu, wenn sich die Favoriten-Menge ODER die sichtbaren Quellen ändern — UND wenn
    /// ein Import-Lauf endet (ein Refresh ersetzt die Cache-Zeilen,
    /// ohne dass sich Favoriten-/Quellen-IDs ändern; Muster `LiveListScreen`/`ChannelGroupScreen`).
    private struct LoadTaskID: Equatable {
        let favorites: FavoritesWake
        let sourceIDs: [UUID]
        let importPresented: Bool
        /// B-876: Eine neue Lese-Epoche (Sperrstand, Katalog-Zähler) liest neu.
        let lockEpoch: ContentLockEpoch
        /// B-908 P6-3b: Betriebsart samt Katalogzähler (`nil` ohne Betriebsart: dann ändert sich der Schlüssel bei keinem
        /// Katalogwechsel) und der Zähler der Ausblendungs-Ticks.
        let titleList: TitleListTrigger?
        /// Ausblendungs-Tick und Ladezähler der einen Wiederholung (B-908 G2).
        let counters: FavoritesLoadCounters
        /// B-908 P6-7c-1b (F-8): Das Schreib-Tor samt Generation entscheidet, ob entfernte Fassungen zählen; jeder Wechsel liest neu.
        let goneGate: TitleGroupingReleaseGate.Snapshot
    }

    /// B-876: Die Favoriten gelten nur für die Epoche, unter der sie gelesen wurden — beim
    /// Wieder-Sperren und nach einem Import **synchron** falsch, vor jedem `await` des Neuladens.
    var isDataPermitted: Bool { parentalControl.lockEpoch.permitsData(builtFor: loadedLockEpoch) }

    // Spalten und Kartenmaß kommen auf beiden Plattformen aus `CatalogGroupGridScreen.gridLayout(for:)`
    // (s. `+Grid.swift`, B-898 R2).

    #if os(tvOS)
    /// Auf tvOS trägt das Poster-Raster seine eigene Kopfzeile (`TVPosterGridChrome`) — der
    /// System-Titel stünde sonst doppelt darüber. Die Live-Liste behält ihn.
    private var navigationTitleKey: LocalizedStringKey {
        kind == .live ? "Favoriten" : ""
    }
    #else
    /// Breite, nach der Rand und Titel in Liste und Zuständen rechnen (B-898 R7d): die gemessene Fensterbreite.
    /// Das Raster rechnet mit der Breite seines eigenen Messpunkts (`+Grid`), dieselbe Größe.
    private var effectiveWindowWidth: CGFloat {
        GridMetrics.resolvedWindowWidth(measured: windowWidth, isRegularSizeClass: horizontalSizeClass == .regular)
    }
    #endif

    /// Lade- und Leerzustand zeigen **denselben Titel an derselben Stelle** wie Raster und Liste (Plan 4, Zustände;
    /// auf tvOS dieselbe Kopfzeile wie das Raster, Muster `CatalogGroupGridScreen.tvHeaderedState`).
    @ViewBuilder
    private func headeredState<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        #if os(tvOS)
        if kind == .live {
            content()
        } else {
            VStack(spacing: 0) {
                tvHeader
                content()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        #else
        CategoryTitledState(title: "Favoriten", windowWidth: effectiveWindowWidth) { content() }
        #endif
    }

    var body: some View {
        Group {
            if isLoading || !isDataPermitted {
                headeredState { ProgressView() }
            } else if channels.isEmpty && favoriteSeries.isEmpty {
                headeredState { emptyState }
            } else if kind == .live {
                list
            } else {
                grid
            }
        }
        // B-898 R7e: Rand 80 ab Fensterkante (Begründung am Modifier); seit R8a-3 auch für die Live-Favoriten.
        .tvCanvasEdges()
        // CINÉ-Redesign (B-460 Hellmodus-Fix): siehe `colorScheme`-Doku oben.
        .leinwandFormBackground(colorScheme)
        #if os(tvOS)
        .navigationTitle(navigationTitleKey)
        .inlineNavigationTitle()
        #else
        // B-898 R7d: Der Titel ist die erste Zeile des Inhalts (Bauart B); vorher stand er als kleiner Systemtitel
        // ohne Fläche über dem scrollenden Inhalt (B-921-Klasse). Die Leiste trägt nur den Zurück-Pfeil.
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { windowWidth = $0 }
        // R8a-1: Logofeldklasse aus derselben Messung wie Rand und Titel.
        .logoFieldClass(windowWidth: windowWidth)
        .leinwandPageBar("Favoriten", showsTitle: true)
        #endif
        .channelPlayerPresenter(selectedChannel: $selectedChannel, source: { source(for: $0.sourceID) })
        .seriesDetailDestination(target: destination($seriesTarget))
        .movieDetailDestination(target: destination($movieTarget))
        // B-463: M3U-Serienkarte → Seriendetail (Wert-Ziel, Muster `SeriesGroupGridScreen`).
        .navigationDestination(item: destination($m3uSeriesTarget)) { target in
            M3USeriesDetailEntry(series: target.series, source: target.source)
        }
        .holdsCardFaces(heldEntries, in: cardFaces, store: artworkLoaderProvider.sharedArtworkStore)
        .task {
            if kind != .live { artworkStore = artworkStore ?? artworkLoaderProvider.sharedArtworkStore }
        }
        // `restartingTask` statt `.task(id:)`: Ein verworfener Neustart ließe veraltete Favoriten stehen (B-985).
        .restartingTask(id: LoadTaskID(
            favorites: favoritesWake,
            sourceIDs: sources.map(\.id),
            importPresented: importController.isPresented,
            lockEpoch: parentalControl.lockEpoch,
            titleList: titleListTrigger,
            counters: titleList.counters,
            goneGate: goneGate
        )) {
            await runLoad()
        }
        // B-908 P6-3b: Der Nachlauf auf Ausblendungen läuft nur in Betriebsart (R11: nur Wecker, er liest nichts).
        .task(id: titleListTrigger != nil) { await listenForHiddenChanges(modelSaveTicks) }
    }

    // MARK: - Laden

    func load() async {
        let cache = ChannelCacheRepository.make(modelContainer: modelContext.container)
        let kind = kind
        // B-440: die eine aktive Quelle (leer, falls keine aktiv) — direkt aus `activeSourceID`
        // abgeleitet statt aus `sources` (Muster `SearchScreen.visibleSourceIDs`).
        let sourceIDs = activeSourceID.map { [$0] } ?? []
        // B-876: Die Epoche vor dem ersten `await` lesen; nicht mehr zulässige Daten fallen sofort weg.
        let lockEpoch = parentalControl.lockEpoch
        if !lockEpoch.permitsData(builtFor: loadedLockEpoch) {
            channels = []
            favoriteSeries = []
            titleList.clear()
            loadedLockEpoch = nil
        }
        // B-908 P6-3b: In Betriebsart liest der neue Leser (Eintrag je Titel); ohne sie bleibt jede Zeile wie heute.
        if let run = titleListRun(lockEpoch: lockEpoch) { return await loadTitleList(run) }
        // Ohne greifende Sperre genau der bisherige Lesepfad; sonst Urteil in der Klammer der Zeilen.
        let snapshots = (try? await cache.favoriteChannelSnapshots(
            kind: kind, sourceIDs: sourceIDs, locks: lockEpoch.snapshot
        )) ?? []
        // B-463: M3U-Serienfavoriten nur im Serien-Tab — Auflösung übers Verzeichnis.
        let seriesSnapshots: [CachedSeriesSnapshot]
        if kind == .series {
            await SeriesDirectoryHealCoordinator.shared.ensureHealed(
                container: modelContext.container, sourceIDs: sourceIDs
            )
            // B-590: VOR dem Lesen der Serien-Favoriten — die Migration ändert bestehende Zeilen
            // an Ort und Stelle, ohne deren Identität zu berühren. Liefe sie danach, zeigte dieser
            // Durchgang noch den alten Stand, und `LoadTaskID` würde ihn mangels geänderter IDs
            // nicht neu anstoßen. (Der Koordinator wartet intern die Heilung mit ab.)
            await FavoriteEpisodeMigrationCoordinator.shared.ensureMigrated(
                container: modelContext.container, sourceIDs: sourceIDs
            )
            seriesSnapshots = (try? await cache.favoriteSeriesSnapshots(
                sourceIDs: sourceIDs, locks: lockEpoch.snapshot
            )) ?? []
        } else {
            seriesSnapshots = []
        }
        // Ändern sich Favoriten/Quellen WÄHREND des Lookups, ist dieser Lauf
        // überholt — sein veraltetes Ergebnis darf den frischen Lauf nicht überschreiben (bis zu
        // 500 Punkt-Lookups, das Fenster ist real). Überholt heißt auch: eine neuere Kennung des
        // `restartingTask`, bevor SwiftUI den Abbruch zustellt (B-985).
        guard !Task.isCancelled, RestartingTaskRun.isCurrentRun, lockEpoch == parentalControl.lockEpoch else { return }
        loadedLockEpoch = lockEpoch
        favoriteSeries = seriesSnapshots
        titleList.adoptBase()
        // Now/Next-Stores VOR dem Anzeigen anlegen (nur Live) — Zustands-Mutation gehört in den
        // Task, nicht in den View-Aufbau.
        if kind == .live {
            for sourceID in Set(snapshots.compactMap(\.sourceID)) where nowNextStores[sourceID] == nil {
                nowNextStores[sourceID] = NowNextViewStore(container: modelContext.container, sourceID: sourceID)
            }
        }
        channels = snapshots
        isLoading = false
        notifyProbeLoaded(.adopted, isGrouping: false)
    }

    func source(for sourceID: UUID?) -> Source? {
        guard let sourceID else { return nil }
        return sources.first { $0.id == sourceID }
    }

    // MARK: - Live-Liste

    private var list: some View {
        List {
            #if !os(tvOS)
            // B-898 R7d: Titel als erste Zeile der Liste — nichts bleibt oben stehen.
            LeinwandPageTitle(Text("Favoriten"), metrics: PageTitleMetrics(windowWidth: effectiveWindowWidth))
                .listRowInsets(EdgeInsets())
                .listRowSeparator(.hidden)
                .listRowBackground(Color.clear)
            #endif
            ForEach(channels) { channel in
                row(for: channel)
            }
            // B-493 Fix (b): am ForEach, nicht am List — sonst wirkungslos.
            #if os(tvOS)
            .leinwandListRowBackground(colorScheme)
            // R8a-3: Rand 80 ab Fensterkante für die Zeile selbst; die Systemliste setzte sonst von sich aus 20 pt Einzug
            // (am Simulator gemessen: Zeile 20 … 1900 bei Fensterkante 0 … 1920).
            .listRowInsets(EdgeInsets(
                top: 0, leading: GridMetrics(windowWidth: 1_920, isTV: true).margin, bottom: 0,
                trailing: GridMetrics(windowWidth: 1_920, isTV: true).margin
            ))
            #else
            // B-898 R7d: Die Live-Favoriten sitzen als randlose Zeilen auf dem Boden (wie die Senderliste, B-798);
            // `leinwandListRowBackground` wäre die erhöhte Karte und läse sich unter dem freien Titel als Kante.
            .leinwandFloorListRowBackground(colorScheme)
            // Logo und Text beginnen auf der Randlinie des Titels (Fensterbreite), nicht auf dem Systemrand.
            .listRowInsets(EdgeInsets(
                top: 0, leading: GridMetrics(windowWidth: effectiveWindowWidth).margin,
                bottom: 0, trailing: GridMetrics(windowWidth: effectiveWindowWidth).margin
            ))
            #endif
        }
        #if !os(tvOS)
        .listStyle(.plain)
        #endif
    }

    @ViewBuilder
    private func row(for channel: CachedChannelSnapshot) -> some View {
        let store = channel.sourceID.flatMap { nowNextStores[$0] }
        Group {
            routedChannelRow(
                snapshot: channel, source: source(for: channel.sourceID), selectedChannel: $selectedChannel
            ) { onTap in
                // Inhaltsart und damit Höhe und Punkt entscheidet die Zeile selbst (`ChannelRow.effectiveMode`).
                ChannelRow(channel: channel, nowNextStore: store, isFavorite: true, onTap: onTap)
            }
        }
        .contextMenu {
            removeButton(for: channel)
        }
        #if os(iOS)
        .swipeActions(edge: .trailing) {
            removeButton(for: channel)
        }
        #endif
    }

    // Poster-Grid (Filme/Serien) inkl. M3U-Serienkarten: `FavoritesScreen+Grid.swift` (B-463,
    // Datei-Aufteilung wegen der 250-Zeilen-Grenze — Muster `M3USeriesDetailScreen+Episodes`).

    // MARK: - Entfernen

    func removeButton(for channel: CachedChannelSnapshot) -> some View {
        Button("Aus Favoriten entfernen", systemImage: "star.slash") {
            remove(channel)
        }
    }

    /// `toggle` entfernt den Treffer der aktiven Quelle — exakt die Semantik der Kanal-Zeilen
    /// (Bestand `ChannelGroupScreen.toggleFavorite`). B-440: kein `profileID` mehr — das
    /// Profil-Konzept wird abgelöst (`toggle` hat einen `nil`-Default).
    func remove(_ channel: CachedChannelSnapshot, onFailure: (@MainActor () -> Void)? = nil) {
        guard let sourceID = channel.sourceID else { onFailure?(); return }
        let (container, streamID, channelKind) = (modelContext.container, channel.streamID, channel.kind)
        let lockBox = parentalControl.snapshotBox
        Task {
            do {
                let isFavorite = try await FavoriteRepository.make(modelContainer: container).toggle(
                    channelStreamID: streamID, sourceID: sourceID, kind: channelKind, lockBox: lockBox
                )
                if isFavorite { onFailure?() }
            } catch {
                onFailure?()
                logQuietFailure(error, "FavoritesScreen.remove")
            }
        }
    }

    private var emptyState: some View {
        ContentUnavailableView {
            Label("Keine Favoriten", systemImage: "star.slash")
        } description: {
            Text("Halte einen Kanal oder eine Karte gedrückt, um Favoriten hinzuzufügen.")
        }
    }
}
