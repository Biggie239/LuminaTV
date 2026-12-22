import SwiftUI
import IPTVDesignSystem
import IPTVMetadata
import IPTVModels
import IPTVSync

/// **„Bühne aktiv“ und das Nachladen für die gezeigte Folie** (B-974 Teil 2). Den Ablauf trägt
/// `HomeStageEnrichment`; hier stehen nur die Anbindung an die Startseite und die Voraussetzungen.
extension HomeContent {
    /// Die Voraussetzungen, frisch aus dem Zustand der Startseite.
    var stageGate: HomeStageGate {
        HomeStageGate(
            isOnScreen: stageActivity.isOnScreen,
            isAppeared: stageActivity.isAppeared,
            isForeground: scenePhase == .active,
            isInteractive: isHomeInteractive,
            isUnderLaunchAnimationOnly: isUnderLaunchAnimationOnly,
            isUncovered: selectedChannel == nil && episodeResumeTarget == nil
                && movieTarget == nil && seriesTarget == nil && m3uSeriesTarget == nil
                && overviewTarget == nil && discoverGroupTarget == nil && trendingChoice == nil
                && !isShowingEpisodeStartChoice && !importController.isPresented,
            isDataPermitted: isRailDataPermitted
        )
    }

    var isStageActive: Bool { stageGate.isActive }

    /// Die Rotation ruht auf iPhone und iPad, solange die Bühne nicht aktiv ist. Apple TV bleibt unverändert.
    var stageRotationPaused: Bool {
        #if os(tvOS)
        false
        #else
        !isStageActive
        #endif
    }

    #if !os(tvOS)
    /// Darf die gezeigte Folie laden? Unter der Startanimation zählt sie als Vorausladen und braucht einen freien Platz.
    func mayLoadShownSlide(_ slideID: String) -> Bool {
        isStageActive || (stageGate.mayLoad && HomeStageFetchLedger.shared.admitsPreload(of: slideID))
    }

    /// **Die nächste Folie im Voraus** (B-972, Nutzerentscheid E4): erst wenn die gezeigte fertig ist und eine halbe Sekunde
    /// steht, damit schnelles Blättern nichts kostet. Ein Folienwechsel bricht ab; die neue Folie übernimmt den Platz. Welche
    /// Folie die nächste ist, wird erst jetzt gelesen. Danach liegt auch ihr Bild bereit;
    /// muss es aus dem Netz kommen, braucht es denselben Vorausplatz wie die Angaben.
    func enrichNextSlide(after slideID: String) async {
        try? await Task.sleep(for: .seconds(MDBListService.dwellTime))
        guard !Task.isCancelled, let next = shownRailData.heroSlides.slide(after: slideID) else { return }
        await enrichSlide(next, occasion: .next)
        guard !Task.isCancelled, stageGate.mayLoad,
              let ready = shownRailData.heroSlides.first(where: { $0.id == next.id }) else { return }
        let store = artworkLoaderProvider.sharedArtworkStore
        guard let request = heroStageMetrics(topSafeInset: topSafeInsetMeasured)
            .imageRequest(for: ready.item, isUnavailable: store.isPosterUnavailable),
            let url = URL(string: request.urlString) else { return }
        // Erst nur von der Platte; der Vorausplatz wird gebucht, wenn es wirklich ins Netz geht.
        let isLocal = await PosterImagePreheater.shared.prefetchWithoutNetwork(
            url: url, targetSize: request.size, displayScale: displayScale, fillsTarget: request.fillsTarget
        )
        guard !isLocal, !Task.isCancelled, stageGate.mayLoad,
              HomeStageFetchLedger.shared.bookPreload("image:\(next.id)", of: next.id) else { return }
        _ = await PosterImagePreheater.shared.prefetch(
            url: url, targetSize: request.size, displayScale: displayScale, fillsTarget: request.fillsTarget
        )
    }

