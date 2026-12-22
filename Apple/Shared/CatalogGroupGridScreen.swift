import SwiftUI
import SwiftData
import IPTVModels
import IPTVSync
import IPTVDesignSystem

/// Gepushtes Ziel EINER Filme-/Serien-Gruppe (B-410 Teil 2 —
/// User-Go für die Scope-Erweiterung): paginiertes Poster-Grid über `ChannelCacheRepository
/// .channels(sourceID:kind:groupTitle:limit:offset:)`, Fenster 150, Nachladen wenn die letzte
/// sichtbare Karte erscheint. Snapshot-basiert (`CachedChannelSnapshot`) statt
/// `@Query<CachedChannel>` — dasselbe Prinzip wie `ChannelGroupScreen` (Live-Kanal-Fenster).
/// Artwork bleibt cache-only (`RailArtworkStore`, TMDB-Opt-out-gebunden, unverändertes Verhalten
/// aus PR #28); tvOS behält die feste Spaltenzahl + `.borderless`-Fokus-Optik (B-208-Muster, aus
/// dem alten Ein-Ebenen-`CatalogGridScreen` übernommen). Detail-Routing (Serie/Xtream-VOD/
/// Direct-Play) über die geteilte `ChannelRouting`-Logik (inkl. des M3U-Serien-Guards).
///
/// **`ForEach`-Karten-Identität:** NICHT `CachedChannelSnapshot.id` direkt
/// — siehe `CatalogChannelIndexedRow`-Doku am Dateiende, identisches Muster wie `ChannelGroupScreen`.
///
/// B-533 ② (Task 3/4, T-007 file_length/type_body_length): mehrere Member unten sind bewusst
/// NICHT mehr `private` (kein eigener Kommentar je Member — SE-0169 bindet `private` an die
/// DATEI, nicht an den Typ) — gebraucht von `CatalogGroupGridScreen+CardActions.swift` und
/// `+Grid.swift` (reine Struktur-Verschiebung, alle Plattformen) UND `+TVLayout.swift` (tvOS-only,
/// A–Z-Sprungleiste: `jump(to:)`/`loadPrevious()` rufen das bestehende `fetchPage` wieder statt es
/// zu duplizieren). Muster `CatalogGridScreen.swift`. Modul-intern bleibt die Sichtbarkeit
/// unverändert (kein `public`).
struct CatalogGroupGridScreen: View {
    let sourceID: UUID
    let groupTitle: String?
    let kind: ChannelKind
    /// Gesamtzähler der Gruppe (B-533 ②, Task 3) — vom Aufrufer durchgereicht
    /// (`CatalogGroupRow.channelCount`), `nil` wenn er ihn nicht kennt (Home-Entdecken-Rail,
    /// `DiscoverGroupTarget` trägt keinen Zähler). Treibt NUR den tvOS-Header
    /// (`TVPosterGridChrome`/`CatalogGroupGridScreen+TVLayout.swift`) — kein neuer Count-Query,
    /// iOS bleibt unberührt (der Seitentitel zeigt ihn nicht).
    let channelCount: Int?

    /// Für Routing (Serie/Xtream-VOD → Detail-Seite) und den Player-Aufruf wird die volle
    /// `Source` gebraucht — Muster `ChannelGroupScreen`: per `@Query` nachgeladen statt über
    /// zwei Navigationsebenen als `@Model` durchgereicht.
    @Query private var matchingSources: [Source]
    /// Klein (nur Favoriten DIESES sourceID+kind), NICHT der Kanal-Bestand selbst —
    /// Muster `ChannelGroupScreen` (B-428: Toggle + Stern-Badge auf den Karten).
    @Query var favorites: [FavoriteChannel]

