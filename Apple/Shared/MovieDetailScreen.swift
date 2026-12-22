import SwiftUI
import SwiftData
import IPTVDesignSystem
import IPTVMetadata
import IPTVModels
import IPTVSync
import IPTVDownloads

/// Detail-Ansicht eines Films (CINÉ-Screen 3f, B-468): immersiver Hero aus Backdrop, Titel,
/// Meta-Chips und prominentem Abspielen-Button, danach Plot, Besetzung und Regie/Crew. Basis
/// (Poster/Plot/Jahr/Genre/Bewertung) kommt cache-first wie gehabt; Cast/Crew/Laufzeit/FSK kommen aus
/// TMDB (`TMDBEnrichment.detail`, B-902 PR 5a). **Jeder sichtbare Wert stammt aus EINER Auswertung**
/// von `MetadataPriority.fields`: Anbieterbasis und TMDB-Treffer bleiben getrennt, den Vorrang
/// entscheidet die Güte der Zuordnung. Der TMDB-Titel ist nur Anzeige — nie Schlüssel.
/// **Metadaten-Fehler blockieren das Abspielen nie.** Der CTA bleibt bis der lokale
/// Fortschritt aufgelöst ist kurz inaktiv, damit „Neu beginnen“ nicht verloren geht.
struct MovieDetailScreen: View {
    let item: PlayableItem
    /// Anbieter-/Playlist-Bild. Ohne Szenenbild füllt es die Hero-Fläche (B-809); mit Backdrop
    /// bleibt es nur Fallback für Player-Overlay und Downloads.
    let fallbackLogoURL: String?
    let source: SourceSnapshot
    /// TMDB-Kennung **des Anbieters** für die Katalogzeile, von der dieser Besuch ausging
    /// (Detail-Rückweg). `nil` ohne Kachel.
    var listTMDBID: Int?
    /// Zugangsfabrik der TMDB-Abrufe — im Betrieb der gemeinsame Zugang der App; eine Naht für gehostete
    /// Tests (Transportzähler: hinter dem Jugendschutz-Tor darf nie ein Abruf entstehen).
    var makeTMDBAccess: @Sendable () -> TMDBAccess? = TMDBAccessFactory.makeAccess
    /// Die Fassungswahl (B-908 P4a-2, Plan §24.3). `nil` (Vorgabe) heißt: die Seite wie in der Basis, ohne Leser und
    /// ohne Knopf. Mit Wert liest die Seite das Deck ihres eigenen Ziels (`item`) und bietet den Seitenwechsel an;
    /// `item` bleibt dabei die einzige Konstante, auf der jede Aktion der Seite handelt.
    var versionSwitch: DetailVersionSwitch?
    /// Die Naht der Fortschrittslesung (B-908 P4d-1): Vorgabe der heutige Abruf; Tests tauschen ihn.
    var loading: MovieDetailLoading = .live

