import SwiftUI
import SwiftData
import IPTVDesignSystem
import IPTVMetadata
import IPTVModels
import IPTVSync
import IPTVDownloads

/// M3U-Seriendetail. Lokale Episodenabfrage und Direkt-Playback bleiben vom Xtream-Pfad getrennt;
/// Ziel-Folge, Staffel und Zeilenfortschritt stammen aus demselben getesteten Resolver.
struct M3USeriesDetailScreen: View {
    let series: CachedSeriesSnapshot
    let source: SourceSnapshot?
    let preferredEpisodeStreamID: String?
    /// Zugangsfabrik der TMDB-Abrufe — im Betrieb der gemeinsame Zugang der App; eine Naht für gehostete Tests
    /// (Transportzähler: hinter dem Jugendschutz-Tor darf nie ein Abruf entstehen).
    let makeTMDBAccess: @Sendable () -> TMDBAccess?
    /// Die Naht der Ladeabrufe (Folgen, Fortschritt) — im Betrieb die heutigen Abrufe; eine Naht für gehostete Tests
    /// (B-908 P4c-2).
    let loading: M3USeriesDetailLoading
    /// Die Fassungswahl (B-908 P4c-2, Plan §26.3). `nil` (Vorgabe) heißt: die Seite wie in der Basis, ohne Leser und
    /// ohne Knopf. Mit Wert liest die Seite das Deck ihrer eigenen Verzeichnisidentität (`series`) und bietet den
    /// Seitenwechsel an; die Konstanten der Seite bleiben das einzige Ziel jeder Aktion.
    let versionSwitch: M3UVersionSwitch?

    init(
        series: CachedSeriesSnapshot,
        source: SourceSnapshot?,
        preferredEpisodeStreamID: String? = nil,
        makeTMDBAccess: @escaping @Sendable () -> TMDBAccess? = TMDBAccessFactory.makeAccess,
        loading: M3USeriesDetailLoading = .live,
        versionSwitch: M3UVersionSwitch? = nil
    ) {
        self.makeTMDBAccess = makeTMDBAccess
        self.loading = loading
        self.versionSwitch = versionSwitch
        self.series = series
        self.source = source
        self.preferredEpisodeStreamID = preferredEpisodeStreamID
    }