    @Environment(\.modelContext) var modelContext
    @Environment(ImportFlowController.self) private var importController
    @Environment(ArtworkLoaderProvider.self) var artworkLoaderProvider
    /// CINÉ-Redesign (B-460 Phase 3): warmer Neutral-Hintergrund statt System-Weiß/-Schwarz
    /// (Mockup 3b/3c) — nur auf diesem Poster-Grid gesetzt, siehe Datei-Doc.
    @Environment(\.colorScheme) var colorScheme
    @State var channels: [CachedChannelSnapshot] = []
    @State var isLoadingInitial = true
    @State var isLoadingMore = false
    @State var reachedEnd = false
    /// B-633: Ein Abfragefehler ist kein Katalogende. Das Flag beendet ausschließlich den
    /// Promo-Skip-Lauf dieser Auslösung; ein späterer Nachlade-Auslöser darf erneut versuchen.
    @State var lastLoadFailed = false
    @State var offset = 0
    @State var artworkStore: RailArtworkStore?
    /// B-972: Plakat und Wertung, die eine Karte einmal gezeigt hat, bleiben während des Besuchs stehen.
    @State var cardFaces = CardFaceHolds()
    #if os(tvOS)
    /// Cache-only-Meta der sichtbaren Fokus-Karten (B-538). Bleibt strikt vom Pagination-Zustand
    /// getrennt, damit Metadaten-Abfragen niemals den B-524-Ladepfad beeinflussen.
    @State var focusPosterMetadataStore: TVFocusPosterMetadataStore?
    #endif
    @State var selectedChannel: CachedChannelSnapshot?
    /// Wert-Ziele (B-421/B-425-Fund, seit B-432 geteilt in `ChannelRouting.swift`) —
    /// Schleifen-Doku an `routedCardSelection`.
    @State var seriesTarget: ChannelDetailTarget?
    @State var movieTarget: ChannelDetailTarget?
    /// Lade-Generation (Muster `ImportFlowController.runEpoch`/
    /// `ChannelGroupScreen`, B-211): identische Pagination-Struktur wie `ChannelGroupScreen`,
    /// dieselbe Stale-Async-Lücke — siehe dortiger Kommentar.
    @State var loadEpoch = 0
    /// B-524: Stand des `ImportFlowController.completionCount` beim letzten Laden
    /// (`-1` = noch nie geladen). Bleibt über Push/Pop erhalten. Beim Zurückkommen wird nur neu
    /// geladen, wenn seither ein Import fertig wurde — sonst bleibt die Liste (und der Scroll) stehen.
    @State var loadedCompletionCount = -1
    /// B-439: Sortierwahl, geräte-lokal je Kind (`sortOrder.vod`/`sortOrder.series`) — im `init`
    /// aus `kind` verschlüsselt, da `@AppStorage` einen Schlüssel zur Konstruktionszeit braucht.
    @AppStorage var sortRaw: String
    /// B-908 P6-8a-2: Zustand der titelweiten Abzeichen (nur bei offenem Schreib-Tor), Sperrstand und Wecker für Schalter und (Debug) Lese-Tor.
    @State var gridFavorites = GridTitleFavoritesModel()
    @Environment(ParentalControlModel.self) var parentalControl
    @AppStorage(TitleGroupingUserSetting.key) var observedGroupingSwitch = TitleGroupingUserSetting.defaultValue
    #if DEBUG
    @AppStorage(TitleGroupingReadGate.debugKey) var observedDebugGate: Bool?
    #endif

    var sort: CatalogSortOrder { CatalogSortOrder(rawValue: sortRaw) ?? .nameAsc }

    let pageSize = 150