    // Nicht `private`: `MovieDetailScreen+Enrichment.swift` liest den Kontext mit (B-756).
    @Environment(\.modelContext) var modelContext
    /// B-709: Sitzungsspeicher — ein zweiter Besuch desselben Films spart den Panel-Aufruf.
    /// Nicht `private`: `DetailScreenSessionCache.swift` liest ihn (SE-0169).
    @Environment(ArtworkLoaderProvider.self) var artworkLoaderProvider
    @Environment(DetailMetadataStore.self) var detailMetadataStore
    @Environment(\.colorScheme) var colorScheme
    @Environment(\.dynamicTypeSize) var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) var reduceMotion
    @Environment(\.downloadUIController) var downloadController
    /// Stempel des Deck-Laufs (Sperr- und Katalogzähler); nur die Fassungswahl liest ihn (`MovieDetailScreen+Versions`).
    @Environment(ParentalControlModel.self) var parentalControl
    /// Das Fach für das Deck der Fassungen (S1); bleibt ohne `versionSwitch` leer und ungelesen.
    @State var versionDeck = TitleDeckSlot()
    /// Das Fach für den Titelstand (B-908 P4b, Schreibstelle S-D); bleibt ohne `versionSwitch` leer und ungelesen.
    @State var titleStand = TitleStandSlot()
    #if DEBUG
    /// Beobachtet den Debug-Öffner des Lese-Tors, damit sein Schließen die Seite sofort neu zeichnet (B5).
    @AppStorage(TitleGroupingReadGate.debugKey) var observedDebugGate: Bool?
    #endif
    @Query var downloadRows: [OfflineDownload]
    @State var downloadPrompt = DownloadPromptState()
    @State var downloadNetworkClass: DownloadNetworkClass?
    @State var phase: Phase = .loading
    /// Der TMDB-Treffer samt Güte und die reichen Angaben — unverschmolzen neben der Anbieterbasis
    /// (`phase`); die Anzeige wertet beides in `movieFields` aus.
    @State var tmdbState: MovieTMDBState?
    /// Die lokale Lesung der gespeicherten Zeile und des Anbieter-Querbilds: Solange sie läuft, bleibt der
    /// Hero neutral (`KnownBackdropState`).
    @State var knownBackdrop = KnownBackdropState.unread
    /// Player-Ziel samt Startwahl als EIN Wert (s. `PlayerPresentation`).
    /// Nicht `private`: `MovieDetailScreen+OtherVersion.swift` schließt den Player aus der Fehleransicht (B-908 P4e-2).
    @State var playerPresentation: PlayerPresentation?
    /// B-908 P4e-2: Ticket und Dialog von „Andere Fassung wählen“ (Fehleransicht des Players).
    @State var otherVersion = OtherVersionState()
    @Environment(\.scenePhase) var scenePhase
    /// Eigener Fortschritt des Films. **Einzige Schreibstelle:** `commitProgress` (`MovieDetailScreen+Progress.swift`).
    @State var resumeSnapshot: WatchProgressSnapshot?
    /// Wird erst nach dem ersten Fortschrittsabruf `true`; Metadaten laden parallel danach. Schreiber: `commitProgress`
    /// (setzt `true`) und der Beginn eines Ladelaufs (setzt `false`, zusammen mit der Reservierung seiner Anforderung).
    @State var hasResolvedProgress = false
    /// Die jüngste reservierte Fortschrittsanforderung (B-937): nur ihre Lesung darf schreiben.
    @State var progressRequest = 0
    /// Läuft gerade ein Tipp-Start, der den Fortschritt nachholt? Schutz gegen Doppeltipp (`primaryTapped`, B-908 P4d-1).
    @State var isResolvingPrimaryTap = false
    @State var isPlotExpanded = false
    @State var loadAttempt = 0
    /// B-629: Eine offene Detailseite muss den TMDB-Schlüssel ebenso beobachten wie die Startseite —
    /// sonst bliebe sie leer, wenn er erst nach dem Öffnen ankommt (B-902 PR 5a).
    @AppStorage(TMDBKeyConfiguration.keyGenerationKey) var tmdbKeyGeneration = 0
    /// Reserviert der Kopf noch leere Zeilen? Endet der Ladelauf ohne Angaben, entfallen sie einmalig.
    /// Nicht `private`: `MovieDetailScreen+TV.swift` liest die Reservierung mit (SE-0169).
    @State var headReservation = DetailHeadReservation()
    /// Der Kopf erscheint einmal vollständig, danach füllt sich nur Leeres (B-972).
    @State var headReveal = DetailHeadReveal()
    /// Der zuletzt gezeichnete Titel, für laufende Aufträge (`DetailDrawnTitle`).
    @State var drawnTitle = DetailDrawnTitle()
    /// Fremdwertungen über MDBList (B-909 PR 3): Gegenstand und Wertungen mit Besitzer; der Dienst ist die eine
    /// Instanz der App (`AppBootstrapView`). iPhone, iPad und Apple TV zeigen sie.
    @State var ratingsState = DetailRatingsState.empty
    @Environment(\.mdblistService) var mdblistService
    /// Ein neuer oder entfernter MDBList-Schlüssel startet den Wertungslauf neu — nicht den Hauptlauf.
    @AppStorage(MDBListKeyConfiguration.keyGenerationKey) var mdblistKeyGeneration = 0
    /// B-882: Rohwert der Darstellung „Plakat"/„Szenenbild" (gerätelokal).
    @AppStorage(ArtworkPresentation.detailKey) var artworkPresentationRaw = ""
    /// B-898 R3b: Fensterform und Angebot von „Automatisch“, einmal je Fenster in `AppRootView` gemessen.
    @Environment(\.artworkContext) var artworkContext
    #if os(tvOS)
    /// Apple TV (B-898 R6a): „Details“ öffnet das Info-Blatt (`TVSeriesInfoScreen`).
    @State var isShowingFilmInfo = false
    #endif

    enum Phase {
        case loading
        case loaded(ItemMetadata)
        case failed(message: String, showsOfflineGuidance: Bool)
    }

    /// Geteilte, langlebige Basis-Provider-Instanz — analog zu `SeriesDetailScreen.sharedLoader`.
    /// Die TMDB-Anreicherung (`MovieEnrichmentFlow`) braucht den `TMDBTitleStore` des
    /// aktuellen `ModelContainer` und wird deshalb pro `load()` frisch gebaut (siehe unten).
    /// Seit B-840 auch von der Startseiten-Bühne genutzt (`loadHeroProviderMeta`) — dieselbe
    /// Instanz, damit Bühne und Detailseite sich Speicher und Drossel teilen.
    static let sharedBaseProvider = XtreamVODMetadataProvider(
        transport: .live, store: SourceCredentialStore.live()
    )

    /// B-822 PR 4: Drosselzustand (Single-Flight, Deckel 2 je Quelle, Fehler-Pause) muss
    /// Detailseiten überleben und liegt deshalb wie die Basis-Instanz app-weit.
    static let sharedProviderDetailThrottle = ProviderDetailThrottle()

    /// B-876 PR 6: Tor in der Zielansicht (siehe `SeriesDetailScreen.body`).
    var body: some View {
        ParentalTargetGate(target: .channel(
            LockedChannelKey(sourceID: source.id, kind: item.kind, streamID: item.streamID)
        )) { versionedBody }
    }

    /// Ohne Fassungswahl wörtlich `unlockedBody`; mit ihr zusätzlich der Lauf, der das Deck liest. Die Wahl ist je
    /// Seite konstant (die Hülle friert sie ein), die Verzweigung wechselt also nie.
    @ViewBuilder
    private var versionedBody: some View {
        if versionSwitch != nil {
            unlockedBody
                .restartingTask(id: deckTaskKey) { await loadDeck() }
                .restartingTask(id: standTaskKey) { await loadTitleStand(readsNow: playerPresentation == nil) }
                .modifier(otherVersionDialog)
                .onChange(of: autostartTrigger, initial: true) { _, ready in if ready { startAutostart() } }
                .onChange(of: scenePhase) { _, phase in if phase != .active { dropAutostart() } }
        } else {
            unlockedBody
        }
    }

    var unlockedBody: some View {
        content
            .navigationTitle(navigationTitle)
            .hidesNavigationBarTitle()
            .detailNavigationBar()
            .inlineNavigationTitle()
            // Die Leiste (transparent, Vordergrundfarbe nach Grund) setzt der Kopf selbst am `ScrollView`
            // (`detailStageBars`, B-898 R5a) und meldet den Zustand an diese Seite; der Film-Kopf steht immer, auch beim Laden und im Fehlerfall.
            // CINÉ-Redesign (B-460 Phase 6): warme Neutrale statt kaltem System-Weiß/-Schwarz
            // unter dem Backdrop — `ignoresSafeArea()`, damit sie wie der Backdrop randlos läuft.
            .background { DesignTokens.background(for: colorScheme).ignoresSafeArea() }
            // B-458: Favoriten-Stern oben rechts — bestehende Mechanik, siehe `DetailFavoriteToggle`.
            // B-533③ Task 1: entfällt auf tvOS — dort trägt der runde Merken-Button in
            // `TVMovieDetailLayout`s Button-Reihe dieselbe Mechanik (`DetailFavoriteToggle
            // .Style.tvRoundButton`), eine zweite Toolbar-Andockstelle wäre redundant.
            #if !os(tvOS)
            .toolbar {
                // Der Fassungsknopf steht ganz links (B-972, Entscheid 2026-12-19): Er kommt erst mit den gelesenen Fassungen,
                // und Download und Stern bleiben dabei stehen. Ohne Wahl steht hier nichts.
                DetailVersionToolbarItem(version: versionSwitch == nil ? nil : versionPresentation, onSelect: chooseVersion)
                // **B-648 (Nutzerentscheid 2026-08-05): Merken und Herunterladen stehen
                // nebeneinander.** Beide sind Aufbewahren-Aktionen zum selben Titel; getrennte
                // Plätze — Stern oben, Download unten in der Bühne — ließen sie wie Verschiedenes
                // aussehen.
                //
                // **Der bewusst getragene Preis:** In der Leiste bleibt nur das Symbol. Zustand
                // und Fortschritt, die der Knopf in der Bühne als Text trug („Wird geladen",
                // „Verfügbar offline"), sind hier nicht mehr sichtbar — die Downloads-Seite bleibt
                // der Ort, an dem der Fortschritt steht. Für VoiceOver ändert sich nichts: Der
                // Knopf spricht Zustand, Grund und Fortschritt unverändert vollständig.
                //
                // Der Umzug löst zugleich die Enge, die den Knopf ursprünglich unter den CTA
                // zwang: In der Leiste bricht bei großen Schriftgrößen nichts um.
                // B-815 P1: Bei schmaler vertikaler Leiste (Duo-Bars) bleibt Favorit länger sichtbar;
                // Download darf zuerst in den Overflow.
                #if os(iOS)
                ToolbarItem(placement: .primaryAction) {
                    DownloadActionButton(
                        snapshot: downloadSnapshot,
                        networkClass: downloadNetworkClass,
                        style: .toolbarIcon,
                        action: handleDownloadAction
                    )
                }
                .duoVisibilityPriority(.low)
                #endif
                ToolbarItem(placement: .primaryAction) {
                    // Eine feste Hülle (B-972): Wechselt der Inhalt vom einfachen Stern zum Titel-Stern, sobald die Fassungen
                    // gelesen sind, ist es für die Leiste derselbe Knopf — sonst blendet sie ihn sichtbar aus und wieder ein.
                    ZStack { favoriteStar }
                }
                .duoVisibilityPriority(.high)
            }
            #endif
            .task(id: headLoadKey) {
                defer { probe?.ackLoadRun() }
                let attempt = headReservation.begin(owner: item.id)
                let run = headReveal.begin(headLoadKey)
                await load(run: run)
                // Der Versuch ist zu Ende (erfolgreich, gescheitert oder still leer): Läuft keiner mehr, entfällt,
                // was dann fehlt — auch nach einem Abbruch. Der Kopf erscheint nur nach einem nicht abgebrochenen Lauf.
                headReservation.settle(attempt)
                if !Task.isCancelled { headReveal.finish(run) }
            }
            .task(id: ratingsRun) { await loadRatings(ratingsRun) }
            .detailHeadReveal($headReveal, frame: headFrame, opening: .init(ratingsRun), drawn: drawnTitle)
            .fullScreenCover(item: $playerPresentation, onDismiss: playerDismissed) { presentation in
                PlayerScreen(
                    item: presentation.item,
                    source: source,
                    resumePolicy: presentation.resumePolicy, context: overlayContext,
                    titleResume: presentation.titleResume,
                    onPlaybackBegan: presentation.memoID.map { id in { began in playbackBegan(began, memoID: id) } },
                    versionOffer: versionOffer(for: presentation.memoID == nil ? nil : presentation.closeID)
                )
                .onDisappear { playerDisappeared(presentation.closeID) }
            }
            .downloadPrompt(downloadPrompt)
            .downloadNetworkClassUpdates(downloadController, networkClass: $downloadNetworkClass)
            // Apple TV (B-898 R6a): Info-Blatt hinter „Details“ — innerhalb des Jugendschutz-Tors, gebaut
            // aus dem aktuellen Zustand (eine nachträglich eintreffende Anreicherung zieht nach).
            #if os(tvOS)
            .navigationDestination(isPresented: $isShowingFilmInfo) { filmInfoDestination }
            #endif
            #if os(iOS)
            // B-653: Kommt das Netz zurück, während der Online-Teil
            // dieser Seite noch fehlt, holt sie ihn selbst. Ohne das verschwand mit dem Netzwechsel
            // der Hinweis UND der Knopf, der ihn hätte auflösen können — die Seite blieb still
            // unvollständig.
            //
            // Bewusst ein AUSLÖSER und kein gemerkter Zustand: Er liest den Wechsel, schreibt aber
            // nichts, das eine Seite oder einen Titel überleben könnte. Genau daran ist die
            // vorherige Fassung gescheitert. Eine Schleife ist ausgeschlossen — der Netzzustand
            // wechselt durch das Nachladen nicht.
            .onChange(of: downloadNetworkClass) { previous, current in
                guard previous == .offline, let current, current != .offline else { return }
                guard !hasOnlineEnrichment else { return }
                loadAttempt += 1
            }
            #endif
    }

}