    /// Lädt für eine Folie nach — nur Filme, nur solange die Bühne laden darf. **Serien-Folien (B-979 PR 2) werden bewusst
    /// übersprungen:** Der Ablauf ist der Film-Ablauf der Detailseite (`MovieEnrichmentFlow`, `get_vod_info`); eine
    /// Serien-Fassung wäre ein neuer Netzweg. Sie zeigen, was der gespeicherte Bestand hergibt.
    func enrichSlide(_ slide: HeroSlide, occasion: HomeStageLoadOccasion) async {
        guard stageGate.mayLoad, let channel = slide.content.movieChannel, let sourceID = channel.sourceID,
              let source = sources.first(where: { $0.id == sourceID }).map(SourceSnapshot.init(copying:))
        else { return }
        let store = artworkLoaderProvider.sharedArtworkStore
        let provider = slide.providerValues
        let base: any MetadataProvider = source.kind == .xtream
            ? CachedProviderDetailProvider(
                base: MovieDetailScreen.sharedBaseProvider,
                cache: ProviderDetailCache.make(modelContainer: modelContext.container),
                throttle: MovieDetailScreen.sharedProviderDetailThrottle
            )
            : PlaylistMovieMetadataProvider(title: channel.name, plot: nil)
        // Derselbe Ablauf wie auf der Detailseite (`makeMovieFlow`): gleicher roher Katalogname, gleiche Kennungen.
        let flow = MovieEnrichmentFlow(
            base: base,
            store: TMDBTitleStore.make(modelContainer: modelContext.container),
            makeAccess: TMDBAccessFactory.makeAccess,
            rejectionMemo: artworkLoaderProvider.loader,
            catalogTitle: channel.name, streamID: channel.streamID, source: source,
            contentLanguage: .current, catalogTMDBID: channel.providerTMDBID
        )
        await HomeStageEnrichment(
            slideID: slide.id,
            occasion: occasion,
            keyGeneration: mdblistKeyGeneration,
            flow: flow,
            ratings: stageRatingsService,
            ledger: .shared,
            knownMatch: { await HeroStageFields.stageMatch(for: channel, store: store, provider: provider) },
            // Sperre und Verbleib der Folie stehen hier mit drin: `shownRailData` ist unter einer neuen Sperre leer.
            isActive: { stageGate.mayLoad && shownRailData.heroSlides.contains { $0.id == slide.id } },
            hasRichDetail: { await store.cachedRichDetail(for: $0, sourceID: sourceID) != nil },
            didEnrich: { outcome in
                await store.reloadFromEnrichment(
                    title: channel.name, mediaType: .movie, listTMDBID: channel.providerTMDBID,
                    detailTMDBID: outcome.metadata.tmdbID
                )
            },
            deliver: { isCurrent in await reresolveHeroSlide(id: slide.id, store: store, isCurrent: isCurrent) }
        ).run()
    }
    #endif
}

extension [HomeContent.HeroSlide] {
    /// Die Folie, zu der die Bühne als Nächstes weiterschaltet; `nil` ohne zweite.
    func slide(after id: String) -> HomeContent.HeroSlide? {
        guard count > 1, let index = firstIndex(where: { $0.id == id }) else { return nil }
        return self[(index + 1) % count]
    }
}

/// Auslöser des Nachladens: Folie, MDBList-Schlüssel und „die Bühne darf laden“. Ändert sich einer, bricht der laufende
/// Lauf ab; ein inaktiver Auslöser startet keinen.
struct HomeStageEnrichmentTrigger: Equatable {
    let slideID: String
    let keyGeneration: Int
    let isActive: Bool
}

extension View {
    /// Meldet, ob die Bühne im Bild ist und die Startseite erschienen ist (anderer Tab, darübergeschobene Seite).
    func tracksStageActivity(
        _ activity: Binding<HomeStageActivity>, metrics: HomeStageMetrics, onLeft: @escaping () -> Void
    ) -> some View {
        onScrollVisibilityChange { activity.wrappedValue.isOnScreen = $0 }
            .onGeometryChange(for: Bool.self) {
                metrics.isUnderStatusBar(stageBottom: $0.frame(in: .global).maxY)
            } action: {
                activity.wrappedValue.isUnderStatusBar = $0
            }
            .onAppear { activity.wrappedValue.isAppeared = true }
            .onDisappear {
                activity.wrappedValue.isAppeared = false
                onLeft()
            }
    }
}

