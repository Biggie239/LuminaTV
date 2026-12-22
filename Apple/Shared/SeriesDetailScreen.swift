import SwiftUI
import SwiftData
import IPTVDesignSystem
import IPTVMetadata
import IPTVModels
import IPTVProviders
import IPTVSync
import IPTVDownloads

/// Xtream-Seriendetail. Provider-Laden und Playback bleiben eigenständig; Ziel-Folge, Staffel
/// und Zeilenfortschritt stammen ausschließlich aus `SeriesEpisodeProgressResolver`.
struct SeriesDetailScreen: View {
    let seriesStreamID: String
    let seriesTitle: String
    let seriesLogoURL: String?
    let source: SourceSnapshot
    /// Weiterschauen-Rail (B-495): Staffel/Episode vorauswählen und Fortsetzen-CTA setzen.
    let preferredEpisodeStreamID: String?
    /// TMDB-Kennung **des Anbieters** der Katalogzeile, von der dieser Besuch ausging — die Identität
    /// der Kachel für den Detail-Rückweg (`RailArtworkStore.reloadFromEnrichment`). `nil` ohne Kachel.
    let listTMDBID: Int?
    /// B-876 PR 8: Kategorie der Serie im Katalog (wo bekannt) — wird beim Einreihen einer Folge als
    /// Gruppentitel des Downloads festgehalten, damit er der Sperre seiner Kategorie folgt.
    let groupTitle: String?
    /// Zugangsfabrik der TMDB-Abrufe — im Betrieb der gemeinsame Zugang der App; eine Naht für gehostete Tests
    /// (Transportzähler: hinter dem Jugendschutz-Tor darf nie ein Abruf entstehen).
    let makeTMDBAccess: @Sendable () -> TMDBAccess?
    /// Die Naht der Ladeabrufe (Folgenliste, Fortschritt) — im Betrieb die heutigen Abrufe; eine Naht für gehostete
    /// Tests (B-908 P4c-1).
    let loading: SeriesDetailLoading
    /// Die Fassungswahl (B-908 P4c-1, Plan §26.3). `nil` (Vorgabe) heißt: die Seite wie in der Basis, ohne Leser und
    /// ohne Knopf. Mit Wert liest die Seite das Deck ihres eigenen Ziels (`seriesStreamID`) und bietet den
    /// Seitenwechsel an; die Konstanten der Seite bleiben das einzige Ziel jeder Aktion.
    let versionSwitch: SeriesVersionSwitch?
    /// Die Kennung der Serienzeile dieser Seite, als **Behauptung** für den Fortschritt ihrer Folgen (B-908 P5a, Plan
    /// §29.2): Der Einstieg kennt sie aus seiner Katalogzeile. `nil` bei geschlossenem Build-Gate (Vorgabe).
    let titleKey: String?

    init(
        seriesStreamID: String,
        seriesTitle: String,
        seriesLogoURL: String?,
        source: SourceSnapshot,
        preferredEpisodeStreamID: String? = nil,
        listTMDBID: Int? = nil,
        groupTitle: String? = nil,
        makeTMDBAccess: @escaping @Sendable () -> TMDBAccess? = TMDBAccessFactory.makeAccess,
        loading: SeriesDetailLoading = .live,
        versionSwitch: SeriesVersionSwitch? = nil,
        titleKey: String? = nil
    ) {
        self.titleKey = PlayableItem.claimedTitleKey(titleKey)
        self.makeTMDBAccess = makeTMDBAccess
        self.loading = loading
        self.versionSwitch = versionSwitch
        self.listTMDBID = listTMDBID
        self.groupTitle = groupTitle
        self.seriesStreamID = seriesStreamID
        self.seriesTitle = seriesTitle
        self.seriesLogoURL = seriesLogoURL
        self.source = source
        self.preferredEpisodeStreamID = preferredEpisodeStreamID
    }