// B-533③ Task 1: `content`/Layout-Ableitung in eigener Extension (`type_body_length`-Budget).
// B-533④ Task 2: nicht mehr `private` — `metadata` braucht `MovieDetailScreen+PlayerOverlay.swift`
// (eigene Datei, gleiches Budget-Muster; SE-0169 gilt sonst nur dateiweit).
extension MovieDetailScreen {
    // MARK: - Layout/Titel

    /// Der Titel des Kopfes, auch solange er noch gehalten ist. **Nur Anzeige:** Wiedergabe, Downloads, Favoriten und
    /// Fortschritt behalten `item`. B-921: Der Titel bleibt als `navigationTitle` gesetzt (VoiceOver, Rücksprung-Menü per langem
    /// Druck auf Zurück), wird in der Leiste aber nie gezeichnet (`hidesNavigationBarTitle`).
    var navigationTitle: String {
        #if os(iOS)
        headFrame.content.heroTitle
        #else
        ""
        #endif
    }

    var metadata: ItemMetadata? {
        if case .loaded(let value) = phase { return value }
        return nil
    }

    var content: some View {
        platformContent
    }

    @ViewBuilder
    private var platformContent: some View {
        // Eine Auswertung für alle sichtbaren Werte (iOS und tvOS gleich).
        let frame = headFrame
        #if os(tvOS)
        // B-898 R6a: bildschirmfüllende Bühne der Leinwand-Sprache (`TVDetailStageView`). Reine Werte-/
        // Closure-Übergabe (Muster `TVHomeHeroStage`): sämtliche Lade-/Fortschritts-Logik bleibt hier
        // im Screen, `TVMovieDetailLayout` ist eine reine Anzeige-Schicht.
        TVMovieDetailLayout(
            // Derselbe bereinigte Titel wie im iOS-Kopf (`DetailHeroTitle.display`): ohne
            // Sprachpräfix wie „DE - “, Qualitäts- und Herkunftsmarken (B-841).
            title: frame.content.heroTitle,
            isTitleHeld: frame.isHeld,
            sceneURL: frame.images.sceneURL,
            posterURL: frame.images.posterURL,
            meta: frame.content.meta,
            ratings: frame.content.ratings,
            plot: frame.content.plot,
            cast: frame.content.cast,
            director: frame.content.director,
            writers: frame.content.writers,
            resumeSnapshot: shownResume,
            requiresStartChoice: requiresStartChoice,
            isStartReady: playButtonEnabled,
            favoriteStreamID: item.streamID,
            favoriteSourceID: source.id,
            favoriteKind: item.kind,
            arrangement: TVDetailStageMetrics.arrangement(presentationRaw: artworkPresentationRaw),
            reservation: reservation(for: frame),
            showsNotice: tvShowsNotice,
            onRestart: restartTapped,
            onPrimaryTap: primaryTapped,
            onDetails: { isShowingFilmInfo = true },
            onImageUnavailable: { artworkLoaderProvider.sharedArtworkStore.markPosterUnavailable($0, kind: $1) },
            // Fassungswahl (B-908 P4d-2): Darstellung und Auswahl der Seite; ohne Hülle mit Wahl `nil` und kein Knopf.
            version: versionSwitch == nil ? nil : versionPresentation,
            onSelectVersion: chooseVersion,
            titleFavorite: tvTitleFavorite,
            stateNotice: { stateNotice }
        )
        #else
        GeometryReader { proxy in
            let metrics = DetailStageMetrics.forDetail(
                style: ArtworkPresentation.style(raw: artworkPresentationRaw, context: artworkContext), proxy: proxy, dynamicTypeSize: dynamicTypeSize,
                content: frame.content, reservation: reservation(for: frame)
            )
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    movieHead(frame, metrics: metrics)
                        .detailScrollHint(metrics, hasContentBelow: frame.isHeld || frame.content.hasDetailsBelow)
                    VStack(alignment: .leading, spacing: Spacing.s16) {
                        if frame.isHeld {
                            DetailLoadingIndicator()
                        } else {
                            stateNotice
                        }
                        // Die Beschreibung steht immer unter dem Kopf, auch zweigeteilt (Nutzerentscheid 2026-11-23).
                        DetailPlotText(plot: frame.content.plot, metrics: metrics, isExpanded: isPlotExpanded, onExpand: expandPlot)
                        DetailCastRail(cast: frame.content.cast, metrics: metrics)
                        CrewLine(director: frame.content.director, writers: frame.content.writers)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.leading, metrics.contentLeading)
                    .padding(.trailing, metrics.contentTrailing)
                    .detailFirstSection(metrics)
                    .padding(.bottom, Spacing.s32)
                }
            }
            .ignoresSafeArea(edges: .top)
            .detailStageBars(metrics)
        }
        #endif
    }
}

