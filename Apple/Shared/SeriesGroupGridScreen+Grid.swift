import SwiftUI
import IPTVModels
import IPTVSync
import IPTVDesignSystem

// B-533 ② Task 4 (T-007 file_length/type_body_length, Muster `CatalogGroupGridScreen+Grid.swift`):
// reine STRUKTURELLE Verschiebung von `indexedRows`/`grid`/`card(for:size:)` aus
// `SeriesGroupGridScreen.swift` — Logik/Verhalten BYTE-IDENTISCH, nur der Dateiort ändert sich.
// Gilt für iOS UND tvOS gleichermaßen (die `#if os(tvOS)`-Zweige darin bleiben).
extension SeriesGroupGridScreen {
    /// Fenster-Position + Verzeichnis-ID als `ForEach`-Identität (Muster `CatalogChannelIndexedRow`)
    /// — stabil, solange `seriesRows` append-only wächst.
    var indexedRows: [IndexedSeriesRow] {
        seriesRows.enumerated().map {
            // `absoluteOffset` bleibt über einen Prepend (`loadPrevious`) stabil — s.
            // `IndexedSeriesRow`-Doku. Seit B-745 auf beiden Plattformen: Eine positionsbasierte
            // Identität überlebt kein Voranstellen und taugt weder als Anker noch als `ForEach`-ID.
            IndexedSeriesRow(index: $0.offset, series: $0.element, absoluteOffset: jumpWindow.baseOffset + $0.offset)
        }
    }

    // GeometryReader: Breite steuert Kartenmaß und (iOS) Spaltenzahl — Muster
    // `CatalogGroupGridScreen.grid` (B-815).
    func grid(title: String) -> some View {
        GeometryReader { proxy in
            let width = proxy.size.width
            let layout = CatalogGroupGridScreen.gridLayout(for: width, reservesJumpRail: true)
            gridScrollContent(size: cardSize(for: width), layout: layout, windowWidth: width, title: title)
                #if !os(tvOS)
                // B-898 R7c: Die Leiste steht in der rechten Randspalte (`AlphabetRailMetrics`), nicht auf einer Randspur.
                .overlay(alignment: .trailing) { jumpRailOverlay(windowWidth: width) }
                #endif
        }
        #if os(tvOS)
        .overlay(alignment: .trailing) { tvJumpRailOverlay }
        #endif
    }

    /// Reiner Struktur-Extrakt aus `grid` (Muster `CatalogGroupGridScreen+Grid`): iOS UND tvOS
    /// rendern denselben Inhalt; tvOS ergänzt seit B-724 die Sprung-Ausrichtung über
    /// `.scrollPosition(id:)` statt eines nachträglichen `ScrollViewReader`-Scrolls. Begründung
    /// und Simulator-Beleg im Filme-Zwilling.
    @ViewBuilder
    private func gridScrollContent(
        size: CGSize, layout: PosterGridLayout, windowWidth: CGFloat, title: String
    ) -> some View {
        // Einmal je Rasteraufbau statt je Karte (Muster `CatalogGroupGridScreen+Grid`).
        let favoriteKeys = favoriteSeriesKeys
        // B-908 P6-8a-2: Der Auflöser entsteht einmal je Rasteraufbau (keine Abfrage je Zelle).
        let badges = gridFavorites.resolver(now: gridFavoritesKey)
        // swiftlint:disable:next redundant_discardable_let
        let _ = notifyGridBadges(badges, favoriteKeys: favoriteKeys)
        ScrollView {
            // B-578/B-579: Kopfzeile scrollt mit, statt in einem eigenen Layer über dem Raster zu
            // liegen — ausführliche Begründung in `CatalogGroupGridScreen+Grid.swift`. Beide
            // Grids teilen sich `TVPosterGridChrome` und müssen sich gleich verhalten.
            #if os(tvOS)
            tvHeader
            #endif
            pageTitled(windowWidth: windowWidth, title: title) {
                LazyVGrid(columns: layout.gridItems, spacing: layout.spacing) {
                    ForEach(indexedRows) { indexed in
                        card(
                            for: indexed.series, size: size,
                            favorite: gridCardFavorite(badges, indexed.series, favoriteKeys: favoriteKeys)
                        )
                            #if !os(tvOS)
                            // Nur Debug (`DesignMeasure`): Messmarke für den gehosteten Rastertest; in Release ein Durchreicher.
                            .designMeasured("poster-card.\(indexed.index)")
                            #endif
                            .task {
                                guard indexed.index == seriesRows.count - 1 else { return }
                                await loadMore()
                            }
                            // A–Z-Rückwärts-Prepend + Rail-Sichtbarkeit, gebündelt in
                            // `Apple/Shared/JumpWindowState.swift` — no-op ohne vorherigen Sprung.
                            .jumpCardHooks(
                                localIndex: indexed.index, absoluteOffset: indexed.absoluteOffset,
                                visibilityTracker: jumpVisibilityTracker, loadPrevious: loadPrevious
                            )
                    }
                }
                #if os(tvOS)
                .focusSection()
                #endif
                // B-724/B-745: macht die Rasterzeilen für `.scrollPosition(id:)` adressierbar.
                .scrollTargetLayout()
                // B-898 R7e: rechts liegt zusätzlich die Spur der Sprungleiste (Apple TV, sonst gleich dem Rand).
                .padding(.leading, layout.edgePadding)
                .padding(.trailing, layout.trailingPadding)
                // Mit Titelzeile trägt deren Unterabstand den Abstand zum Raster; ohne sie steht das Raster wie zuvor.
                .padding(.top, hasPageTitleRow ? 0 : Spacing.s12)
                .padding(.bottom, Spacing.s24)
            }
            if isLoadingMore {
                ProgressView()
                    .padding(.bottom, Spacing.s24)
            }
        }
        .scrollPosition(id: $jumpAnchorID, anchor: .top)
    }