    @Environment(\.modelContext) var modelContext
    /// B-695: Der app-weit geteilte Artwork-Loader — gebraucht, um beim Einreihen eines
    /// Downloads DIESELBE Bildregel auszuführen wie die Downloads-Liste.
    @Environment(ArtworkLoaderProvider.self) var artworkLoaderProvider
    @Environment(\.dismiss) var dismiss
    @Environment(\.accessibilityReduceMotion) var reduceMotion
    @Environment(\.colorScheme) var colorScheme
    @Environment(\.dynamicTypeSize) var dynamicTypeSize
    @Environment(\.downloadUIController) var downloadController
    /// Stempel des Deck-Laufs (Sperr- und Katalogzähler); nur die Fassungswahl liest ihn (`M3USeriesDetailScreen+Versions`).
    @Environment(ParentalControlModel.self) var parentalControl
    @Query var downloadRows: [OfflineDownload]
    @State var downloadPrompt = DownloadPromptState()
    @State var seasonDownloadPrompt = SeasonDownloadPromptState()
    @State var isSeasonDownloadOperationInFlight = false
    @State var downloadNetworkClass: DownloadNetworkClass?
    @State var loadAttempt = 0
    /// Das Fach für das Verzeichnis-Deck der Fassungen (S1); bleibt ohne `versionSwitch` leer und ungelesen.
    @State var versionDeck = SeriesDirectoryDeckSlot()
    /// Die Nummer des jüngsten Ladelaufs: Fortschritt und Übernahme werden nur für den noch gültigen Lauf übernommen
    /// (B-908 P4c-2, A2). Der Start eines Laufs erhöht sie vor dem ersten `await`.
    @State var loadRun = 0
    /// Die Nummer der jüngsten Fortschrittsanforderung; gilt an der Schreibstelle zusammen mit `loadRun`.
    @State var progressRequest = 0
    /// Der Ladelauf, in dem die Übernahme schon angewendet (verbraucht) wurde; jeder neue Lauf beginnt unverbraucht.
    @State var carryConsumedRun = -1
    #if DEBUG
    /// Beobachtet den Debug-Öffner des Lese-Tors, damit sein Schließen die Seite sofort neu zeichnet (B5).
    @AppStorage(TitleGroupingReadGate.debugKey) var observedDebugGate: Bool?
    #endif
    @State var episodes: [CachedChannelSnapshot] = []
    @State var episodeEntries: [LoadedEpisode] = []
    @State var isLoading = true
    /// Die Staffelwahl mit Herkunft (B-908 P5d-3b, E14); `selectedSeasonLabel` ist die berechnete Lese-Eigenschaft darüber.
    @State var seasonSelection = SeriesSeasonSelection()
    @State var selectedPlayback: PlaybackSelection?
    /// B-908 P4e-2: Ticket und Dialog von „Andere Fassung wählen“ (Fehleransicht des Players).
    @State var otherVersion = OtherVersionState()
    @State var expandedEpisodeID: String?
    /// B-629: Der bestehende Screen bleibt beim Eintreffen eines TMDB-Schlüssels nicht eingefroren
    /// (B-902 PR 5c; Abdruck in `enrichmentFingerprint`).
    @AppStorage(TMDBKeyConfiguration.keyGenerationKey) var tmdbKeyGeneration = 0
    /// Der TMDB-Treffer samt Güte und die reichen Angaben **als ein Stand** — es gibt keine Anbieterbasis
    /// außer Verzeichniseintrag (`seriesDisplay`).
    @State var tmdbState: SeriesTMDBState?
    /// `true`, sobald der Lauf ein **verbindliches** Ergebnis hat (`SeriesEpisodePlotRequest.tmdbID`); der Treffer
    /// davor ist nur eine vorläufige lokale Lesung.
    @State var tmdbIsBinding = false
    /// B-907 PR 5b: siehe `SeriesDetailScreen` — die Serien-IMDb-Nummer für den Player, an einer Stelle geschrieben.
    @State var segmentContext = SeriesSegmentContext()
    /// B-628: Folgen-Beschreibungen der GERADE GEWÄHLTEN Staffel, nach Folgennummer, **samt der Werknummer**, für
    /// die sie geladen wurden. M3U-Playlists liefern meist keine Folgentexte — hier kommen sie von TMDB; wo die
    /// Playlist einen hat, entscheidet die Güte (Regel 5.2).
    @State var episodePlots: SeriesEpisodePlots = .empty
    @State var isPlotExpanded = false
    /// Reserviert der Kopf noch leere Zeilen? Endet der Ladelauf ohne Angaben, entfallen sie einmalig.
    @State var headReservation = DetailHeadReservation()
    /// Der Kopf erscheint einmal vollständig, danach füllt sich nur Leeres (B-972).
    @State var headReveal = DetailHeadReveal()
    /// Der zuletzt gezeichnete Titel, für laufende Aufträge (`DetailDrawnTitle`).
    @State var drawnTitle = DetailDrawnTitle()
    /// Fremdwertungen über MDBList (B-909 PR 3): Gegenstand und Wertungen mit Besitzer; der Dienst ist die eine
    /// Instanz der App.
    @State var ratingsState = DetailRatingsState.empty
    @Environment(\.mdblistService) var mdblistService
    /// Ein neuer oder entfernter MDBList-Schlüssel startet den Wertungslauf neu — nicht den Hauptlauf.
    @AppStorage(MDBListKeyConfiguration.keyGenerationKey) var mdblistKeyGeneration = 0
    /// B-882: Rohwert der Darstellung „Plakat"/„Szenenbild" (gerätelokal).
    @AppStorage(ArtworkPresentation.detailKey) var artworkPresentationRaw = ""
    /// B-898 R3b: Fensterform und Angebot von „Automatisch“, einmal je Fenster in `AppRootView` gemessen.
    @Environment(\.artworkContext) var artworkContext
    /// Der **eigene** Stand dieser Fassung (B-908 P5d-3b): `progressResult` und `progressSnapshots` sind die berechneten
    /// Lese-Eigenschaften darüber (`M3USeriesDetailScreen+EpisodeStand`), die bei geltender Überlagerung den Titelstand zeigen.
    @State var ownProgressResult = SeriesEpisodeProgressResolver.Result(
        rows: [], cta: nil, initialSeasonLabel: nil
    )
    @State var ownProgressSnapshots: [String: WatchProgressSnapshot] = [:]
    /// Fach, Überlagerung und festgehaltenes Knopfziel des Folgenstands (eine Zeile, Typlängen-Grenze).
    @State var standState = EpisodeStandState()
    /// Die Erfassung, unter der ein Pin mit Herkunft Titelstand übernommen wurde; `nil` für eigene Pins.
    @State var pinCapture: PinCapture?
    /// Die Revision der Ausblendungen beim `begin` der jüngsten Lesung und beim Bau der Überlagerung.
    @State var standRevision = 0
    @State var overlayRevision = 0
    @State var didApplyPreferredEpisodeFocus = false
    // B-533③ Task 4 (Handoff 10a): der „Details"-Push wird über ein bool'sches
    // Signal ausgelöst, das Ziel-Modell aber LIVE im Ziel-Closure aus dem aktuellen Zustand gebaut
    // (s. `body`) — so zieht die nach `isLoading = false` eintreffende TMDB-Anreicherung nach.
    // `TVSeriesInfoModel` lebt nur im tvOS-Target, auf iOS existiert der Typ nicht.
    #if os(tvOS)
    @State var isShowingSeriesInfo = false
    #endif