#if !os(tvOS)
extension MovieDetailScreen {
    /// **Der Detailkopf des Films** (B-898 R5a): `DetailStageView` mit dem, was der Kopf jetzt zeigt (`headFrame`, B-972).
    /// Der Abspielen-Knopf bleibt gedeckt-inaktiv, bis der Fortschritt aufgelöst ist; er wartet nicht auf den Text.
    fileprivate func movieHead(_ frame: DetailHeadReveal.Frame, metrics: DetailStageMetrics) -> some View {
        let store = artworkLoaderProvider.sharedArtworkStore
        return DetailStageView(
            metrics: metrics,
            kind: .film,
            title: frame.content.heroTitle,
            isTitleHeld: frame.isHeld,
            meta: frame.content.meta,
            ratings: frame.content.ratings,
            sceneURL: frame.images.sceneURL,
            posterURL: frame.images.posterURL,
            onImageUnavailable: { store.markPosterUnavailable($0, kind: $1) },
            warmsCounterpart: ArtworkPresentation.choice(raw: artworkPresentationRaw, context: artworkContext) == .automatic,
            actions: {
                playButton(metrics: metrics)
            }
        )
    }

    /// „Abspielen“ — unverändert und allein in der Knopfreihe; der Fassungsknopf steht in der Werkzeugleiste.
    fileprivate func playButton(metrics: DetailStageMetrics) -> some View {
        probe?.observePage(tap: primaryTapped, restart: restartTapped, dismissed: refreshProgress, reload: { loadAttempt += 1 })
        probe?.observeStart(
            DetailVersionProbe.Start(
                label: movieCallToActionLabel, accessibilityLabel: movieCallToActionAccessibilityLabel,
                enabled: playButtonEnabled, requiresChoice: requiresStartChoice, remaining: remainingSeconds
            ),
            play: { showPlayer(resumePolicy: $0, offer: nil) },
            openChoice: {
                let offer = startOffer // der Stand von jetzt, beim Öffnen des Dialogs
                return { showPlayer(resumePolicy: $0, offer: offer) }
            }
        )
        return DetailPlayButton(
            title: movieCallToActionLabel,
            accessibilityLabel: movieCallToActionAccessibilityLabel,
            hint: "Startet die Wiedergabe",
            disabledHint: "Wiedergabe wird vorbereitet",
            isEnabled: playButtonEnabled,
            requiresStartChoice: requiresStartChoice,
            controls: metrics.controls,
            onPlay: { showPlayer(resumePolicy: $0, offer: nil) },
            offerNow: { startOffer },
            onPlayOffered: { showPlayer(resumePolicy: $0, offer: $1) }
        )
    }
}
#endif