    // B-745: Der Sprung-Zustand ist nicht mehr auf tvOS beschränkt — die iOS-Leiste braucht
    // dieselbe Buchhaltung. Auf iOS ruft heute noch nichts `jump(to:)` auf; die Felder liegen
    // brach, ohne Verhalten zu ändern. Die Leiste selbst bleibt plattformspezifisch.
    /// A–Z-Sprungleiste: Fenster-Zustand, s. `JumpWindowState`-Doku.
    @State var jumpWindow = JumpWindowState()
    /// Sichtbarkeits-Tracking EIGENständig statt Teil von
    /// `jumpWindow`, s. `JumpVisibilityTracker`-Doku — Karten-Appear/Disappear dürfen nicht den
    /// ganzen Screen-`body` (und `indexedChannels`) mitreißen.
    @State var jumpVisibilityTracker = JumpVisibilityTracker()
    /// Wahrer Katalog-Offset je Eintrag in `channels`, 1:1
    /// parallel zu `channels` gepflegt (`fetchPage`/`fetchPreviousPage` in `+Jump.swift`) —
    /// Grundlage der `ForEach`-`id` in `CatalogChannelIndexedRow`. `baseOffset + localIndex` reicht
    /// NICHT: Promo-Filterung (`ChannelTitleFilter`) lässt `visible.count` einer Seite von der
    /// angefragten Zeilenzahl abweichen, wodurch diese Formel bei einem späteren Rückwärts-Prepend
    /// für ALLE bereits gerenderten Zeilen den falschen Offset liefert (Szenario: Sprung „M"@5000,
    /// `loadPrevious` holt [4850,5000) mit 2 Promo-Titeln → nur 148 sichtbar → `baseOffset(4850) +
    /// localIndex` würde für jede bereits gerenderte Karte um 2 danebenliegen). `absoluteOffsets`
    /// trägt den Offset dagegen EINMALIG, beim Fetch zugewiesen, und bleibt danach unverändert.
    @State var absoluteOffsets: [Int] = []
    /// Epoche, für die `absoluteOffsets` zuletzt zurückgesetzt wurde (Muster `loadEpoch`) — erkennt
    /// in `fetchPage`, ob ein NEUER `loadInitial()`/`jump(to:)`-Zyklus begonnen hat, ohne dass
    /// `loadInitial()` selbst (B-524-Vertrag) angefasst werden muss.
    @State var absoluteOffsetsEpoch = -1
    /// B-724: Zeile, an der die ScrollView nach einem Buchstaben-Sprung ausgerichtet wird —
    /// `CatalogChannelIndexedRow.id` der Ankerzeile, gesetzt von `jump(to:)` in `+Jump.swift`.
    ///
    /// Die Bindung ist bewusst ZWEIWEGIG: `.scrollPosition(id:)` schreibt beim Scrollen die
    /// tatsächliche Position des Nutzers zurück. Das ist keine Nebenwirkung, sondern nötig — sonst
    /// zöge ein späteres Rückwärts-Nachladen die Ansicht zurück auf das alte Sprungziel, obwohl
    /// der Nutzer längst woanders steht. Am Simulator belegt (2026-08-27): Nach einer
    /// Fokusbewegung wechselte der Wert von der Zielzeile auf die tatsächlich oberste.
    @State var jumpAnchorID: String?
    /// B-745: Entscheidet mit, ob die Sprungleiste erscheint — bei den
    /// Barrierefreiheits-Schriftgrößen weicht sie einem einzelnen VoiceOver-Bedienelement
    /// (Nutzerentscheid „wie das System es macht", s. `AlphabetJumpRailVisibility`).
    @Environment(\.dynamicTypeSize) var dynamicTypeSize
    /// Gemessene Breite des Fensters (B-898 R7c): Der Seitentitel in Lade- und Leerzustand steht auf derselben Randlinie
    /// wie die erste Spalte. Ändert sich nur mit der Fensterbreite, nie beim Scrollen.
    @State var gridWidth: CGFloat = 0
    #if !os(tvOS)
    @Environment(\.horizontalSizeClass) var horizontalSizeClass
    #endif

    #if os(tvOS)
    // B-533 ② Task 3 (Spec 7c/8f): 7 Spalten; B-898 R2: Abstand 40 und Rand 80 aus dem Raster
    // (`GridMetrics`, Plan 4.2) statt 22 — Kartengröße bleibt dynamisch aus der Bühnenbreite
    // berechnet, s. `cardSize(for:)`.
    static let gridColumnsCount = 7
    static let gridSpacing: CGFloat = GridMetrics(windowWidth: 1_920, isTV: true).columnGap
    static let gridEdgePadding: CGFloat = GridMetrics(windowWidth: 1_920, isTV: true).margin
    #else
    // B-815: Spaltenzahl und Kartenmaß aus `CatalogPosterGridLayout` (Fensterbreite, gerade
    // Spalten auf Duo/iPad). Phone bleibt bei 3 Spalten — kein Idiom-Zweig.
    /// Rückwärtskompatibel für Aufrufer, die eine feste Zahl erwarten (tvOS-Übersicht o. Ä.) —
    /// iOS-Raster liest die Breite live; dieser Wert ist nur der Phone-Default.
    static let gridColumnsCount = 3
    #endif

    /// Das Poster-Raster der Fensterbreite (B-898 R2, Plan 4.2/4.3): Spalten, Abstand, Rand und
    /// Kartengröße aus **einer** Rechnung. Beide Plattformen und beide Raster-Screens (Filme und
    /// Serien) lesen sie hier.
    ///
    /// `reservesJumpRail` (B-898 R7e, N4): Film- und Serien-Raster auf dem Apple TV reservieren rechts immer die Spur
    /// der Sprungleiste (`AlphabetRailMetrics.reservedLane`); Favoriten und Reihen-Übersicht haben keine Leiste und
    /// rechnen ohne. Auf iPhone und iPad sitzt die Leiste im Rand, dort gibt es keine Spur.
    static func gridLayout(for totalWidth: CGFloat, reservesJumpRail: Bool = false) -> PosterGridLayout {
        #if os(tvOS)
        PosterGridLayout(
            windowWidth: totalWidth, isTV: true,
            trailingReserve: reservesJumpRail ? AlphabetRailMetrics(windowWidth: totalWidth, isTV: true).reservedLane : 0
        )
        #else
        PosterGridLayout(windowWidth: totalWidth)
        #endif
    }

