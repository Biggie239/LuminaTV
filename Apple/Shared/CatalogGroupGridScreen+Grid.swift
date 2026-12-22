import SwiftUI
import IPTVModels
import IPTVSync
import IPTVDesignSystem

// B-533 ② Task 4 (T-007 file_length/type_body_length, Task-Brief-Vorgabe „in die +TVLayout-
// Dateien auslagern" — hier analog fürs SHARED Rendering): reine STRUKTURELLE Verschiebung von
// `indexedChannels`/`grid`/`card(for:size:)` aus `CatalogGroupGridScreen.swift` — Logik/Verhalten
// BYTE-IDENTISCH zum bisherigen Code, nur der Dateiort ändert sich (Muster
// `CatalogGroupGridScreen+CardActions.swift`, dort bereits aus demselben Grund in Task 3
// abgespalten). Gilt für iOS UND tvOS gleichermaßen (die `#if os(tvOS)`-Zweige darin bleiben).
extension CatalogGroupGridScreen {
    /// Kombiniert die Position im geladenen Fenster mit `channel.id` — eindeutig auch bei
    /// Duplikat-`streamID`s innerhalb derselben Seite (siehe Typ-Doku). Die Position bleibt
    /// stabil, solange eine Karte sichtbar ist: `channels` wächst nur append-only (`loadMore`),
    /// bis ein `loadInitial`-Reset (Epoche hoch, `channels = []`) ohnehin ALLE Karten-Identitäten
    /// neu aufbaut.
    var indexedChannels: [CatalogChannelIndexedRow] {
        channels.enumerated().map {
            // `absoluteOffsets[$0.offset]` statt `baseOffset + localIndex` —
            // wahrer, beim Fetch zugewiesener Katalog-Offset bleibt über einen promo-haltigen
            // Rückwärts-Prepend stabil (s. `absoluteOffsets`-Doku in `CatalogGroupGridScreen.swift`).
            // Fallback nur als Sicherheitsnetz, falls die parallele Liste (sollte nie vorkommen)
            // kurzzeitig kürzer ist als `channels`.
            //
            // B-745: gilt seit der iOS-Sprungleiste auf BEIDEN Plattformen. Vorher trug iOS eine
            // rein positionsbasierte Identität — die verschiebt sich für JEDE bereits gerenderte
            // Karte, sobald oben eine Seite eingefügt wird, und taugt damit weder als Scroll-Anker
            // noch als stabile `ForEach`-Identität. Genau das ist der Grund, warum diese Umstellung
            // NICHT in den vorbereitenden Verschiebe-Schritt gehörte: Sie ändert Verhalten.
            let absoluteOffset = $0.offset < absoluteOffsets.count
                ? absoluteOffsets[$0.offset]
                : jumpWindow.baseOffset + $0.offset
            return CatalogChannelIndexedRow(index: $0.offset, channel: $0.element, absoluteOffset: absoluteOffset)
        }
    }