private extension MovieDetailScreen {
    // MARK: - Laden

    private func load(run: DetailHeadReveal.Run) async {
        // B-937: Die Anforderung des Ladelaufs wird als Erstes reserviert (synchron, vor dem ersten `await`), zusammen mit
        // dem Zurücksetzen: Ein abgebrochener Lauf kann so nie eine jüngere Nummer halten als sein Ersatz.
        let request = reserveProgressRequest()
        hasResolvedProgress = false
        phase = .loading
        // Derselbe Titel behält Treffer und reiche Angaben bis zur neuen Lesung (kein Flackern); ein
        // anderer beginnt leer. Ein Treffer in der falschen Sprache ignoriert die Auswertung selbst.
        if knownBackdrop.owner != item.id {
            tmdbState = nil
        }
        // Derselbe Titel behält einen bekannten Stand bis zur neuen Lesung (kein Flackern).
        knownBackdrop = knownBackdrop.beginningLoad(for: item.id)
        isPlotExpanded = false
        let flow = makeMovieFlow()
        // Vor dem Fortschritt und dem Panel-Aufruf: Beide können dauern, das Bild soll nicht warten.
        await loadKnownBackdrop(using: flow)
        await adoptStoredRatings()
        let progress = await readProgress(request: request)
        commitProgress(progress)   // verwirft die Lesung eines abgebrochenen oder überholten Laufs
        guard !Task.isCancelled else { return }
        // B-421: M3U-Filme haben keine Server-Metadatenquelle (`vodInfo` ist Xtream) — die Basis kommt aus
        // der Playlist (`PlaylistMovieMetadataProvider`), TMDB liefert die Zuordnung. Metadaten bleiben
        // Komfort und blockieren den CTA nicht; nur der Fortschrittsabruf oben entscheidet über Resume
        // vs. Neustart.
        // B-709: Gehaltener Stand statt erneutem Anbieter-Aufruf. Schlüssel und
        // Katalogzahl festhalten — ändern sie sich während des Laufs, nicht ablegen.
        let sessionKey = detailSessionKey
        let catalogGeneration = detailMetadataStore.currentCatalogGeneration(for: source.id)
        do {
            let outcome = try await flow.run(held: heldMovieState(for: sessionKey), onBase: { base, known in
                // Ein abgelöster Lauf schreibt weder Basis noch Zuordnung noch Wertungsnachweis.
                guard !Task.isCancelled else { return }
                phase = .loaded(base)
                tmdbState = MovieTMDBState.adopting(known, over: tmdbState)
                // Auch die Panel-Zuordnung ersetzt den Wertungsnachweis im selben Schritt.
                rebindRatings()
            })
            guard !Task.isCancelled else { return }
            tmdbState = MovieTMDBState.resolved(match: outcome.match, rich: outcome.rich)
            rebindRatings()
            headReveal.finish(run) // Der Treffer ist endgültig; der Kopf wartet nicht auf den Rückweg zur Kachel.
            await refreshTile(providerTMDBID: outcome.metadata.tmdbID, generation: catalogGeneration)
            storeMovieStateIfComplete(outcome, for: sessionKey, generation: catalogGeneration)
        } catch let error as MetadataError {
            guard !Task.isCancelled else { return }
            phase = .failed(
                message: error.userMessage,
                showsOfflineGuidance: error.needsOfflineMetadataGuidance
            )
        } catch {
            guard !Task.isCancelled else { return }
            // Kein roher Fehler in der Anzeige (ADR 0002) — generische Meldung.
            phase = .failed(
                message: String(localized: "Die Filminformationen konnten nicht geladen werden."),
                showsOfflineGuidance: false
            )
        }
    }
}