    /// B-876 PR 6: Tor in der Zielansicht. Das Verzeichnis kennt seine Kategorie selbst
    /// (`series.groupTitle`); ohne Quelle gibt es keinen Katalogbezug.
    var body: some View {
        ParentalTargetGate(target: series.sourceID.map {
            .group(HiddenGroupKey(sourceID: $0, kind: .series, groupTitle: series.groupTitle))
        }) { versionedBody }
    }

    /// Ohne Fassungswahl wörtlich `unlockedBody`; mit ihr zusätzlich der Lauf, der das Deck liest. Die Wahl ist je
    /// Seite konstant (die Hülle friert sie ein), die Verzweigung wechselt also nie.
    @ViewBuilder
    private var versionedBody: some View {
        if versionSwitch != nil {
            // swiftlint:disable:next redundant_discardable_let
            let _ = observeProbe()
            unlockedBody
                .restartingTask(id: deckTaskKey) { await loadDeck() }
                .restartingTask(id: standRunKey) { await loadEpisodeStand(order: taskOrder) }
                .modifier(otherVersionDialog)
        } else {
            unlockedBody
        }
    }
}

// Ausgelagert aus dem Struct-Rumpf (Typlängen-Gate) — `private`-Zugriff bleibt, weil dieselbe Datei.
extension M3USeriesDetailScreen {
    var unlockedBody: some View {
        content
            #if os(iOS)
            .downloadPrompt(downloadPrompt)
            .seasonDownloadPrompt(seasonDownloadPrompt)
            .downloadNetworkClassUpdates(downloadController, networkClass: $downloadNetworkClass)
            #endif
            .navigationTitle(navigationTitle)
            .hidesNavigationBarTitle()
            .detailNavigationBar()
            .inlineNavigationTitle()
            .background { DesignTokens.background(for: colorScheme).ignoresSafeArea() }
            // B-463: Favoriten-Stern mit Serien-Identität — gleiche Platzierung wie der
            // Xtream-Stern (`SeriesDetailScreen`).
            // B-533③ Task 3: entfällt auf tvOS — dort trägt der runde Merken-Button in
            // `TVSeriesDetailLayout`s Button-Reihe dieselbe Mechanik (Muster `SeriesDetailScreen`,
            // Task 2), eine zweite Toolbar-Andockstelle wäre redundant.
            #if !os(tvOS)
            .toolbar {
                // Der Fassungsknopf (B-908) links vom Stern, in jedem Zustand der Seite.
                DetailVersionToolbarItem(version: versionSwitch == nil ? nil : versionPresentation, onSelect: chooseVersion)
                if let sourceID = series.sourceID {
                    ToolbarItem(placement: .primaryAction) {
                        // Titel-Stern oder wörtlich der heutige Stern (B-908 P5b-3b, `M3USeriesTitleFavorite`).
                        // Eine feste Hülle (B-972): Wechselt der Inhalt vom einfachen Stern zum Titel-Stern, sobald die Fassungen
                        // gelesen sind, ist es für die Leiste derselbe Knopf — sonst blendet sie ihn sichtbar aus und wieder ein.
                        ZStack { favoriteStar(sourceID: sourceID) }
                    }
                    .duoVisibilityPriority(.high)
                }
            }
            #endif
            .task(id: headLoadKey) {
                let attempt = headReservation.begin(owner: series.id)
                let reveal = headReveal.begin(headLoadKey)
                await load(reveal: reveal)
                // Der Versuch ist zu Ende: Läuft keiner mehr, entfällt, was dann fehlt — auch nach einem Abbruch und auch
                // auf dem Apple TV (Plan R6, Befund 7). Der Kopf erscheint nur nach einem nicht abgebrochenen Lauf.
                headReservation.settle(attempt)
                if !Task.isCancelled { headReveal.finish(reveal) }
            }
            .task(id: ratingsRun) { await loadRatings(ratingsRun) }
            .detailHeadReveal($headReveal, frame: headFrame, opening: .init(ratingsRun), drawn: drawnTitle)
            // B-907 PR 5b: die einzige Schreibstelle des Serienkontexts (`SeriesSegmentContextRule`).
            .onChange(of: SeriesSegmentContextRule.imdbID(for: tmdbState, isBinding: tmdbIsBinding), initial: true) { _, imdbID in
                segmentContext.imdbID = imdbID
            }
            // B-696: siehe `SeriesDetailScreen` — dieselbe Nachtrag-Regel, dieselbe Kennung.
            .task(id: artworkBackfillTaskID) {
                await artworkBackfillTask()
            }
            .fullScreenCover(item: $selectedPlayback, onDismiss: playerDismissed) { selection in
                episodePlayer(selection)
                    .onDisappear { playerDisappeared(selection.closeID) }
            }
            // B-533③ Task 4 (Handoff 10a): Modell LIVE aus dem aktuellen Zustand
            // bauen statt bei Tap einzufrieren — die TMDB-Anreicherung liefert Plot/Cast erst NACH
            // `isLoading = false`; bei M3U kommen diese Felder AUSSCHLIESSLICH von dort, ein früher
            // „Details"-Tap zeigte sonst dauerhaft leere Felder. `buildInfoModel` liest nur bereits
            // geladene Werte (kein Netz-/Query-Zugriff).
            #if os(tvOS)
            .navigationDestination(isPresented: $isShowingSeriesInfo) {
                TVSeriesInfoScreen(model: buildInfoModel())
            }
            #else
            // B-653, gleiche Regel wie auf der Filmseite: Kehrt das
            // Netz zurück, während die Anreicherung dieser Serie noch fehlt, holt die Seite sie
            // selbst. Ein Auslöser, kein gemerkter Zustand — die Folgenliste darunter ist ohnehin
            // lokal und bleibt unberührt.
            .onChange(of: downloadNetworkClass) { previous, current in
                guard previous == .offline, let current, current != .offline else { return }
                guard tmdbState?.rich == nil else { return }
                loadAttempt += 1
            }
            #endif
    }