    @Environment(\.modelContext) var modelContext
    /// B-695: Der app-weit geteilte Artwork-Loader — gebraucht, um beim Einreihen eines
    /// Downloads DIESELBE Bildregel auszuführen wie die Downloads-Liste.
    @Environment(ArtworkLoaderProvider.self) var artworkLoaderProvider
    /// B-709: Sitzungsspeicher — ein zweiter Besuch spart den Serien-Aufruf beim Anbieter,
    /// Folgenliste eingeschlossen.
    @Environment(DetailMetadataStore.self) var detailMetadataStore
    @Environment(\.accessibilityReduceMotion) var reduceMotion
    @Environment(\.colorScheme) var colorScheme
    @Environment(\.dynamicTypeSize) var dynamicTypeSize
    @Environment(\.downloadUIController) var downloadController
    @Query var downloadRows: [OfflineDownload]
    @State var downloadPrompt = DownloadPromptState()
    @State var seasonDownloadPrompt = SeasonDownloadPromptState()
    @State var isSeasonDownloadOperationInFlight = false
    @State var downloadNetworkClass: DownloadNetworkClass?
    @State var phase: Phase = .loading
    /// Stempel des Deck-Laufs (Sperr- und Katalogzähler); nur die Fassungswahl liest ihn (`SeriesDetailScreen+Versions`).
    @Environment(ParentalControlModel.self) var parentalControl
    /// Das Fach für das Deck der Fassungen (S1); bleibt ohne `versionSwitch` leer und ungelesen.
    @State var versionDeck = TitleDeckSlot()
    /// Die Nummer des jüngsten Ladelaufs: Fortschritt und Übernahme werden nur für den noch gültigen Lauf übernommen
    /// (B-908 P4c-1, A2). Der Start eines Laufs erhöht sie vor dem ersten `await`.
    @State var loadRun = 0
    /// Die Nummer der jüngsten Fortschrittsanforderung; gilt an der Schreibstelle zusammen mit `loadRun`.
    @State var progressRequest = 0
    /// Der Ladelauf, in dem die Übernahme schon angewendet (verbraucht) wurde; jeder neue Lauf beginnt unverbraucht.
    @State var carryConsumedRun = -1
    #if DEBUG
    /// Beobachtet den Debug-Öffner des Lese-Tors, damit sein Schließen die Seite sofort neu zeichnet (B5).
    @AppStorage(TitleGroupingReadGate.debugKey) var observedDebugGate: Bool?
    #endif
    /// Die Staffelwahl mit Herkunft (B-908 P5d-4, E14); `selectedSeasonLabel` ist die berechnete Lese-Eigenschaft darüber.
    @State var seasonSelection = SeriesSeasonSelection()
    @State var selectedPlayback: PlaybackSelection?
    /// B-908 P4e-2: Ticket und Dialog von „Andere Fassung wählen“ (Fehleransicht des Players).
    @State var otherVersion = OtherVersionState()
    @State var expandedEpisodeID: String?
    @State var loadAttempt = 0
    /// B-823: Gesetzt, wenn die Folgenliste aus dem lokalen Speicher stammt (ohne Verbindung):
    /// der Zeitpunkt, an dem der Anbieter sie zuletzt lieferte. Solche Stände kommen nie in den
    /// Sitzungsspeicher.
    @State var storedListDate: Date?
    /// B-629: Ein eintreffender TMDB-Schlüssel muss auch eine bereits sichtbare Serienseite neu auslösen
    /// (B-902 PR 5c; Abdruck in `enrichmentFingerprint`).
    @AppStorage(TMDBKeyConfiguration.keyGenerationKey) var tmdbKeyGeneration = 0
    /// Der TMDB-Treffer samt Güte und die reichen Angaben **als ein Stand** — unverschmolzen neben der
    /// Anbieterbasis (`phase`); die Anzeige wertet beides in `seriesDisplay` aus.
    @State var tmdbState: SeriesTMDBState?
    /// `true`, sobald der Lauf ein **verbindliches** Ergebnis hat (`SeriesEpisodePlotRequest.tmdbID`); der Treffer
    /// davor ist nur eine vorläufige lokale Lesung.
    @State var tmdbIsBinding = false
    /// B-907 PR 5b: Die IMDb-Nummer der Serie für den Player — geschrieben an genau einer Stelle (`.onChange` am
    /// Körper), nur bei verbindlicher, vertrauenswürdiger Zuordnung. Diese Seite bekommt den Dienst nie.
    @State var segmentContext = SeriesSegmentContext()
    /// B-628: Folgen-Beschreibungen der gerade gewählten Staffel, nach Folgennummer, **samt der Werknummer**, für
    /// die sie geladen wurden. Bei Xtream treten sie nach Güte gegen die Anbietertexte an (Regel 5.2).
    @State var episodePlots: SeriesEpisodePlots = .empty
    @State var isPlotExpanded = false
    /// Reserviert der Kopf noch leere Zeilen? Endet der Ladelauf ohne Angaben, entfallen sie einmalig.
    @State var headReservation = DetailHeadReservation()
    /// Der Kopf erscheint einmal vollständig, danach füllt sich nur Leeres (B-972).
    @State var headReveal = DetailHeadReveal()
    /// Der zuletzt gezeichnete Titel, für laufende Aufträge (`DetailDrawnTitle`).
    @State var drawnTitle = DetailDrawnTitle()
    /// Steht der Offline-Kopf (keine Folgenliste, kein Netz) mit einem lokal bekannten Treffer?
    @State var isOfflineHead = false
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
    /// Der **eigene** Stand dieser Fassung (B-908 P5d-4): `progressResult` und `progressSnapshots` sind die berechneten
    /// Lese-Eigenschaften darüber (`SeriesDetailScreen+EpisodeStand`), die bei geltender Überlagerung den Titelstand zeigen.
    @State var ownProgressResult = SeriesEpisodeProgressResolver.Result(rows: [], cta: nil, initialSeasonLabel: nil)
    @State var ownProgressSnapshots: [String: WatchProgressSnapshot] = [:]
    /// Fach, Überlagerung und festgehaltenes Knopfziel des Folgenstands (eine Zeile, Typlängen-Grenze).
    @State var standState = EpisodeStandState()
    /// Die Erfassung, unter der ein Pin mit Herkunft Titelstand übernommen wurde; `nil` für eigene Pins.
    @State var pinCapture: PinCapture?
    /// Die Revision der Ausblendungen beim `begin` der jüngsten Lesung und beim Bau der Überlagerung.
    @State var standRevision = 0
    @State var overlayRevision = 0
    /// Intern statt private (B-608, Datei-Split): Der ausgelagerte Fortschritts-Pfad
    /// (`SeriesDetailScreen+Progress.swift`) setzt und liest dieses Flag.
    @State var didApplyPreferredEpisodeFocus = false
    // B-533③ Task 4 (Handoff 10a): der „Details"-Push wird über ein bool'sches
    // Signal ausgelöst, das Ziel-Modell aber LIVE im Ziel-Closure aus dem aktuellen Zustand gebaut
    // (s. `body`) — so zieht die nach `phase = .loaded` eintreffende TMDB-Anreicherung nach.
    // `TVSeriesInfoModel` lebt nur im tvOS-Target, auf iOS existiert der Typ nicht.
    #if os(tvOS)
    @State var isShowingSeriesInfo = false
    #endif