// B-586: nicht `private` — `SeriesCTALabel.swift` braucht `requiresStartChoice` (SE-0169).
extension MovieDetailScreen {
    /// - Parameter offer: der Stand, den der Dialog beim Öffnen anbot; `nil` ohne Dialog (Start mit dem Stand von jetzt).
    func showPlayer(resumePolicy: PlaybackResumePolicy, offer: DetailStartOffer?) {
        // B-908 P4b (T4): Die Prüfung sitzt hier, an der Präsentationsstelle. Die Antwort eines
        // ersetzten Besuchs öffnet keinen Player. Ein entwerteter oder anderer Standlauf (Sperr-, Katalog- oder
        // Tor-Wechsel bei offenem Dialog, auch nach einem inzwischen abgeschlossenen neuen Lauf) lässt den Player
        // beim eigenen Stand: Ziel bleibt `item`, Fortsetzen ohne Titelstand.
        guard versionSwitch?.isCurrentVisit() ?? true else { return }
        dropAutostart() // A7: Jeder Start verbraucht den offenen Auftrag.
        let current = startOffer
        if let offer, offer.visit != current?.visit { return }
        let offerHolds = offer == nil || offer == current
        var presentation = PlayerPresentation(
            item: playbackItem, resumePolicy: resumePolicy,
            titleResume: offerHolds && standApplies && titleStand.reading(now: deckStamp) != nil
        )
        if let probe, probe.recordsOnly {
            probe.noteOpened(item: presentation.item, policy: resumePolicy, titleResume: presentation.titleResume)
            let start = presentation.item
            probe.began = makeMemoClaim(startItemID: start.id).map { id in { began in playbackBegan(began ?? start, memoID: id) } }
            probe.otherVersion.recordedPresentation = presentation.closeID
            return
        }
        presentation.memoID = makeMemoClaim(startItemID: presentation.item.id)
        playerPresentation = presentation
    }

