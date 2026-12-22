import SwiftUI
import SwiftData
import IPTVModels
import IPTVDesignSystem
import IPTVMetadata
import IPTVSync

/// Echter Home-Tab (Design-Finish, Task 5): Hero + „Weiterschauen"/„Favoriten"-Rails, profil-
/// gescoped über die sichtbaren Quellen. Produktiver Start-Tab der Tab-Shell
/// (`AppRootView.homeStack`).
struct HomeScreen: View {
    // B-440 „Quelle = Space": die App zeigt IMMER nur die eine aktive Quelle (kein Vermischen).
    // Der TabView hält seine Screens am Leben — ein Quellwechsel in den Einstellungen (während
    // Home sichtbar bleibt) braucht den erzwungenen Neuaufbau über `.id(active)`, weil SwiftData
    // einen bereits gesetzten `@Query`-Filter nicht aus einem geänderten init-Parameter neu
    // ableitet. Die aktive Quelle wird aus der geräte-lokalen Wahl + der Quellen-Liste aufgelöst
    // (gespeicherte gültig → bleibt, sonst älteste, sonst nil → Leerzustand).
    @AppStorage("activeSourceID") private var activeSourceIDRaw: String = ""
    @Query(sort: [SortDescriptor(\Source.createdAt)]) private var allSources: [Source]
    @Environment(SourceSwitchCoordinator.self) private var sourceSwitchCoordinator
    let sceneID: UUID

    var body: some View {
        let committed = UUID(uuidString: activeSourceIDRaw)
        let active = sourceSwitchCoordinator.effectiveSourceID(committedSourceID: committed)
        // Innere Identität: erzwingt einen frischen `@Query`-Filter für die neue Quelle.
        // Die äußere `.id(homeRevealGeneration)` an der `NavigationStack` räumt nur den
        // gepushten Stack ab und ersetzt das nicht.
        HomeContent(activeSourceID: active, sceneID: sceneID)
            .id(HomePreparationID(
                sourceID: active,
                preparationGeneration: sourceSwitchCoordinator.preparationGeneration
            ))
    }

    private struct HomePreparationID: Hashable {
        let sourceID: UUID?
        let preparationGeneration: Int
    }
}