    /// B-921: Der Titel bleibt als `navigationTitle` gesetzt (VoiceOver, Rücksprung-Menü per langem
    /// Druck auf Zurück), wird in der Leiste aber nie gezeichnet (`hidesNavigationBarTitle`).
    var navigationTitle: String {
        #if os(iOS)
        headFrame.content.heroTitle
        #else
        // Nur der episodenslose Rückfall braucht einen Navigationstitel. Die Bühne zeigt den Serientitel selbst, auch beim
        // Laden, und darf ihn nicht als Geister-Titel doppeln.
        isLoading || isHeroVisible ? "" : headFrame.content.title
        #endif
    }

    var isHeroVisible: Bool { !isLoading && !episodes.isEmpty }

    var content: some View {
        platformContent
    }

    @ViewBuilder
    private var platformContent: some View {
        if isLoading {
            loadingView
        } else if episodes.isEmpty {
            M3USeriesNoEpisodesState(
                version: versionSwitch == nil ? nil : versionPresentation, onSelectVersion: chooseVersion
            ) {
                dismiss()
            }
        } else {
            loadedView
        }
    }

    func load(reveal: DetailHeadReveal.Run) async {
        // Ein neuer Ladelauf beginnt: Fortschritt und Übernahme eines älteren Laufs (auch eine verspätete Rückkehr aus
        // dem Player) werden ab jetzt nicht mehr übernommen; die Übernahme gilt erneut als Startstaffel (A2).
        let run = beginLoadRun()
        // B-975: Eintrag und Katalogstand vor dem ersten `await` — ein Import während des Ladens entwertet den Titel.
        let entry = CatalogEntryKey(series: series)
        let generation = entry.catalogGeneration
        tmdbState = nil
        tmdbIsBinding = false
        ownProgressSnapshots = [:]
        ownProgressResult = .init(rows: [], cta: nil, initialSeasonLabel: nil)
        // Die Überlagerung der alten Liste entfällt; das Fach bleibt (seine Laufnummer zählt weiter).
        standState.overlay = nil
        standState.pin = nil
        pinCapture = nil
        episodeEntries = []
        expandedEpisodeID = nil
        isPlotExpanded = false
        // B-628: Auch die Folgen-Beschreibungen gehören zur Serie. Ohne diese
        // Zeile blieben sie beim Wiederverwenden der View stehen, und die erste Darstellung der
        // NEUEN Serie konnte die Texte der vorherigen zeigen — wenn beide dieselbe Staffelnummer
        // haben, passt die Zuordnung ja formal. Der Reset gehört hierher und nicht in den Index:
        // Die neuen Folgen entstehen ausschließlich NACH dieser Stelle, in derselben Funktion.
        episodePlots = .empty
        // B-608: Diese View wird über `navigationDestination` WIEDERVERWENDET — beim Öffnen einer
        // zweiten Serie ist es dieselbe Instanz mit demselben `@State`. Ohne dieses Zurücksetzen
        // blieb „Staffel 5" der vorherigen Serie stehen (Leerzustand bei einer Serie mit zwei
        // Staffeln), und die Weiterschauen-Vorauswahl griff bei jeder weiteren Serie nie wieder.
        seasonSelection.reset()
        didApplyPreferredEpisodeFocus = false

        guard let sourceID = series.sourceID else {
            episodes = []
            isLoading = false
            return
        }
        let loaded = await loading.loadEpisodes(modelContext.container, sourceID, series.seriesKey, series.groupTitle)
        guard !Task.isCancelled else { return }
        episodes = loaded
        episodeEntries = makeEpisodeEntries(loaded)
        // Fortschritt vor dem Ende von `isLoading` auflösen — sonst wären Episodenzeilen
        // kurz tippbar, obwohl Resume noch unbekannt und „Neu beginnen“ damit verloren.
        // Gelesen wird zuerst, übernommen wird erst an der Schreibstelle des noch gültigen Laufs (`commitProgress`).
        let read = await readProgress(request: reserveProgressRequest())
        // Der Folgenstand wird **vor** der Übernahme gelesen (ES-H16): Beim ersten geladenen Bild steht die Überlagerung schon.
        await loadEpisodeStand(order: EpisodeStandOrder(loadRun: run, request: read.request, fromTask: false))
        guard commitProgress(read, run: run) else { return }
        // Gerätetest 2026-10-15: Ein lokal bekannter Treffer steht schon mit dem ersten sichtbaren
        // Zustand, sonst erschiene erst das Anbieterbild und würde danach ersetzt.
        let known = await enrichmentFlow.knownMatch()
        guard !Task.isCancelled else { return }
        tmdbState = SeriesTMDBState.adopting(known, over: tmdbState); rebindRatings()
        // Auch beim lokal bekannten Treffer: gespeicherte Wertungen stehen ohne Netz sofort.
        // Ein abgelöster Lauf beendet den Ladezustand des neueren nicht.
        guard await adoptStoredRatings() else { return }
        isLoading = false
        await enrich(entry: entry, generation: generation)
    }