/// Meldet der App-Wurzel, dass die dunkle Start-Bühne gerade unter der Statusleiste liegt. Der Platz `.statusBar` wirkt nur
/// dort, nicht aus dem Navigationsstapel eines Tabs heraus (im Simulator belegt).
struct StageUnderStatusBarKey: PreferenceKey {
    static let defaultValue = false
    static func reduce(value: inout Bool, nextValue: () -> Bool) { value = value || nextValue() }
}

extension View {
    /// Uhrzeit und Akku stehen hell, solange die dunkle Start-Bühne darunter liegt; sonst folgen sie der Seite. Erst ab
    /// iOS 27 (`ToolbarPlacement.statusBar`), davor unverändert.
    func statusBarFollowsHomeStage() -> some View { modifier(StageStatusBarModifier()) }
}

private struct StageStatusBarModifier: ViewModifier {
    @State private var isOverStage = false

    func body(content: Content) -> some View {
        #if os(iOS)
        if #available(iOS 27.0, *) {
            content
                .onPreferenceChange(StageUnderStatusBarKey.self) { isOverStage = $0 }
                .toolbarColorScheme(isOverStage ? HomeStageMetrics.stageScheme : nil, for: .statusBar)
        } else {
            content
        }
        #else
        content
        #endif
    }
}

/// Das Zeichen „darunter geht es weiter“ am Fuß einer bildschirmfüllenden Bühne — ein Bild für Apple TV
/// (`TVStageScrollArrow`) und iPad quer (`stageScrollHint`). Dekorativ: stumm und ohne Trefferfläche.
struct StageScrollArrow: View {
    let isVisible: Bool
    /// Die Animation hängt am Wechsel der Seitenposition, nicht am Gesamtzustand.
    let isAtTop: Bool
    let bottomInset: CGFloat

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Image(systemName: "chevron.down")
            .font(TextRole.lineTitle.font)
            .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
            // Der Pfeil steht im Fußband und damit teils auf dem Bild (B-998).
            .stageHaloAlways()
            .padding(.bottom, bottomInset)
            .opacity(isVisible ? 1 : 0)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.25), value: isAtTop)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

#if !os(tvOS)
extension HomeContent {
    /// B-424: Quellen vorhanden, Katalog aber (noch) leer — ein klarer Hinweis statt einer leeren Fläche. B-918: Die
    /// Entscheidung liegt an den gezeigten Reihen, nicht am Entdecken-Zähler.
    @ViewBuilder
    func catalogEmptyNotice(in context: HomeContentLayoutContext) -> some View {
        if shownRailData.showsCatalogEmptyState {
            catalogEmptyState
                .onAppear(perform: logCatalogEmptyStateShown)
                .padding(.leading, context.railLeadingInset)
                .padding(.trailing, context.railTrailingInset)
        }
    }
}

extension View {
    /// Pfeil der bildschirmfüllenden Bühne (iPad quer), solange sie oben steht und Reihen folgen.
    func stageScrollHint(_ metrics: HomeStageMetrics, hasContentBelow: Bool) -> some View {
        modifier(StageScrollHint(metrics: metrics, hasContentBelow: hasContentBelow))
    }
}

private struct StageScrollHint: ViewModifier {
    let metrics: HomeStageMetrics
    let hasContentBelow: Bool
    @Environment(\.colorScheme) private var pageScheme
    @State private var isAtTop = true

    func body(content: Content) -> some View {
        content
            // Bildschirmfüllend stehen die Seitenpunkte auf dunklem Boden, sonst im Übergang in die Seite.
            .environment(\.colorScheme, metrics.fillsWindow ? HomeStageMetrics.stageScheme : pageScheme)
            .onGeometryChange(for: Bool.self) { $0.frame(in: .scrollView).minY > -Spacing.s24 } action: { isAtTop = $0 }
            .overlay(alignment: .bottom) {
                StageScrollArrow(
                    isVisible: metrics.fillsWindow && hasContentBelow && isAtTop, isAtTop: isAtTop,
                    bottomInset: metrics.bottomInset + Spacing.s8
                )
                .environment(\.colorScheme, HomeStageMetrics.stageScheme)
                .padding(.leading, metrics.leadingInset)
                .padding(.trailing, metrics.trailingInset)
            }
    }
}
#endif