    /// Kartengröße — 2:3-Seitenverhältnis. iOS: Breite steuert Spaltenzahl (B-815). tvOS: feste
    /// 7 Spalten wie bisher.
    func cardSize(for totalWidth: CGFloat) -> CGSize {
        Self.cardSize(for: totalWidth, reservesJumpRail: true)
    }

    /// Statische Fassung (B-588): Die Weiterschauen-/Favoriten-Übersicht soll exakt dasselbe
    /// Raster zeigen und rechnet deshalb mit DIESER Formel und DIESEN Konstanten, statt sie zu
    /// duplizieren — eine Wahrheit, kein Auseinanderdriften.
    static func cardSize(for totalWidth: CGFloat, reservesJumpRail: Bool = false) -> CGSize {
        let width = max(gridLayout(for: totalWidth, reservesJumpRail: reservesJumpRail).cardSize.width, 80)
        return CGSize(width: width, height: width * 3 / 2)
    }

    // B-440 „Quelle = Space": kein quellübergreifendes Profil-Aggregat mehr — `sourceID` (bereits
    // das explizite Scope-Argument dieses Screens) reicht als Filter.
    init(sourceID: UUID, groupTitle: String?, kind: ChannelKind, channelCount: Int? = nil) {
        self.sourceID = sourceID
        self.groupTitle = groupTitle
        self.kind = kind
        self.channelCount = channelCount
        _matchingSources = Query(filter: #Predicate<Source> { $0.id == sourceID })
        let kindRaw = kind.rawValue
        _favorites = Query(
            filter: #Predicate<FavoriteChannel> {
                $0.sourceID == sourceID && $0.kindRawValue == kindRaw
            }
        )
        _sortRaw = AppStorage(wrappedValue: CatalogSortOrder.nameAsc.rawValue, "sortOrder.\(kindRaw)")
    }

    var favoriteStreamIDs: Set<String> {
        Set(favorites.map(\.channelStreamID))
    }

    var source: Source? { matchingSources.first }
    var sourceName: String { source?.displayName ?? "" }

    var navigationTitleText: String {
        groupTitle ?? String(localized: "Ohne Gruppe")
    }

    /// B-876 PR 6: Tor in der Zielansicht — eine gesperrte Kategorie zeigt statt ihres Inhalts nur
    /// „Gesperrt". Jeder Einstieg (Kategorieliste, Rail-Kopf, Deep Link) läuft hier durch.
    var body: some View {
        ParentalTargetGate(target: .group(
            HiddenGroupKey(sourceID: sourceID, kind: kind, groupTitle: groupTitle)
        )) { isCovered in unlockedBody(isCovered: isCovered) }
    }

    /// Lade-, Leer- und Rasterzustand der freigegebenen Sicht (`title`: der gerade geltende Gruppenname).
    @ViewBuilder
    private func unlockedContent(title shownTitle: String) -> some View {
        Group {
            if isLoadingInitial {
                // B-578: Kopfzeile bleibt auch ohne Rasterzeilen stehen (s. `tvHeaderedState`).
                titledState(title: shownTitle) { tvHeaderedState { ProgressView() } }
            } else if channels.isEmpty {
                titledState(title: shownTitle) {
                    tvHeaderedState {
                        ContentUnavailableView {
                            Label(emptyTitle, systemImage: "film.stack")
                        } description: {
                            Text("Diese Gruppe enthält keine Inhalte mehr.")
                        }
                    }
                }
            } else {
                grid(title: shownTitle)
            }
        }
        // B-898 R7e: Rand 80 ab Fensterkante (Begründung am Modifier), gemeinsam für Raster und Zustände.
        .tvCanvasEdges()
    }