/// T-007: Screen/Zustand + Body hier, Weiterschauen-/Favoriten-Join, Hero-/Rails-Berechnung,
/// Artwork-Laden und Selektion-/Routing-Helfer in `HomeScreen+ContinueWatching.swift` (reine
/// strukturelle Aufteilung, file_length-/type_body_length-Cap, keine Verhaltensänderung). Die
/// unten nicht mehr `private` markierten Member sind deshalb (nur innerhalb des Moduls) offen —
/// siehe SE-0169-Hinweis in `SourceEditView.swift`.
struct HomeContent: View {
    @Query var sources: [Source]
    @Query var watchProgressRows: [WatchProgress]
    @Query var favorites: [FavoriteChannel]
    /// B-426: Entdecken hält Gruppen-Snapshots in @State. Jede Ausblende-Änderung muss deshalb
    /// den bestehenden Entdecken-Lauf erneut anstoßen, auch wenn Quellen und Import unverändert
    /// bleiben (lokal oder via CloudKit-Sync).
    @Query var hiddenGroups: [HiddenGroup]
    /// B-512: eigene Bühnen-Kategorie — Revision triggert den Home-Rebuild getrennt von Entdecken.
    @AppStorage(HeroGroupSelectionStore.revisionKey) var heroGroupSelectionRevision = 0
    /// Hintergrund-Serien-Heal (Launch-Watchdog-Fix): Revision bumpt nach Abschluss → Entdecken neu.
    @AppStorage(SeriesDirectoryHealCoordinator.revisionKey) var seriesHealRevision = 0
    /// B-786 Teil 2: Sichtbarkeit der festen Bereiche. Steht im Änderungs-Fingerabdruck, damit
    /// ein Schalter die Reihen sofort neu baut.
    @AppStorage(HomeSectionVisibility.revisionKey) var homeSectionVisibilityRevision = 0
    /// B-877: Dasselbe für die Inhaltsbereiche — Filme/Serien aus nimmt ihre Reihen, die Bühne und
    /// die gemischten Einträge von der Startseite.
    @AppStorage(ContentSectionVisibility.revisionKey) var contentSectionVisibilityRevision = 0
    /// B-780 PR 3 (dieselbe Lehre wie B-709), B-902 PR 4a: Die Karten lesen TMDB, und der
    /// Schlüssel trifft beim ersten Start Sekunden nach dem Aufbau ein. Ohne diesen Wert im
    /// Fingerabdruck liefe der Nachschlag der Poster nie neu an, und die Startreihen blieben bis zur
    /// nächsten Datenänderung bei den Anbieterdaten. **Der einzige beobachtete Anreicherungs-Wert** —
    /// die Schalter, die früher Poster, Bewertung, Genre und Beschreibung gaten konnten
    /// (B-472 Phase 2, B-596), gibt es nicht mehr.
    @AppStorage(TMDBKeyConfiguration.keyGenerationKey) var tmdbKeyGeneration = 0
    /// B-974: Wechselt der MDBList-Schlüssel (auch beim Trennen), wertet die Bühne ihre Folien neu aus — alte
    /// Fremdwertungen verschwinden sofort.
    @AppStorage(MDBListKeyConfiguration.keyGenerationKey) var mdblistKeyGeneration = 0
    @Environment(\.mdblistService) var mdblistService
    /// B-882: Rohwert der Darstellung „Plakat"/„Szenenbild" (gerätelokal). Steht in
    /// `railRebuildTaskID`, damit das Umschalten die Bühne neu baut.
    @AppStorage(ArtworkPresentation.key) var artworkPresentationRaw = ""
    /// B-908 P6-3c: Wecker des Nutzerschalters „Doppelte Titel zusammenfassen“ — nur der Anstoß zum Neuzeichnen; der Wert
    /// kommt aus `TitleListMode.current` (`titleListTrigger`).
    @AppStorage(TitleGroupingUserSetting.key) var observedGroupingSwitch = TitleGroupingUserSetting.defaultValue
    #if DEBUG
    /// B-908 P6-3c: Wecker des Debug-Öffners des Lese-Tors (Bestandsmuster `SearchContent`); im Release ist das Tor konstant.
    @AppStorage(TitleGroupingReadGate.debugKey) var observedDebugGate: Bool?
    #endif
    /// B-974 Teil 2: Ist die Bühne im Bild und die Startseite erschienen? Teil von `isStageActive`.
    @State var stageActivity = HomeStageActivity()
    /// B-972: Was auf der Bühne gerade gezeichnet ist (`HomeStageDisplay`).
    @State var stageDisplay = HomeStageDisplay()
    @Environment(\.isUnderLaunchAnimationOnly) var isUnderLaunchAnimationOnly
    @Environment(\.scenePhase) var scenePhase