    /// B-876 PR 6: Das Tor sitzt in der Zielansicht selbst — Top-Shelf-Link, Trend-, Weiterschauen-
    /// und Deep-Link-Routing laufen alle hier durch. Der Inhalt (samt `.task`s) entsteht erst nach der
    /// Freigabe.
    var body: some View { ParentalTargetGate(target: lockTarget) { versionedBody } }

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

    var unlockedBody: some View {
        content
            .navigationTitle(navigationTitle)
            #if os(iOS)
            .downloadPrompt(downloadPrompt)
            .seasonDownloadPrompt(seasonDownloadPrompt)
            .downloadNetworkClassUpdates(downloadController, networkClass: $downloadNetworkClass)
            #endif
            .hidesNavigationBarTitle()
            .detailNavigationBar()
            .inlineNavigationTitle()
            .background { DesignTokens.background(for: colorScheme).ignoresSafeArea() }
            // B-458: Favoriten-Stern oben rechts — bestehende Mechanik, siehe `DetailFavoriteToggle`.
            // B-533③ Task 2: entfällt auf tvOS — dort trägt der runde Merken-Button in
            // `TVSeriesDetailLayout`s Button-Reihe dieselbe Mechanik (Muster `MovieDetailScreen`,
            // Task 1), eine zweite Toolbar-Andockstelle wäre redundant.
            #if !os(tvOS)
            .toolbar {
                // Der Fassungsknopf (B-908) links vom Stern, in jedem Zustand der Seite.
                DetailVersionToolbarItem(version: versionSwitch == nil ? nil : versionPresentation, onSelect: chooseVersion)
                ToolbarItem(placement: .primaryAction) {
                    // Titel-Stern oder wörtlich der heutige Stern (B-908 P5b-3b, `SeriesTitleFavorite`).
                    // Eine feste Hülle (B-972): Wechselt der Inhalt vom einfachen Stern zum Titel-Stern, sobald die Fassungen
                    // gelesen sind, ist es für die Leiste derselbe Knopf — sonst blendet sie ihn sichtbar aus und wieder ein.
                    ZStack { favoriteStar }
                }
                .duoVisibilityPriority(.high)
            }
            #endif
            .task(id: headLoadKey) {
                let attempt = headReservation.begin(owner: ratingsOwner)
                let reveal = headReveal.begin(headLoadKey)
                await load(reveal: reveal)
                // Der Versuch ist zu Ende (erfolgreich, gescheitert oder still leer): Läuft keiner mehr, entfällt,
                // was dann fehlt — auch nach einem Abbruch. Der Kopf erscheint nur nach einem nicht abgebrochenen Lauf.
                headReservation.settle(attempt)
                if !Task.isCancelled { headReveal.finish(reveal) }
            }
            .task(id: ratingsRun) { await loadRatings(ratingsRun) }
            .detailHeadReveal($headReveal, frame: headFrame, opening: .init(ratingsRun), drawn: drawnTitle)
            // B-907 PR 5b: die einzige Schreibstelle des Serienkontexts (`SeriesSegmentContextRule`).
            .onChange(of: SeriesSegmentContextRule.imdbID(for: tmdbState, isBinding: tmdbIsBinding), initial: true) { _, imdbID in
                segmentContext.imdbID = imdbID
            }
            // B-696: Fehlende Vorschaubilder der Download-Zeilen dieser Serie nachtragen. Eigener
            // Task neben dem Laden, weil er an der Zeilenmenge hängt und nicht am Ladeversuch.
            .task(id: artworkBackfillTaskID) {
                await artworkBackfillTask()
            }
            .fullScreenCover(item: $selectedPlayback, onDismiss: playerDismissed) { selection in
                PlayerScreen(
                    item: selection.item,
                    source: source,
                    resumePolicy: selection.resumePolicy, context: overlayContext,
                    autoplayQueue: currentAutoplayQueue(),
                    titleResume: standApplies,
                    segmentContext: segmentContext,
                    onPlaybackBegan: selection.memoID.map { id in { began in playbackBegan(began, memoID: id) } },
                    versionOffer: versionOffer(for: selection.memoID == nil ? nil : selection.closeID)
                )
                .onDisappear { playerDisappeared(selection.closeID) }
            }
            // B-533③ Task 4 (Handoff 10a): Ziel-Inhalt in `seriesInfoDestination`
            // (tvOS-Extension) — LIVE aus dem aktuellen Zustand gebaut, damit die nach
            // `phase = .loaded` eintreffende TMDB-Anreicherung nachzieht.
            #if os(tvOS)
            .navigationDestination(isPresented: $isShowingSeriesInfo) { seriesInfoDestination }
            #endif
    }