    // GeometryReader: Breite steuert Kartenmaß und (iOS) Spaltenzahl — reine Layout-Optik
    // (B-460 Phase 3 / B-815), rührt weder an Pagination noch am Fenster-Fetch darunter.
    func grid(title: String) -> some View {
        GeometryReader { proxy in
            let width = proxy.size.width
            let layout = Self.gridLayout(for: width, reservesJumpRail: true)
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

    /// Reiner Struktur-Extrakt aus `grid`: iOS UND tvOS rendern denselben Inhalt.
    ///
    /// **B-724:** tvOS ergänzt die Sprung-Ausrichtung. Vorher stand hier ein `ScrollViewReader`,
    /// der nach dem Sprung nachträglich hinscrollte — ein Weg, der zwei Schwächen hatte: Er
    /// konnte einen Zwischenframe am Listenanfang zeigen, und er hielt die Position beim
    /// Rückwärts-Nachladen NICHT (die ScrollView blieb am Inhaltsanfang verankert, nicht an der
    /// Zeile). `.scrollPosition(id:)` setzt die Stelle stattdessen, statt sie anzusteuern, und
    /// hält sie über eingefügten Inhalt hinweg. Am Simulator belegt (2026-08-27): Fenster wandert
    /// von 1350 auf 1200, der sichtbare Ausschnitt bleibt bei 1500.
    ///
    /// **B-745:** Seit iOS eine eigene Leiste hat, gilt die Ausrichtung dort genauso. Möglich
    /// wurde das erst, nachdem die Zeilen-Identität auch auf iOS am wahren Katalog-Offset hängt
    /// (s. `indexedChannels`) — eine positionsbasierte Identität überlebt kein Voranstellen.
    @ViewBuilder
    private func gridScrollContent(
        size: CGSize, layout: PosterGridLayout, windowWidth: CGFloat, title: String
    ) -> some View {
        // Einmal je Rasteraufbau statt je Karte: Die Menge entsteht aus allen Favoriten der Quelle.
        let favoriteIDs = favoriteStreamIDs
        // B-908 P6-8a-2: Der Auflöser entsteht einmal je Rasteraufbau (Erfassung und Tor werden einmal gelesen, keine Abfrage je Zelle).
        let badges = gridFavorites.resolver(now: gridFavoritesKey)
        // swiftlint:disable:next redundant_discardable_let
        let _ = notifyGridBadges(badges, favoriteIDs: favoriteIDs)
        ScrollView {
            #if os(tvOS)
            // B-578/B-579 (Gerätetest 2026-07-27, Produktentscheid des Users): Die Kopfzeile
            // scrollt jetzt MIT, statt als `safeAreaInset` in einem eigenen Layer über dem Raster
            // zu liegen. Zwei Gründe, ein Eingriff:
            //
            // 1. Fokus (B-578): Aus dem Scrollbereich in einen darüberliegenden Inset-Layer zu
            //    navigieren ist auf tvOS nicht verlässlich steuerbar — zwei Anläufe über
            //    `focusSection` scheiterten (einmal Knopf unerreichbar, einmal Weg zurück ins
            //    Raster verschluckt). Im selben Scrollbereich ist der Sortier-Knopf schlicht ein
            //    normaler Nachbar der obersten Posterreihe.
            // 2. Fläche (B-579): Der Kopf scrollt beim Blättern weg und verschenkt keine Höhe
            //    mehr dauerhaft — der User will mindestens drei Posterreihen sehen.
            tvHeader
            #endif
            pageTitled(windowWidth: windowWidth, title: title) {
                LazyVGrid(columns: layout.gridItems, spacing: layout.spacing) {
                    ForEach(indexedChannels) { indexed in
                        card(
                            for: indexed.channel, size: size,
                            favorite: gridCardFavorite(badges, indexed.channel, favoriteIDs: favoriteIDs)
                        )
                            #if !os(tvOS)
                            // Nur Debug (`DesignMeasure`): Messmarke für den gehosteten Rastertest; in Release ein Durchreicher.
                            .designMeasured("poster-card.\(indexed.index)")
                            #endif
                            // Ein-Schuss-Nachladen (Muster `ChannelGroupScreen`): feuert genau EINMAL,
                            // wenn die aktuell letzte Karte im `LazyVGrid` entsteht — wird `channels`
                            // neu befüllt (`loadInitial`), verschwindet diese Karten-Identität, ihr
                            // `.task` wird automatisch abgebrochen (kein manueller Epochen-Zähler nötig).
                            .task {
                                guard indexed.index == channels.count - 1 else { return }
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
                // Das Poster-Raster bleibt eine zusammenhängende Fokusregion. Dadurch behält der
                // Fokus am rechten Reihenende einen Nachbarn im Raster statt in die Überlagerung zu
                // fallen; die A–Z-Leiste ist daneben eine eigene Fokussektion.
                .focusSection()
                #endif
                // B-724/B-745: Macht die Rasterzeilen für `.scrollPosition(id:)` unten adressierbar.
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
    func card(for channel: CachedChannelSnapshot, size: CGSize, favorite: GridCardFavorite) -> some View {
        // tvOS: eigene Fokus-Meta-Karte (Task 3, `+TVLayout.swift`); iOS byte-identisch.
        #if os(tvOS)
        tvCard(for: channel, size: size, favorite: favorite)
        #else
        ContentPosterCard(
            item: catalogItem(for: channel), width: size.width, height: size.height,
            showMeta: true,
            showsNewBadge: HeroNewBadgeDecision.isNew(addedAt: channel.newBadgeDate),
            // B-428/B-898 R2: Favoriten-Marke als deckende Fläche der Karte selbst (kein Material
            // je Zelle); der Zustand steht im Karten-Label.
            isFavorite: favorite.star,
            // B-783: Die Anbieter-Wertung aus der Katalogzeile — ohne Netz, ohne Nachschlag.
            ratingText: cardFaces[channel.id]?.rating,
            onSelect: { select(channel) },
            // B-753: Bleibt die Kachel leer, weil die Bildadresse nichts liefert, meldet sie das
            // — und erst dadurch oeffnet sich der TMDB-Ersatzweg fuer genau diesen Titel.
            onPosterUnavailable: { markPosterUnavailable($0, kind: $1, for: channel) }
        )
        // B-428: derselbe Langdruck-Toggle wie auf den Kanal-Zeilen (`ChannelGroupScreen`) —
        // iOS wie tvOS das etablierte Kontextmenü-Muster.
        .contextMenu {
            favoriteToggleButton(for: channel, favorite: favorite)
        }
        // Echtes On-Demand-Laden pro sichtbarer Karte (Muster altes `CatalogGridScreen`): Store-
        // Identität als Task-ID, initial sichtbare Zellen können VOR der Store-Erzeugung im
        // Body-`.task` rendern — ihr Ladeversuch liefe als No-op ins Leere und würde ohne
        // wechselnde ID nie wiederholt; so feuert er erneut, sobald der Store da ist.
        // B-753: Die Identitaet traegt jetzt zusaetzlich das WIRKSAME Anbieter-Poster (s.
        // `CardFaceHolds.loadIdentity(for:store:)`). Faellt es weg, weil es sich als unerreichbar erwies,
        // laeuft dieser Versuch von selbst erneut — diesmal mit offenem TMDB-Weg.
        .task(id: cardFaces.loadIdentity(for: channel, store: artworkStore)) {
            guard let artworkStore else { return }
            await cardFaces.load(channel, store: artworkStore)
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

    /// Breite, nach der Rand und Titel in Lade- und Leerzustand rechnen: die gemessene Fensterbreite. Vor der ersten
    /// Messung trägt die Size Class nur als Anfangswert, danach gilt allein die Breite (Muster der Kategorienlisten).
    #if !os(tvOS)
    var effectiveWindowWidth: CGFloat {
        GridMetrics.resolvedWindowWidth(measured: gridWidth, isRegularSizeClass: horizontalSizeClass == .regular)
    }
    #endif

    /// B-898 R7c: Lade- und Leerzustand zeigen **denselben Titel an derselben Stelle** wie das Raster (Plan 4, Zustände;
    /// Gegenstück zu `tvHeaderedState`). Wie im Raster nur, solange das Fenster am Kataloganfang beginnt.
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

// B-578: aus `CatalogGroupGridScreen.swift` hierher verschoben (Datei-Längen-Gate) —
// reine Verschiebung, unverändert.
/// Siehe `CatalogGroupGridScreen`-Typ-Doku — `id` kombiniert Fenster-
/// Position und `channel.id`, damit Duplikat-`streamID`s innerhalb derselben Seite keine
/// `ForEach`-ID-Kollision auslösen. Eigene Definition statt geteilt mit `ChannelGroupScreen`
/// (Muster dieses Datei-Paars: `loadEpoch`/`fetchPage` sind ebenfalls bewusst dupliziert statt
/// über eine gemeinsame Datei geteilt).
///
/// tvOS (Task 4, A–Z-Sprungleiste) trägt zusätzlich `absoluteOffset`: `index` bleibt die LOKALE
/// Fensterposition (Nachlade-Trigger oben unverändert), aber ein Rückwärts-Prepend
/// (`loadPrevious`) verschiebt sie für ALLE bereits gerenderten Zeilen — als alleinige `id`-Basis
/// gäbe das bei jedem Prepend eine ID-Kollision/-Neuzuordnung (Scroll-/Fokusverlust-Risiko).
///
/// `absoluteOffset` kommt NICHT mehr aus
/// `jumpWindow.baseOffset + index` (diese Formel driftet bei promo-haltigem Prepend ab, s.
/// `absoluteOffsets`-Doku in `CatalogGroupGridScreen`), sondern aus der parallelen
/// `absoluteOffsets`-Liste, die jeden Eintrag beim FETCH einmalig mit seinem wahren Katalog-Offset
/// versieht (`fetchPage`/`fetchPreviousPage`). Dieser Wert ändert sich nach Zuweisung nie wieder —
/// bleibt über beliebig viele nachfolgende Promo-haltige Prepends stabil.
/// `absoluteOffset` (aus `absoluteOffsets[index]`) bleibt über den Prepend hinweg stabil.
struct CatalogChannelIndexedRow: Identifiable {
    /// LOKALE Fensterposition — treibt weiterhin den Nachlade-Auslöser an der letzten Karte.
    let index: Int
    let channel: CachedChannelSnapshot
    /// Wahrer Katalog-Offset, beim Fetch einmalig zugewiesen und danach unveränderlich.
    let absoluteOffset: Int
    var id: String { "\(absoluteOffset)|\(channel.id)" }
}