    /// `isCovered`: Das Tor hält den Inhalt nach einer neuen Sperre bis zum Ergebnis der Prüfung verdeckt weiter
    /// gerendert. Der Gruppenname — sichtbar wie semantisch — gilt dann nicht: Die Abdeckung
    /// verbirgt nur das Bild, `navigationTitle` ginge sonst weiter an VoiceOver und das Rücksprung-Menü.
    /// Wie bei der gesperrten Kategorie steht dann kein Name (leer); nur der **Wert** wechselt, nie der Aufbau.
    @ViewBuilder
    func unlockedBody(isCovered: Bool) -> some View {
        let shownTitle = isCovered ? "" : navigationTitleText
        unlockedContent(title: shownTitle)
        // B-898 R7c: Der Gruppenname ist die erste Zeile des scrollenden Inhalts (`gridScrollContent`) und
        // steht — wie `navigationTitle` unten — ausschließlich in `unlockedBody`, also nie bei geschlossener
        // Sperre. tvOS ersetzt ihn durch `TVPosterGridChrome` (Task 3, `+TVLayout.swift`).
        // B-578/B-579: tvOS-Kopfzeile sitzt in `gridScrollContent` (Begründung dort).
        #if !os(tvOS)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { gridWidth = $0 }
        #endif
        // Warmer Neutral-Hintergrund (Mockup 3b/3c) statt System-Weiß/-Schwarz.
        .background(DesignTokens.background(for: colorScheme))
        #if os(tvOS)
        .navigationTitle("")
        #else
        // Die Leiste zeichnet keinen Titel (`hidesNavigationBarTitle`); der Gruppenname bleibt dem System für VoiceOver
        // und das Rücksprung-Menü erhalten — und fällt mit dem Tor weg.
        .leinwandPageBar(verbatim: shownTitle)
        #endif
        // Sortier-Button rendert als Liquid-Glass-Icon-Kreis (iOS-26-Toolbar-Standard) — optisch
        // bereits die Mockup-Vorgabe, Funktion unverändert (User-Entscheid Punkt 3).
        // Auf tvOS unterdrückt, weil `+TVLayout.swift` dasselbe `sortMenu` bereits IN
        // den 60-pt-Glaskreis von `TVPosterGridChrome` hängt (Task 3) — ohne dieses Gate zeigte
        // tvOS zwei fokussierbare Sortier-Controls (Toolbar-Button UND Header-Kreis).
        #if !os(tvOS)
        // B-815: Sortieren bleibt bei schmalen vertikalen Bars möglichst in der Leiste.
        .toolbar {
            ToolbarItem(placement: .primaryAction) { sortMenu }
                .duoVisibilityPriority(.high)
        }
        #endif
        .gridTitleFavoritesRun(model: gridFavorites, wake: gridFavoritesKey, input: { gridFavoritesInput })
        .channelPlayerPresenter(selectedChannel: $selectedChannel, source: { _ in source })
        // Reiner Wert-Zugriff — KEINE Query-/Model-Reads in den Destinations (B-432:
        // geteilte Wert-Ziel-Modifier, siehe `ChannelRouting.swift`).
        .seriesDetailDestination(target: $seriesTarget)
        .movieDetailDestination(target: $movieTarget)
        .task {
            if artworkStore == nil {
                artworkStore = artworkLoaderProvider.sharedArtworkStore
            }
            #if os(tvOS)
            if focusPosterMetadataStore == nil {
                focusPosterMetadataStore = TVFocusPosterMetadataStore(
                    container: modelContext.container, loader: artworkLoaderProvider.loader
                )
            }
            #endif
        }
        // B-524: Ein `.task(id:)` startet beim erneuten Erscheinen (Swipe-back aus
        // dem Detail) neu und würde die Liste leeren → Scroll springt hoch. Deshalb laden wir beim
        // Erscheinen NUR, wenn seit dem letzten Laden ein Import fertig wurde (`completionCount`) —
        // das fängt auch einen Import ab, der lief, WÄHREND der Grid hinter dem Detail lag. Bloßes
        // Zurückkommen ohne Import lädt nicht neu → Scroll bleibt.
        .task {
            guard !importController.isPresented,
                  loadedCompletionCount != importController.completionCount else { return }
            loadedCompletionCount = importController.completionCount
            await loadInitial()
        }
        .onChange(of: sortRaw) { _, _ in Task { await loadInitial() } }
        // Import fertig, WÄHREND der Grid sichtbar ist → sofort neu laden.
        .onChange(of: importController.completionCount) { _, count in
            loadedCompletionCount = count
            Task { await loadInitial() }
        }
        // A–Z-Sprungleiste: `syncJumpStateAfterLoad` unterscheidet echtes `loadInitial()` von
        // einem Sprung-Tap (der `isLoadingInitial` ebenfalls kurz durchläuft) — s. dort.
        // Seit B-745 auf beiden Plattformen: Ohne diesen Anstoß würde der Buchstaben-Index auf iOS
        // nie gebaut, und die Leiste bliebe dauerhaft leer.
        .onChange(of: isLoadingInitial) { _, isLoading in
            guard !isLoading else { return }
            syncJumpStateAfterLoad()
        }
    }