    /// B-921: Der Titel bleibt als `navigationTitle` gesetzt (VoiceOver, Rücksprung-Menü per langem
    /// Druck auf Zurück), wird in der Leiste aber nie gezeichnet (`hidesNavigationBarTitle`).
    var navigationTitle: String {
        #if os(iOS)
        return headFrame.content.heroTitle
        #else
        // Lade- und geladene tvOS-Ansicht bringen ihren Titel in der Bühne mit; ein zweiter der Leiste stünde als
        // Geister-Titel auf dem dunklen Grund. Nur die Fehlerseite braucht ihn.
        if case .failed = phase { return headFrame.content.title }
        return ""
        #endif
    }

    @ViewBuilder
    var content: some View {
        switch phase {
        case .loading:
            #if os(iOS)
            loadingSeriesView
            #else
            // B-898 R6b: der Boden mit Titel und Ladeanzeige an der Bühnenposition, mit Fokusziel („Menü“ führt zurück).
            TVSeriesLoadingView(
                title: headFrame.content.heroTitle, isTitleHeld: headFrame.isHeld,
                arrangement: TVDetailStageMetrics.arrangement(presentationRaw: artworkPresentationRaw)
            )
            #endif
        case .loaded(let info):
            loadedView(info)
        case .failed(let message, let showsOfflineGuidance):
            #if os(iOS)
            if showsOfflineGuidance {
                offlineSeriesView
            } else {
                errorView(message: message)
            }
            #else
            errorView(message: message)
            #endif
        }
    }
}