    /// **Aktivierungsregel und Schlüssel des Titelstands** (B-908 P4b, T3) — hier, neben dem privaten Zustand, den
    /// sie liest. Der Titelstand gilt nur auf der Seite mit arbeitender Fassungswahl **und** offenem Lese-Tor von
    /// jetzt; sonst hängen Knopf, Dialog und Restzeit wörtlich am eigenen Fortschritt (`resumeSnapshot`).
    var standApplies: Bool { versionSwitch != nil && versionGateOpen }

    /// Der Stand von jetzt, den ein Dialog beim Öffnen festhält; ohne arbeitende Fassungswahl `nil`.
    var startOffer: DetailStartOffer? {
        versionSwitch.map { DetailStartOffer(visit: $0.visit, stamp: deckStamp, standRun: titleStand.run) }
    }

    /// Die Anzeige und der Player-Start gelten erst nach dem erledigten Standlauf (nur wenn er gilt).
    var playButtonEnabled: Bool { hasResolvedProgress && (!standApplies || titleStand.isSettled(now: deckStamp)) }

    /// Ein anderer Wert startet einen neuen Lauf; bei offenem Player läuft keiner, beim Schließen beginnt ein neuer.
    fileprivate var standTaskKey: DetailStandTaskKey {
        DetailStandTaskKey(stamp: deckStamp, gateOpen: versionGateOpen, playerClosed: playerPresentation == nil)
    }
}