    @Environment(\.modelContext) var modelContext
    @Environment(AppRouter.self) var router
    @Environment(ArtworkLoaderProvider.self) var artworkLoaderProvider
    @Environment(SourceSwitchCoordinator.self) var sourceSwitchCoordinator
    /// B-876 PR 7b (Schicht B): Sperrstand und Lese-Epoche der Startseite. Alles, was hier unter einer
    /// greifenden Sperre gebaut wird, hängt an `ContentLockEpoch` (`HomeScreen+LockEpoch.swift`).
    @Environment(ParentalControlModel.self) var parentalControl
    /// B-780 PR 3: app-weiter Trend-Reihen-Speicher (Loader, Resolver, `revision`) — in
    /// `AppBootstrapView` neben `DetailMetadataStore` erzeugt.
    @Environment(TrendingRailStore.self) var trendingRailStore
    /// CINÉ-Redesign (B-460 Hellmodus-Fix): warmer Neutral-Hintergrund statt System-Weiß/-Schwarz
    /// — Tab-Root war bisher die einzige Lücke im Redesign (Detailseiten/Grids/EPG/Einstellungen
    /// waren bereits migriert). Muster `MovieDetailScreen`: Hero bleibt full-bleed, der Hintergrund
    /// sitzt auf der äußeren Container-Ebene und rührt den Hero-Mechanismus (`detailNavigationBar`/
    /// `detailStageBars`) nicht an.
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.horizontalSizeClass) var horizontalSizeClass
    /// B-898 R3b: Fensterform und Angebot von „Automatisch“ (einmal je Fenster in `AppRootView` gemessen).
    @Environment(\.artworkContext) var artworkContext
    /// B-839: Die Beschriftungshöhe der Bühne wächst mit der Textgröße (`HeroStageLayout`).
    @Environment(\.dynamicTypeSize) var dynamicTypeSize
    @Environment(\.displayScale) var displayScale
    @State var artworkStore: RailArtworkStore?
    /// B-472 Phase 2: fertige Rails/Hero-Slides aus dem Hintergrund-Task (`rebuildRails`). Der
    /// Body liest NUR noch diesen Snapshot — keine Joins und kein `@Observable`-Poster-Read mehr
    /// im View-Body (Spike-Befund A).
    @State var railData = HomeRailData()
    /// B-972: Ist die Startseite erschienen (kein anderer Tab, keine darübergeschobene Seite)? Teil von `cardSight`.
    @State var isHomeAppeared = false
    /// B-972: Hält die gezeigten Karten fest; als Zustand, damit auch laufende Aufbauten den jetzigen Wert lesen.
    @State var cardHold = HomeCardHold()
    /// B-972: Serien, deren Nachschlag in dieser Sitzung zu Ende ist; erst dann darf ihr Folgenbild stehen.
    @State var lookedUpSeries: Set<EnrichmentDisplayKey> = []
    /// B-857: Bilder der Xtream-Episoden je Karten-Kennung. Überlebt den Neuaufbau der Reihe, die
    /// Karte verliert ihr Bild dadurch nicht bei jedem gespeicherten Fortschritt.
    @State var continueEpisodeArtwork: [String: ContinueEpisodeArtwork] = [:]
    @State var selectedChannel: CachedChannel?
    /// Wert-Ziele (B-432): Quellen-Snapshot wird beim Tap gebaut, die Destinations lesen nur
    /// Werte — siehe Schleifen-Doku an `routedCardSelection` (`ChannelRouting.swift`).
    @State var seriesTarget: ChannelDetailTarget?
    @State var movieTarget: ChannelDetailTarget?
    @State var m3uSeriesTarget: M3USeriesDetailTarget?
    /// B-780 PR 3: Auswahlblatt bei Mehrfachtreffern — `trendingReservation` verhindert
    /// einen zweiten Tap, während der Abgleich noch läuft (Plan „Wo das schiefgehen kann" Nr. 8).
    @State var trendingChoice: TrendingChoiceSheet?
    /// B-908 P4e-1: Die Reservierung gehört dem Auslöser; sie gibt nur der Auftrag frei, der sie hält.
    @State var trendingReservation = GroupedEntryReservation()
    /// Ziele der „Alle anzeigen“-Kacheln (B-442/B-443/B-965): Weiterschauen und Favoriten öffnen
    /// die art-gemischte Übersicht, Entdecken navigiert zum selben Gruppen-Grid wie
    /// die Filme-/Serien-Tabs (`railStrip(for:)` leitet `onSeeAll` aus `HomeRail.header` ab).
    @State var overviewTarget: HomeOverviewTarget?
    @State var discoverGroupTarget: DiscoverGroupTarget?
    /// Episoden-Weiterschauen (B-495): navigiert zur Seriendetailseite mit vorausgewählter Episode.
    /// `EpisodeResumeTarget` bleibt für interne Wiedergabe aus der Detailseite.
    @State var episodeResumeTarget: EpisodeResumeTarget?
    @State var pendingEpisodeStartChoice: EpisodeResumeTarget?
    @State var isShowingEpisodeStartChoice = false
    /// B-979 PR 3: Auflösung von „Abspielen“ auf einer Serien-Folie der Bühne (Doppeltipp, Entwertung, Übernahme).
    @State var stageSeriesPlayer = StageSeriesPlayCoordinator()
    /// „Startseite anpassen“ ist offen — ein fremdes Ziel für Serien-Aufträge der Bühne (B-979 PR 3).
    @State var isShowingCustomize = false
    /// Entdecken-Sektionen (Start-Tab v2, B-424) — asynchron geladen (größte Gruppe je Kind),
    /// Rails/Karten entstehen artwork-reaktiv beim Rendern; siehe `HomeScreen+Discover.swift`.
    @State var discoverSections: [DiscoverSection] = []
    /// B-876 PR 7b: Für welche Lese-Epoche `discoverSections` gelesen wurden (`visibleDiscoverSections`).
    @State var discoverSectionsEpoch: ContentLockEpoch?
    /// B-876 PR 7b: Das Urteil über Weiterschauen-Folgen ohne eigene Katalogzeile (nur unter
    /// greifender Sperre gefüllt), gebunden an die Epoche, für die es gefällt wurde.
    @State var continueEpisodeVerdicts = ContinueEpisodeVerdicts()
    /// B-730: Epochen-Token statt Ladepegel — ein Alt-Lauf meldet nie „fertig" für einen
    /// frischen, und ein abgebrochener Lauf gilt nirgends als Beleg. Alle Verbraucher lesen
    /// `hasCompletedRun`/`completedRuns`, nicht „läuft gerade etwas".
    @State var discoverLoad = DiscoverLoadEpoch()
    /// B-874: Welche vollständigen Aufbauten mit welchem Entdecken-Stand fertig wurden.
    @State var homeBuildReadiness = HomeBuildReadiness()
    /// B-874: Splash, Einführung und Zurücksetzen sperren den schon montierten Baum nur.
    @Environment(\.isEnabled) var isHomeInteractive
    /// Live-only-Erkennung für den Leer-Hinweis: eine reine
    /// Live-Playlist hat legitim keine Rails — der Hinweis darf dann nicht „aktualisiere die
    /// Quelle" behaupten, sondern zeigt den Weg über LiveTV/Favoriten.
    @State var hasLiveContent = false
    /// Fürs Entdecken-Gating (Laden pausiert, solange das Import-Overlay sichtbar ist).
    /// Intern statt private (B-462): `railRebuildTaskID` (HomeScreen+RailData) braucht das
    /// Import-Signal — SE-0169: `private` bindet an die Datei, nicht an den Typ.
    @Environment(ImportFlowController.self) var importController
    @State var viewportSize: CGSize = .zero
    /// Oberer Sicherheitsrand der Ansicht, den die Bühne überzeichnet — dieselbe Eingabe für Rendern und
    /// Vorwärmen der Bühne (`heroStageMetrics`).
    @State var topSafeInsetMeasured: CGFloat = 0
    /// Unterer Sicherheitsrand, den die Bühne ebenfalls überzeichnet (B-898 R4): Auf dem
    /// Apple TV ist er nicht gleich dem oberen — das Vorwärmen braucht den echten Wert.
    @State var bottomSafeInsetMeasured: CGFloat = 0
    /// Seitliche Sicherheitsränder (iPhone quer, Duo-Tab-Leiste): Der Inhalt zeichnet darüber, Raster
    /// und Bühnentext stehen im sicheren Bereich.
    @State var horizontalSafeInsetsMeasured = EdgeInsets()
    let sceneID: UUID
    /// B-918: die aufgelöste aktive Quelle, mit der diese Ansicht gebaut wurde — nur für die
    /// Diagnose des Marken-Leerzustands (`HomeScreen+ContentSections.swift`).
    let activeSourceID: UUID?
    /// B-497: Sitzungs-Seed für die Hero-Auswahl — neu bei Kaltstart oder langer Hintergrund-Pause.
    /// Sitzungs-Seed der Hero-Würfelung (B-497) — ohne `private`, damit `HomeScreen+RailData`
    /// denselben Seed in die Task-Identität von `rebuildRails` ziehen kann.
    @Environment(HeroSessionSeedStore.self) var heroSessionSeedStore

    init(activeSourceID: UUID?, sceneID: UUID) {
        self.sceneID = sceneID
        self.activeSourceID = activeSourceID
        // B-440: alles auf die EINE aktive Quelle scopen (kein quellübergreifendes Aggregat mehr).
        // Sentinel (nie eine echte Quellen-ID) statt optionalem Vergleich in `#Predicate` — der
        // non-optional `Source.id`-Vergleich gegen ein optionales Binding ist in SwiftData-
        // Predicates fragil; `sid` bleibt non-optional. Ist keine Quelle aktiv (0 Quellen), matcht
        // der Sentinel nichts → `sources` leer → Leerzustand.
        let sid = activeSourceID ?? ActiveSourceStore.noActiveSourceSentinel
        _sources = Query(
            filter: #Predicate<Source> { $0.id == sid },
            sort: [SortDescriptor(\Source.createdAt)]
        )
        let progressDescriptor = FetchDescriptor<WatchProgress>(
            predicate: #Predicate<WatchProgress> { $0.sourceID == sid },
            sortBy: [SortDescriptor(\WatchProgress.updatedAt, order: .reverse)]
        )
        // OHNE Fetch-Limit: Quellen-Sichtbarkeit und der Kanal-
        // Join werden erst NACH dem Fetch in Swift gefiltert (`#Predicate` kann kein
        // zuverlässiges Array-`.contains` auf einem optionalen Feld, Design-Doc-Warnung) — ein
        // Limit VOR diesen Filtern könnte ältere gültige Zeilen hinter vielen jüngeren
        // verworfenen (versteckte Quellen, Episoden ohne Cache-Eintrag, Sync-Duplikate)
        // dauerhaft abschneiden. Gedeckelt wird stattdessen NACH dem Filtern
        // (`continueWatchingLimit`); der volle Fetch ist unkritisch, die Tabelle ist klein
        // ("fertig geschaut" räumt sich über die 95-%-Regel selbst weg).
        _watchProgressRows = Query(progressDescriptor)
        _favorites = Query(
            filter: #Predicate<FavoriteChannel> { $0.sourceID == sid },
            sort: [SortDescriptor(\FavoriteChannel.addedAt, order: .reverse)]
        )
    }

    var body: some View {
        GeometryReader { proxy in
            Group {
                if sources.isEmpty {
                    brandedEmptyState(safeAreaInsets: proxy.safeAreaInsets)
                        .onAppear(perform: logBrandedEmptyStateShown)
                } else {
                    content(safeAreaInsets: proxy.safeAreaInsets, viewportHeight: proxy.size.height)
                }
            }
            .onChange(of: proxy.size, initial: true) { _, size in
                viewportSize = size
            }
            .onChange(of: proxy.safeAreaInsets.top, initial: true) { _, inset in
                topSafeInsetMeasured = inset
            }
            .onChange(of: proxy.safeAreaInsets, initial: true) { _, insets in
                horizontalSafeInsetsMeasured = EdgeInsets(
                    top: 0, leading: insets.leading, bottom: 0, trailing: insets.trailing
                )
                bottomSafeInsetMeasured = insets.bottom
            }
        }
        // B-468/B-476: der Home-Root besitzt keine dynamisch ein-/ausblendende native
        // Navigationsleiste mehr. Die CINÉ-Kopfleiste lebt stabil im Scroll-Inhalt; Push-Ziele
        // behalten ihre eigene NavigationStack-Chrome.
        .homeRootNavigationChrome()
        .preference(key: StageUnderStatusBarKey.self, value: stageActivity.lightensStatusBar)
        .onAppear(perform: homeAppeared)
        .onDisappear(perform: homeDisappeared)
        .onChange(of: cardSight, initial: true) { _, sight in cardSightChanged(to: sight) }
        .task(id: cardSight) {
            if cardSight == .covered { await releaseCardsUnderCover() }
        }
        // CINÉ-Redesign (B-460 Hellmodus-Fix): `ignoresSafeArea()` wie `MovieDetailScreen` — läuft
        // randlos hinter Hero UND Leerzustand, ohne den Hero-Full-Bleed-Mechanismus zu berühren.
        .background { DesignTokens.background(for: colorScheme).ignoresSafeArea() }
        // B-472 Phase 2: EIN Task baut die Home-Reihen aus den Roh-Query-Daten + geladenen
        // Entdecken-Sektionen neu (Join + Poster) und legt sie in `railData` — die frühere
        // `.task(id: artworkTaskID)` (die die Joins selbst auslöste) entfällt.
        // B-497: `seed` als zweite Task-Identität — Reseed nach langer Pause, nicht pro Tab-Wechsel.
        // B-874: „App bereit" erst, wenn die Startseite sichtbar und fertig ist.
        .onChange(of: appReadinessInputs, initial: true) { _, inputs in
            if let reason = AppReadyMarker.reason(for: inputs) {
                AppReadyMarker.shared.markReady(reason)
            }
        }
        // `restartingTask` statt `.task(id:)`: Ein verworfener Neustart ließe veraltete Reihen stehen (B-984).
        .restartingTask(id: railRebuildTaskID) {
            #if DEBUG
            await HomeRebuildProbe.began(sceneID: sceneID, identity: String(describing: railRebuildTaskID))
            #endif
            await rebuildRails()
        }
        .task(id: viewportSize) {
            publishPreparedHomeIfComplete()
        }
        .task(id: sourceSwitchCoordinator.windowProfileGeneration) {
            publishPreparedHomeIfComplete()
        }
        // Entdecken lädt bei Quellen-/Profiländerung neu und pausiert, solange das
        // Import-Overlay sichtbar ist (Muster `LiveListScreen`); Import-Ende triggert Reload.
        .restartingTask(id: DiscoverTaskID(
            sourceIDs: sources.map(\.id),
            hiddenGroupIDs: hiddenGroups.map(\.id).sorted { $0.uuidString < $1.uuidString },
            vodSelectionData: sources.first?.discoverVODSelectionData,
            seriesSelectionData: sources.first?.discoverSeriesSelectionData,
            importPresented: importController.isPresented,
            seriesHealRevision: seriesHealRevision,
            sectionVisibilityRevision: homeSectionVisibilityRevision,
            contentSectionVisibilityRevision: contentSectionVisibilityRevision,
            lockEpoch: parentalControl.lockEpoch
        )) {
            // `begin` vor dem Import-Riegel: Der Early-Return darf nicht „fertig" melden.
            // Ein Nachfolger, der selbst `begin` ruft, macht das `finish` des Alt-Laufs zum No-op.
            let epoch = discoverLoad.begin()
            guard !importController.isPresented else { return }
            let didComplete = await loadDiscover()
            discoverLoad.finish(epoch: epoch, didComplete: didComplete)
        }
        .channelPlayerPresenter(selectedChannel: $selectedChannel, source: sourceForChannel)
        .seriesDetailDestination(target: $seriesTarget)
        .movieDetailDestination(target: $movieTarget)
        .navigationDestination(item: $m3uSeriesTarget) { target in
            if let sourceSnapshot = target.source {
                M3USeriesDetailEntry(
                    series: target.series,
                    source: sourceSnapshot,
                    preferredEpisodeStreamID: target.preferredEpisodeStreamID
                )
            } else {
                missingSourceNotice
            }
        }
        .fullScreenCover(item: $episodeResumeTarget) { target in
            PlayerScreen(
                item: target.item,
                source: target.source,
                resumePolicy: target.resumePolicy
            )
        }
        // B-780 PR 3: Mehrfachtreffer-Auswahlblatt — ausgelagert nach `trendingSelectionPresentation`
        // (SwiftLint `type_body_length`-Cap dieser Datei).
        .trendingSelectionPresentation(choice: $trendingChoice) { choice in
            applyTrendingOutcome(choice.outcome)
        }
        .playbackStartConfirmation(
            isPresented: $isShowingEpisodeStartChoice,
            onContinue: { startPendingEpisode(resumePolicy: .automatic) },
            onRestart: { startPendingEpisode(resumePolicy: .fromStart) }
        )
        .modifier(stageSeriesContextWatch)
        // B-442/B-443: Reihen-Überschrift-Taps — Weiterschauen/Favoriten öffnen die Übersicht,
        // Entdecken navigiert zum Gruppen-Grid (dieselbe Route wie aus Filme-/Serien-Tab).
        .navigationDestination(item: $overviewTarget) { target in
            overviewDestination(for: target)
        }
        .navigationDestination(item: $discoverGroupTarget) { target in
            discoverGroupDestination(for: target)
        }
    }

}