// Ausgelagert aus dem Struct-Rumpf (Typlängen-Gate) — `private`-Zugriff bleibt, weil dieselbe Datei.
extension SeriesDetailScreen {
    func resetForLoad() {
        storedListDate = nil
        isOfflineHead = false
        tmdbState = nil
        tmdbIsBinding = false
        ownProgressResult = .init(rows: [], cta: nil, initialSeasonLabel: nil)
        ownProgressSnapshots = [:]
        // Die Überlagerung der alten Liste entfällt; das Fach bleibt (seine Laufnummer zählt weiter).
        standState.overlay = nil
        standState.pin = nil
        pinCapture = nil
        expandedEpisodeID = nil
        isPlotExpanded = false
        // B-628: gehört zur Serie und muss deshalb hier mit zurückgesetzt werden — sonst zeigte
        // die erste Darstellung der NEUEN Serie die Folgentexte der vorherigen (wie an
        // der M3U-Seite, dieselbe Klasse).
        episodePlots = .empty
        // B-608: Die Detailansicht wird über `navigationDestination` wiederverwendet — ohne
        // dieses Zurücksetzen bliebe die Staffel der VORHERIGEN Serie stehen, und die
        // Weiterschauen-Vorauswahl (B-495) griffe ab der zweiten Serie nie wieder.
        seasonSelection.reset()
        didApplyPreferredEpisodeFocus = false
    }