    /// Beginnt einen Ladelauf: Nummer hoch (vor dem ersten `await`), Ladezustand an.
    func beginLoadRun() -> Int {
        loadRun += 1
        isLoading = true
        return loadRun
    }

    /// Treffer und reiche Angaben über `SeriesEnrichmentFlow`. M3U kennt keine Anbieter-Kennung, keinen
    /// Panel-Titel und kein Jahr; es gibt keinen Sitzungsstand. Das Gedächtnis zurückgewiesener Kennungen teilt
    /// sich die Seite mit den Kacheln.
    var enrichmentFlow: SeriesEnrichmentFlow {
        SeriesEnrichmentFlow(
            store: TMDBTitleStore.make(modelContainer: modelContext.container),
            makeAccess: makeTMDBAccess,
            rejectionMemo: artworkLoaderProvider.loader,
            catalogTitle: series.displayTitle,
            sourceID: series.sourceID,
            contentLanguage: contentLanguage
        )
    }

}

extension M3USeriesDetailScreen {
    /// B-604: die geordnete Folgenliste für Autoplay — dieselbe Reihenfolge und dieselben Items wie
    /// ein Episoden-Tap, dieselbe Beschriftung wie die Folgenliste (`episodePrefix`). Leerer
    /// Bestand ergibt eine leere Queue, dann gibt es schlicht kein Autoplay.
    func currentAutoplayQueue() -> EpisodeAutoplayQueue? {
        let entries = episodeEntries.map { entry -> EpisodeAutoplayQueue.Entry in
            let episode = entry.resolverEpisode
            let onlineItem = PlayableItem(
                channelSnapshot: entry.snapshot,
                title: entry.snapshot.name,
                seriesTitle: series.displayTitle,
                directoryTitleKey: series.titleKey
            )
            return EpisodeAutoplayQueue.Entry(
                onlineItem: onlineItem,
                preferredDownload: downloadSupport.snapshot(forStreamID: onlineItem.streamID),
                seasonNumber: episode.seasonNumber,
                episodeNumber: episode.episodeNumber,
                displayLabel: episodePrefix(episode)
            )
        }
        return EpisodeAutoplayQueue(entries: entries)
    }