// Aus dem Struct-Körper ausgelagert (`type_body_length`): derselbe Typ, nur in einer Erweiterung.
extension HomeContent {
    // MARK: - Inhalt

    private func content(safeAreaInsets: EdgeInsets, viewportHeight: CGFloat) -> some View {
        let metrics = layoutMetrics
        let safeHorizontalInsets = platformSafeHorizontalInsets(safeAreaInsets)
        let headerHorizontalInset = safeHorizontalInsets.leading + metrics.horizontalInset
        // B-533 ①: platform-getrennte Formel jetzt in `railHorizontalExtra(for:)`
        // (`HomeHeroSlideshow.swift`) — tvOS-Custom-Rails brauchten sonst nur 62 statt 80 pt.
        let railHorizontalExtra = railHorizontalExtra(for: metrics)

        return ScrollView {
            contentStack(context: HomeContentLayoutContext(
                topSafeInset: safeAreaInsets.top,
                headerTopInset: safeAreaInsets.top + metrics.headerTopSpacing,
                headerHorizontalInset: headerHorizontalInset,
                railLeadingInset: safeHorizontalInsets.leading + railHorizontalExtra,
                railTrailingInset: safeHorizontalInsets.trailing + railTrailingExtra(for: metrics),
                bottomInset: safeAreaInsets.bottom + metrics.bottomClearance,
                // B-594: Der obere Sicherheitsrand ist per `ignoresSafeArea` überzeichnet. B-839
                // (Geräteabnahme 2026-10-29): auch der untere zählt mit — die Rails zeichnen
                // ohnehin bis an den Bildschirmrand, und die Haarlinie am Bühnenfuß soll genau
                // über dem Rand sitzen statt 60 pt darüber.
                heroViewportHeight: viewportHeight + safeAreaInsets.top + safeAreaInsets.bottom
            ))
        }
        // B-815: Auch auf iOS horizontal ignorieren. Auf Duo sitzt die Statusleiste seitlich
        // und die Tab-Leiste als Safe Area — der Hero soll trotzdem die volle Fensterbreite
        // nutzen. Titel und Rails ziehen den seitlichen Abstand über ihre Insets wieder ein.
        .ignoresSafeArea(edges: [.top, .horizontal])
    }