    func load(reveal: DetailHeadReveal.Run) async {
        // Ein neuer Ladelauf beginnt: Fortschritt und Übernahme eines älteren Laufs (auch eine verspätete Rückkehr aus
        // dem Player) werden ab jetzt nicht mehr übernommen; die Übernahme gilt erneut als Startstaffel (A2).
        let run = beginLoadRun()
        resetForLoad()
        // B-709: Ein bereits geholter Serienstand — inklusive Folgenliste — wird wiederverwendet.
        // Schlüssel und Katalogzahl festhalten: ein während des Laufs nachgezogener Key
        // oder eine Katalogaktualisierung darf das Ergebnis nicht unter der neuen Identität ablegen.
        let sessionKey = detailSessionKey
        let catalogGeneration = detailMetadataStore.currentCatalogGeneration(for: source.id)
        if await applyCachedSeriesStateIfAvailable(for: sessionKey, generation: catalogGeneration, run: run) {
            await finishHeldLoad(for: sessionKey, generation: catalogGeneration, reveal: reveal)
            return
        }
        do {
            let loaded = try await loading.loadSeries(seriesStreamID, source, modelContext.container)
            let info = loaded.info
            guard !Task.isCancelled else { return }
            // Fortschritt vor der interaktiven UI auflösen — sonst startet ein früher
            // Episoden-Tap ohne „Neu beginnen“, obwohl gespeicherter Resume vorliegt. Gelesen wird zuerst, übernommen
            // wird erst an der Schreibstelle des noch gültigen Laufs (`commitProgress`).
            let read = await readProgress(for: info, request: reserveProgressRequest())
            // Der Folgenstand wird **vor** der Übernahme gelesen (ES-H16): Beim ersten geladenen Bild steht die Überlagerung schon.
            await loadEpisodeStand(
                order: EpisodeStandOrder(loadRun: run, request: read.request, fromTask: false),
                episodes: episodeEntries(for: info)
            )
            guard commitProgress(read, for: info, run: run) else { return }
            // Gerätetest 2026-10-15: Ein lokal bekannter Treffer steht schon mit dem ersten sichtbaren
            // Zustand, sonst erschiene erst das Anbieterbild und würde danach ersetzt. `enrich` löst danach
            // wie bisher auf (Speichertreffer ohne Netz).
            let known = await enrichmentFlow(for: info).knownMatch()
            guard !Task.isCancelled else { return }
            tmdbState = SeriesTMDBState.adopting(known, over: tmdbState); rebindRatings()
            storedListDate = loaded.storedAt
            // Auch beim lokal bekannten Treffer (und im Kopf ohne Verbindung): gespeicherte Wertungen sofort.
            // Ein abgelöster Lauf veröffentlicht keinen Inhalt mehr.
            guard await adoptStoredRatings() else { return }
            phase = .loaded(info)
            let outcome = await enrich(info, held: nil, generation: catalogGeneration, reveal: reveal)
            storeSeriesState(
                info: info,
                tmdb: outcome.flatMap { $0.isComplete ? SeriesTMDBState.resolved(match: $0.match, rich: $0.rich) : nil },
                for: sessionKey, generation: catalogGeneration
            )
        } catch let error as SeriesLoadError {
            // Offline-Kopf (Plan 17 Punkt 3): ein lokal vertrauenswürdiger Treffer bringt seinen gespeicherten
            // Wertungsstand ohne Netz mit; fehlt oder schwächelt der Treffer, bleibt der Kopf wie bisher.
            if error.needsOfflineEpisodeGuidance { await adoptOfflineRatings() }
            guard !Task.isCancelled else { return }
            phase = .failed(
                message: error.userMessage,
                showsOfflineGuidance: error.needsOfflineEpisodeGuidance
            )
        } catch {
            guard !Task.isCancelled else { return }
            phase = .failed(
                message: String(localized: "Die Serie konnte nicht geladen werden."),
                showsOfflineGuidance: false
            )
        }
    }

    func episodeEntries(for info: XtreamSeriesInfo) -> [LoadedEpisode] { Self.episodeEntries(for: info) }