    struct PlaybackSelection: Identifiable {
        let id: String
        let item: PlayableItem
        let resumePolicy: PlaybackResumePolicy
        /// B-908 P5d-3b (N2): Woher das Ziel dieses Starts stammt (Titelstand oder eigen); geht mit dem Fehlerticket weiter.
        var targetOrigin: SeriesVersionCarry.Origin = .own
        /// Die ursprüngliche Erfassung dieses Ziels, wenn es aus einem Titelstand stammt.
        var targetCapture: PinCapture?
        /// B-908 P4e-1: Kennung des Merk-Anspruchs dieses Starts; `nil` ohne Fassungswahl.
        var memoID: UUID?
        /// B-908 P4e-2: eigene Kennung dieser Player-Präsentation, unabhängig von der Merk-Kennung.
        let closeID = UUID()
    }

    struct LoadedEpisode {
        let snapshot: CachedChannelSnapshot
        let resolverEpisode: SeriesEpisodeProgressResolver.Episode
    }

    #if !os(tvOS)
    /// Folgenzahl, Beschreibung, Besetzung und Stab unter dem Kopf. Die Beschreibung steht immer unter dem
    /// Kopf, auch zweigeteilt (Nutzerentscheid 2026-11-23).
    func seriesInformation(_ content: DetailHeadContent, metrics: DetailStageMetrics) -> some View {
        VStack(alignment: .leading, spacing: Spacing.s16) {
            // Folgenzahl in der Meta-Schrift über der Beschreibung (B-898 R5a, Plan R5 3.3).
            Text(CountedText.episodes(episodes.count))
                .font(TextRole.meta.font)
                .foregroundStyle(.secondary)
            DetailPlotText(plot: content.plot, metrics: metrics, isExpanded: isPlotExpanded, onExpand: expandPlot)
            DetailCastRail(cast: content.cast, metrics: metrics)
            CrewLine(director: content.director, writers: content.writers)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
    #endif

    @ViewBuilder
    func episodePlayer(_ selection: PlaybackSelection) -> some View {
        if source != nil || selection.item.localDownloadID != nil {
            PlayerScreen(
                item: selection.item,
                source: source,
                resumePolicy: selection.resumePolicy,
                autoplayQueue: currentAutoplayQueue(),
                titleResume: standApplies,
                titleEpisodeDirectory: SeriesDirectoryRef(series).map {
                    TitleEpisodeDirectoryContext(ref: $0, titleKey: series.titleKey)
                },
                segmentContext: segmentContext,
                onPlaybackBegan: selection.memoID.map { id in { began in playbackBegan(began, memoID: id) } },
                versionOffer: versionOffer(for: selection.memoID == nil ? nil : selection.closeID)
            )
        } else {
            ZStack {
                Color.black.ignoresSafeArea()
                VStack(spacing: Spacing.s16) {
                    Text("Die Quelle dieses Kanals ist nicht mehr verfügbar.")
                        .foregroundStyle(.white)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, Spacing.s32)
                    Button("Schließen") { selectedPlayback = nil }
                        .buttonStyle(.borderedProminent)
                }
            }
        }
    }
}

private struct M3USeriesNoEpisodesState: View {
    /// Fassungswahl (B-908 P4d-2, TV6): Auf dem Apple TV bleibt der Rückwechsel erreichbar, wenn die gewählte Fassung leer
    /// ist; auf iPhone und iPad steht der Knopf in der Werkzeugleiste.
    var version: DetailVersionPresentation?
    var onSelectVersion: (DetailVersionChoice) -> Void = { _ in }
    let onDismiss: () -> Void