    @ViewBuilder
    private func contentStack(context: HomeContentLayoutContext) -> some View {
        // B-533 ①: tvOS bekommt seit hier den eigenen Bühnen-Aufbau (`tvContentStack`,
        // `HomeScreen+TVLayout.swift`, Apple/tvOS-only) — iOS/iPadOS bleiben darunter unverändert.
        #if os(tvOS)
        tvContentStack(context: context)
        #else
        // B-472 Phase 2: Rails/Hero-Slides kommen fertig aus `railData` (Hintergrund-Task) —
        // einmal pro Body-Durchlauf in lokale Konstanten gebunden, statt die früheren computed
        // Properties (mit synchronem Join + Poster-Read) mehrfach im Body auszuwerten.
        let heroSlides = adoptingDetailTitles(shownRailData.heroSlides)
        let rails = shownRailData.allRails
        // B-898 R3: Einmal pro Durchlauf — Bühne, Seitenpunkte und Wortmarke lesen dieselben Maße.
        let stageMetrics = heroStageMetrics(topSafeInset: context.topSafeInset)
        // B-468: EIN Besitzer für vertikale Abstände. Jede Rail bringt ihren Abstand zum Titel
        // (`GridMetrics.rowToNextRowTitle`) mit; der äußere Stack addiert keinen zweiten.
        VStack(spacing: 0) {
            if !heroSlides.isEmpty {
                ZStack(alignment: .top) {
                    // Slideshow (Start-Tab v2): Weiterschauen zuerst, dann Entdecken-Titel.
                    // Buttons bleiben Route-ehrlich (PR-#28-Regeln).
                    // Die Startseite zeigt weiterhin nur den aktiven Platz — sie greift ihn
                    // aus der Menge heraus, die der Container seit B-800 durchreicht.
                    HomeHeroSlideshow(
                        slides: heroSlides,
                        // B-898 R3: Die Seitenpunkte stehen IM Bild am Bühnenfuß — im Szenenbild ist
                        // dort Platz für sie reserviert.
                        pageDotsBottomInset: stageMetrics.dotsBottomInset,
                        pageDotsLeadingInset: stageMetrics.leadingInset, pageDotsTrailingInset: stageMetrics.trailingInset,
                        // B-974 Teil 2: Die Rotation ruht, solange die Bühne nicht aktiv ist.
                        pageDotsTopFadeInset: context.topSafeInset, isStageHidden: stageRotationPaused
                    ) { stage in
                        heroBanner(for: stage.activeSlide, in: heroSlides, metrics: stageMetrics, hold: stage.hold)
                            .environment(\.colorScheme, colorScheme)
                    }
                    .stageScrollHint(stageMetrics, hasContentBelow: !rails.isEmpty)
                    .tracksStageActivity($stageActivity, metrics: stageMetrics, onLeft: stageDisplay.homeLeft)
                    HomeBrandHeader(
                        // Kinobühne: Jeder Aufbau ist dunkel, auch der zweigeteilte.
                        isOverHero: true,
                        horizontalInset: context.headerHorizontalInset
                    )
                    .padding(.top, context.headerTopInset)
                }
            } else {
                HomeBrandHeader(
                    isOverHero: false,
                    horizontalInset: context.headerHorizontalInset
                )
                .padding(.top, context.headerTopInset)
                .padding(.bottom, Spacing.s16)
            }
            catalogEmptyNotice(in: context)
            ForEach(rails) { rail in
                railStrip(
                    for: rail,
                    leadingInset: context.railLeadingInset,
                    trailingInset: context.railTrailingInset
                )
            }
            // B-786 Teil 2: Der Weg zu den Schaltern steht dort, wo sie wirken — und bleibt
            // gerade dann erreichbar, wenn alles ausgeblendet ist. Läge er nur in den
            // Einstellungen, wäre eine leergeschaltete Startseite eine Sackgasse.
            if !sources.isEmpty {
                // Auf der Randlinie des Rasters (B-898 R3), wie die Reihen darüber.
                HomeCustomizeButton(horizontalInset: layoutMetrics.horizontalInset, isShowingSheet: customizeSheetBinding)
                    .padding(.leading, context.railLeadingInset)
                    .padding(.trailing, context.railTrailingInset)
            }
        }
        .padding(.bottom, context.bottomInset)
        #endif
    }

}

// Aus dem Struct-Körper ausgelagert (B-908 P6-3c, `type_body_length`): derselbe Typ, nur in einer Erweiterung.
extension HomeContent {
    /// Bündelt `PlayableItem` + aufgelöste `SourceSnapshot` für den Episoden-Weiterschauen-Tap
    /// (`fullScreenCover(item:)` braucht ein einzelnes `Identifiable` — Home hat, anders als
    /// `SeriesDetailScreen`, mehrere sichtbare Quellen, die Quelle muss also mitwandern). Seit
    /// B-533-1 auch vom tvOS-Hero „Neu starten" genutzt (`playHeroSlide`) — Typ bleibt.
    struct EpisodeResumeTarget: Identifiable {
        let item: PlayableItem
        let source: SourceSnapshot
        let resumePolicy: PlaybackResumePolicy
        var id: String { item.id }
    }
}