    /// Die Folgen der geladenen Liste in Anzeigereihenfolge. Läuft bei jeder Auswertung der Seite, auch mehrfach je Bild
    /// (B-1001): Beschriftungen werden deshalb je Staffel- und Folgennummer **einmal** übersetzt, nicht je Folge — bei
    /// Serien mit über tausend Folgen kostete das Übersetzen sonst den Großteil der Zeit auf dem Apple TV.
    static func episodeEntries(for info: XtreamSeriesInfo) -> [LoadedEpisode] {
        var seasonLabels: [Int: String] = [:]
        var episodeLabels: [Int: String] = [:]
        var plainEpisodeLabel: String?
        func seasonLabel(_ season: Int) -> String {
            if let label = seasonLabels[season] { return label }
            let label = String(localized: "Staffel \(season.formatted())")
            seasonLabels[season] = label
            return label
        }
        func episodeLabel(_ number: Int?) -> String {
            guard let number else {
                if let plainEpisodeLabel { return plainEpisodeLabel }
                let label = String(localized: "Folge")
                plainEpisodeLabel = label
                return label
            }
            if let label = episodeLabels[number] { return label }
            let label = String(localized: "Folge \(number.formatted())")
            episodeLabels[number] = label
            return label
        }
        return info.episodesBySeasonNumber.keys.sorted().flatMap { seasonNumber in
            (info.episodesBySeasonNumber[seasonNumber] ?? []).compactMap { episode in
                guard let id = episode.id else { return nil }
                let effectiveSeason = episode.season ?? seasonNumber
                let number = episode.episodeNum
                return LoadedEpisode(
                    providerEpisode: episode,
                    resolverEpisode: .init(
                        streamID: String(id),
                        seasonLabel: seasonLabel(effectiveSeason),
                        seasonNumber: effectiveSeason,
                        episodeLabel: episodeLabel(number),
                        episodeNumber: number
                    )
                )
            }
        }
    }

    /// Beginnt einen Ladelauf: Nummer hoch (vor dem ersten `await`), Phase „lädt“.
    func beginLoadRun() -> Int {
        loadRun += 1
        versionSwitch?.probe?.noteLoadRun() // Prüfnaht (nur Tests): ein Lauf hat begonnen, auch bei gespeichertem Serienstand
        phase = .loading
        return loadRun
    }

    enum Phase {
        case loading
        case loaded(XtreamSeriesInfo)
        case failed(message: String, showsOfflineGuidance: Bool)
    }

    struct LoadedEpisode {
        let providerEpisode: XtreamEpisode
        let resolverEpisode: SeriesEpisodeProgressResolver.Episode
    }

    struct PlaybackSelection: Identifiable {
        let item: PlayableItem
        let resumePolicy: PlaybackResumePolicy
        /// B-908 P5d-4 (N2): Woher das Ziel dieses Starts stammt (Titelstand oder eigen); geht mit dem Fehlerticket weiter.
        var targetOrigin: SeriesVersionCarry.Origin = .own
        /// Die ursprüngliche Erfassung dieses Ziels, wenn es aus einem Titelstand stammt.
        var targetCapture: PinCapture?
        /// B-908 P4e-1: Kennung des Merk-Anspruchs dieses Starts; `nil` ohne Fassungswahl.
        var memoID: UUID?
        /// B-908 P4e-2: eigene Kennung dieser Player-Präsentation, unabhängig von der Merk-Kennung.
        let closeID = UUID()

        var id: String { item.id }
    }

    static let sharedLoader = SeriesEpisodeLoader(
        transport: .live, store: SourceCredentialStore.live()
    )

    /// Der Ladeablauf dieses Besuchs. `seriesTitle` ist bewusst der ROHE Katalogname, aus dem die Kachel ihre
    /// Identität bildet (B-753 ②); der Panel-Name daneben ist nur der Hauptschlüssel der Ablage. Die
    /// Anbieter-Kennung ist die des Panels, sonst die der Kachel; das Gedächtnis zurückgewiesener Kennungen
    /// teilt sich die Seite mit den Kacheln.
    /// `info == nil`: der Offline-Kopf ohne Folgenliste — nur die Katalogidentität, ohne Zusätze des Panels.
    func enrichmentFlow(for info: XtreamSeriesInfo?) -> SeriesEnrichmentFlow {
        SeriesEnrichmentFlow(
            store: TMDBTitleStore.make(modelContainer: modelContext.container),
            makeAccess: makeTMDBAccess,
            rejectionMemo: artworkLoaderProvider.loader,
            catalogTitle: seriesTitle,
            detailTitle: info?.info?.name,
            detailYear: info?.info?.releaseYear,
            providerTMDBID: info?.info?.tmdbID ?? listTMDBID,
            sourceID: source.id,
            contentLanguage: contentLanguage
        )
    }