    // MARK: - Laden (gedeckelt, DB-seitig gefiltert)

    private func loadInitial() async {
        loadEpoch += 1
        let epoch = loadEpoch
        isLoadingInitial = true
        // Ein zu diesem Zeitpunkt noch laufender `loadMore()` gehört zu einer ÄLTEREN Epoche —
        // sein `fetchPage` wird die neuen Zustände unten nicht mehr anfassen (Epochen-Guard dort),
        // würde `isLoadingMore` aber ohne diesen Reset auf `true` hängen lassen.
        isLoadingMore = false
        channels = []
        cardFaces.reset()
        offset = 0
        reachedEnd = false
        lastLoadFailed = false
        await fetchPage(epoch: epoch)
        guard epoch == loadEpoch else { return }
        isLoadingInitial = false
    }

    func loadMore() async {
        guard !isLoadingMore, !reachedEnd else { return }
        let epoch = loadEpoch
        isLoadingMore = true
        await fetchPage(epoch: epoch)
        guard epoch == loadEpoch else { return }
        isLoadingMore = false
    }

    func fetchPage(epoch: Int) async {
        let container = modelContext.container
        let sourceID = sourceID
        let kind = kind
        let groupTitle = groupTitle
        let pageSize = pageSize
        let sort = sort
        // Ein neuer Lauf muss einen vorigen, vorübergehenden Fehler vergessen, damit der nächste
        // Nachlade-Auslöser tatsächlich einen neuen Versuch starten kann (B-633).
        lastLoadFailed = false
        // Neuer Lade-Zyklus (`loadInitial()`/`jump(to:)`, beide erhöhen
        // `loadEpoch`) → Offset-Liste zurücksetzen, rein über den Epochen-Wechsel erkannt, OHNE
        // `loadInitial()` selbst anzufassen (B-524-Vertrag) — s. `absoluteOffsetsEpoch`-Doku.
        if absoluteOffsetsEpoch != epoch {
            absoluteOffsets = []
            absoluteOffsetsEpoch = epoch
        }
        // B-513: reine Promo-Seiten überspringen, bis sichtbare Titel
        // oder EOF — kein künstliches Scan-Limit, sonst wirkt eine Gruppe leer.
        while !lastLoadFailed {
            let pageOffset = offset
            let result = try? await CatalogBackgroundRead.cache(container) {
                try await $0.channels(
                    sourceID: sourceID, kind: kind, groupTitle: groupTitle,
                    limit: pageSize, offset: pageOffset, sort: sort
                )
            }
            // Epochen-Guard NACH dem `await`, VOR jeder Zustands-Mutation
            // (Muster `ChannelGroupScreen`): ist inzwischen ein `loadInitial()` (Refresh nach
            // Import-Ende) dazwischengekommen, gehört dieses Ergebnis zu einer bereits verworfenen
            // Ladung — anwenden würde die frisch resetteten `channels` mit einer Vor-Refresh-Seite
            // vermischen/verdoppeln.
            guard epoch == loadEpoch else { return }
            guard let page = result else {
                // Ein Fehler ist kein Seitenende. Ohne eigenes Abbruchmerkmal würde die
                // Promo-Skip-Schleife dieselbe fehlerhafte Abfrage sofort wiederholen.
                lastLoadFailed = true
                continue
            }
            let visible = page.filter { ChannelTitleFilter.isVisibleChannelTitle($0.name) }
            await cardFaces.hold(visible, store: artworkLoaderProvider.sharedArtworkStore) { epoch == loadEpoch }
            guard epoch == loadEpoch else { return }
            offset += page.count
            channels.append(contentsOf: visible)
            // Wahren Katalog-Offset je sichtbarer Zeile VOR dem Filter enumerieren — Promo-
            // Lücken dürfen die Zuordnung nicht verschieben (s. `absoluteOffsets`-Typ-Doku).
            absoluteOffsets.append(contentsOf: page.enumerated().compactMap { raw in
                ChannelTitleFilter.isVisibleChannelTitle(raw.element.name) ? pageOffset + raw.offset : nil
            })
            if page.count < pageSize {
                reachedEnd = true
                return
            }
            if !visible.isEmpty {
                return
            }
        }
    }

    private var emptyTitle: LocalizedStringKey {
        kind == .series ? "Keine Serien" : "Keine Filme"
    }
}