    #if os(tvOS)
    private enum Field: Hashable { case back, version }
    @FocusState private var focus: Field?
    #endif

    var body: some View {
        VStack(spacing: Spacing.s20) {
            ContentUnavailableView {
                Label("Keine Episoden", systemImage: "list.bullet")
            } description: {
                Text("Für diese Serie wurden keine Episoden gefunden.")
            }
            #if os(tvOS)
            // B-539/B-551: Der leere oder verwaiste Serienpfad behält einen sichtbaren Rückweg.
            // B-801: Innenabstand im Label, sonst liegt der Fokusring auf der Beschriftung.
            Button(action: onDismiss) {
                Text("Zurück")
                    .padding(.horizontal, Spacing.s32)
                    .padding(.vertical, Spacing.s16)
            }
            .leinwandFocusableCapsuleButtonStyle()
            .focused($focus, equals: .back)
            if let version {
                TVVersionButton(version: version, onSelect: onSelectVersion, showsTitle: true)
                    .focused($focus, equals: .version)
            }
            #endif
        }
        #if os(tvOS)
        .defaultFocus($focus, .back)
        .onChange(of: focus) { oldValue, newValue in
            if oldValue == .version, newValue == nil, version == nil { focus = .back }
        }
        .onChange(of: version == nil) { _, isGone in
            if isGone, focus == .version { focus = .back }
        }
        #endif
    }
}