    /// Die Basis kam aus der Sitzung. Ein vollständiger TMDB-Stand kam mit (dann entfällt jede Anfrage); fehlte er
    /// (unvollständig beim ersten Besuch), wird jetzt aufgelöst und bei Erfolg abgelegt.
    func finishHeldLoad(for key: DetailSessionKey, generation: Int, reveal: DetailHeadReveal.Run) async {
        guard case .loaded(let info) = phase else { return }
        // Der Treffer ist da: Der gespeicherte Wertungsstand steht ohne Netz sofort.
        await adoptStoredRatings()
        let held = tmdbState
        let outcome = await enrich(info, held: held, generation: generation, reveal: reveal)
        if held == nil, let outcome, outcome.isComplete {
            storeSeriesState(
                info: info, tmdb: SeriesTMDBState.resolved(match: outcome.match, rich: outcome.rich),
                for: key, generation: generation
            )
        }
    }

    /// Treffer und reiche Angaben — gehalten (Sitzung) oder frisch — über `SeriesEnrichmentFlow`. Ein bestätigter
    /// Fehltreffer leert den Stand (eine verworfene Nummer erscheint nie wieder).
    /// - Returns: `nil` bei Abbruch; sonst das Ergebnis des Laufs.
    @discardableResult
    func enrich(
        _ info: XtreamSeriesInfo, held: SeriesTMDBState?, generation: Int, reveal: DetailHeadReveal.Run
    ) async -> SeriesEnrichmentFlow.Outcome? {
        guard let outcome = try? await enrichmentFlow(for: info).run(held: held) else { return nil }
        guard !Task.isCancelled else { return nil }
        tmdbState = SeriesTMDBState.resolved(match: outcome.match, rich: outcome.rich)
        rebindRatings()
        tmdbIsBinding = true
        headReveal.finish(reveal) // Der Treffer ist endgültig; der Kopf wartet nicht auf den Rückweg zur Kachel.
        // B-756: wie beim Film — die Kachel im Raster soll den frischen Treffer sofort sehen. **Nur aus dem
        // Bestand**: kein Kartenabruf aus dem Detailbesuch. `listTMDBID` ist die Kennung der Kachel
        // selbst, die des Panels kann abweichen — beide Kennungen des Anbieters (Invariante I1).
        artworkLoaderProvider.sharedArtworkStore.noteDetailTitle(seriesDisplay.heroTitle, showing: tmdbState, for: CatalogEntryKey(
            sourceID: source.id, kind: .series, entryID: seriesStreamID, catalogTitle: seriesTitle
        ), generation: generation)
        await artworkLoaderProvider.sharedArtworkStore
            .reloadFromEnrichment(
                title: seriesTitle, mediaType: .tv, listTMDBID: listTMDBID,
                detailTMDBID: info.info?.tmdbID
            )
        return outcome
    }

    /// **Alle sichtbaren Werte in einem Zug** (`SeriesDetailDisplay`) — iOS, tvOS und die Info-Seite lesen
    /// dieselbe Auswertung.
    var seriesDisplay: SeriesDetailDisplay {
        let info: XtreamSeriesInfo?
        if case .loaded(let loaded) = phase { info = loaded } else { info = nil }
        return SeriesDetailDisplay.xtream(
            seriesTitle: seriesTitle, logoURL: seriesLogoURL, info: info,
            tmdb: currentTMDB, contentLanguage: contentLanguage
        )
    }
}