    @ViewBuilder
    func card(for series: CachedSeriesSnapshot, size: CGSize, favorite: GridCardFavorite) -> some View {
        // B-533 ② Task 3: tvOS bekommt die eigene Fokus-Meta-Karte (`TVFocusPosterCard`,
        // `SeriesGroupGridScreen+TVLayout.swift`) — iOS bleibt byte-identisch bei
        // `ContentPosterCard` (Produktentscheid „reine View-Ebene").
        #if os(tvOS)
        tvCard(for: series, size: size, favorite: favorite)
        #else
        ContentPosterCard(
            item: catalogItem(for: series), width: size.width, height: size.height, showMeta: true,
            // B-726: dieselbe Kapsel wie auf der Filmkarte. Sie konnte hier vorher nicht stehen,
            // weil die Serienkarte kein Datum kannte — jetzt trägt sie den eigenen Datums-Stempel
            // des Verzeichnisses (Bedeutung an `CachedSeries.firstSeenAt`).
            showsNewBadge: HeroNewBadgeDecision.isNew(addedAt: series.newBadgeDate),
            isFavorite: favorite.star,
            // Dieselbe Wertungsregel wie die Filmkarte (TMDB füllt die Lücke).
            ratingText: cardFaces[series.id]?.rating,
            onSelect: {
                // Snapshot EINMALIG im Event-Handler bauen (nie in der Destination, s. o.).
                seriesTarget = SeriesDetailTarget(
                    series: series, source: source.map { SourceSnapshot(copying: $0) }
                )
            },
            onPosterUnavailable: { markPosterUnavailable($0, kind: $1, for: series) }
        )
        // B-463: Kontextmenü-Toggle — exakt das `CatalogGroupGridScreen`-Muster, nur mit der
        // Serien-Identität statt einer Kanal-`streamID`. Die Favoriten-Marke trägt die Karte selbst.
        .contextMenu {
            favoriteToggleButton(for: series, favorite: favorite)
        }
        // On-Demand-Artwork pro sichtbarer Karte (Muster `CatalogGroupGridScreen.card`).
        .task(id: cardFaces.loadIdentity(for: series, store: artworkStore)) {
            guard let artworkStore else { return }
            await cardFaces.load(series, store: artworkStore)
        }
        #endif
    }

    /// B-898 R7c: Der Gruppenname ist die erste Zeile des Scrollbereichs, **außerhalb von `scrollTargetLayout`** — er
    /// ist kein Sprungziel. Nach einem Buchstabensprung beginnt das Fenster mitten im Alphabet (`baseOffset > 0`);
    /// dann steht der Name nicht dort, sondern erst wieder, wenn das Fenster am Anfang liegt. Eigener Stapel ohne
    /// Zwischenraum: Der Abstand zum Raster ist allein der Unterabstand des Titels (`PageTitleMetrics`), nicht
    /// zusätzlich der Standardabstand des Scrollbereichs. tvOS bleibt unverändert (Kopfzeile `tvHeader`).
    @ViewBuilder
    private func pageTitled<Content: View>(
        windowWidth: CGFloat, title: String, @ViewBuilder grid: () -> Content
    ) -> some View {
        #if os(tvOS)
        grid()
        #else
        VStack(spacing: 0) {
            if jumpWindow.baseOffset == 0 {
                LeinwandPageTitle(
                    verbatim: title,
                    metrics: PageTitleMetrics(windowWidth: windowWidth, kind: .pushed)
                )
            }
            grid()
        }
        #endif
    }

    /// Steht die Titelzeile (iOS) im Scrollbereich? Nur wenn das geladene Fenster am Kataloganfang beginnt.
    private var hasPageTitleRow: Bool {
        #if os(tvOS)
        false
        #else
        jumpWindow.baseOffset == 0
        #endif
    }

    /// Breite, nach der Rand und Titel in Lade- und Leerzustand rechnen (Muster `CatalogGroupGridScreen+Grid`).
    #if !os(tvOS)
    var effectiveWindowWidth: CGFloat {
        GridMetrics.resolvedWindowWidth(measured: gridWidth, isRegularSizeClass: horizontalSizeClass == .regular)
    }
    #endif

    /// B-898 R7c: Lade- und Leerzustand zeigen denselben Titel an derselben Stelle wie das Raster.
    @ViewBuilder
    func titledState<Content: View>(title: String, @ViewBuilder _ content: () -> Content) -> some View {
        #if os(tvOS)
        content()
        #else
        if hasPageTitleRow {
            CategoryTitledState(verbatimTitle: title, windowWidth: effectiveWindowWidth) { content() }
        } else {
            content()
        }
        #endif
    }

    /// B-578: Lade- und Leerzustand bekommen auf tvOS DIESELBE Kopfzeile wie das
    /// Raster. Seit die Kopfzeile im Scrollbereich sitzt (statt als `safeAreaInset`), wäre sie
    /// sonst genau dann verschwunden, wenn es keine Rasterzeilen gibt: leere oder veraltete Gruppe
    /// ohne Titel und ohne Sortier-Knopf — und bei jedem Nachladen (auch nach einem
    /// Sortierwechsel) hätte der Fokus kurzzeitig sein Ziel verloren. `.navigationTitle("")` lässt
    /// keinen Ersatztitel übrig, der das auffangen könnte. iOS bleibt unverändert.
    @ViewBuilder
    func tvHeaderedState<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        #if os(tvOS)
        VStack(spacing: 0) {
            tvHeader
            content()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        #else
        content()
        #endif
    }
}
