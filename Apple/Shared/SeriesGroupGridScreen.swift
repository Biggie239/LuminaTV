import SwiftUI
import SwiftData
import IPTVModels
import IPTVSync
import IPTVDesignSystem

/// Gepushtes Ziel EINER M3U-Serien-Gruppe (B-425): paginiertes Poster-Grid über das
/// Serien-VERZEICHNIS (`ChannelCacheRepository.series(sourceID:groupTitle:limit:offset:)`) —
/// eine Karte pro SERIE statt pro Episode; Tap öffnet die `M3USeriesDetailScreen`
/// (Staffeln/Episoden aus der Playlist). Struktur-Zwilling von `CatalogGroupGridScreen`
/// (Fenster 150, Lade-Epochen, Import-Gating, tvOS-Fokus-Spalten) — bewusst eigene Datei wie
/// beim `ChannelGroupScreen`-Paar, statt den Kanal-Grid um einen zweiten Zeilentyp aufzubohren.
/// Xtream-Serien-Gruppen bleiben beim Kanal-Grid (dort ist 1 Zeile = 1 Serie bereits gegeben).
///
/// B-533 ② (Task 3/4, T-007 type_body_length): mehrere Member unten sind bewusst NICHT mehr
/// `private` (kein eigener Kommentar je Member — SE-0169 bindet `private` an die DATEI, nicht an
/// den Typ) — gebraucht von `SeriesGroupGridScreen+CardActions.swift` und `+Grid.swift` (reine
/// Struktur-Verschiebung, alle Plattformen) UND `+TVLayout.swift` (tvOS-only, A–Z-Sprungleiste:
/// `jump(to:)`/`loadPrevious()` rufen das bestehende `fetchPage` wieder statt es zu duplizieren).
/// Muster `CatalogGroupGridScreen.swift`. Modul-intern bleibt die Sichtbarkeit unverändert (kein
/// `public`).
struct SeriesGroupGridScreen: View {
    let sourceID: UUID
    let groupTitle: String?
    /// Gesamtzähler der Gruppe (B-533 ②, Task 3) — vom Aufrufer durchgereicht
    /// (`CatalogGroupRow.channelCount`), `nil` wenn er ihn nicht kennt (Home-Entdecken-Rail,
    /// `DiscoverGroupTarget` trägt keinen Zähler). Treibt NUR den tvOS-Header, s.
    /// `CatalogGroupGridScreen.channelCount`-Doku.
    let channelCount: Int?

    /// Für die Detailseite (Playback braucht die Quelle) — Muster `CatalogGroupGridScreen`.
    @Query private var matchingSources: [Source]
    /// B-463: Serienfavoriten dieser Quelle UND Gruppe — treibt Badge + Kontextmenü live
    /// (Toggle wie CloudKit-Sync), Muster `CatalogGroupGridScreen.favorites`.
    @Query var seriesFavorites: [FavoriteChannel]

    @Environment(\.modelContext) var modelContext
    @Environment(ImportFlowController.self) private var importController
    @Environment(ArtworkLoaderProvider.self) var artworkLoaderProvider
    /// CINÉ-Redesign (B-460 Phase 3): warmer Neutral-Hintergrund statt System-Weiß/-Schwarz
    /// (Mockup 3b/3c) — Muster `CatalogGroupGridScreen`. Nicht mehr `private` (Task 3, s. Typ-Doku):
    /// `+TVLayout.swift` braucht ihn für den tvOS-Header.
    @Environment(\.colorScheme) var colorScheme
    @State var seriesRows: [CachedSeriesSnapshot] = []
    @State var isLoadingInitial = true
    @State var isLoadingMore = false
    @State var reachedEnd = false
    @State var offset = 0
    // Nicht mehr `private` (Task 3, s. Typ-Doku): `+TVLayout.swift` lädt Artwork für tvOS-Karten.
    @State var artworkStore: RailArtworkStore?
    /// B-972: wie im Film-Raster.
    @State var cardFaces = CardFaceHolds()
    #if os(tvOS)
    /// Cache-only-Meta der sichtbaren Fokus-Karten (B-538), getrennt vom paginierten Gridzustand.
    @State var focusPosterMetadataStore: TVFocusPosterMetadataStore?
    #endif
    /// Karten sind selbst Buttons (`ContentPosterCard`) — state-getriebene Navigation statt
    /// `NavigationLink`-Verschachtelung (siehe `routedCardSelection`-Doku in `ChannelRouting`).
    /// Das Ziel trägt den Quellen-SNAPSHOT als Wert (beim Tap einmalig gebaut): die Destination-
    /// Closure darf weder `@Query` noch `@Model` anfassen — genau das trieb hier eine endlose
    /// Invalidierungs-Schleife (Body-Eval → Source-Zugriff in der Destination → SwiftData-
    /// Invalidierung → `@self changed` → Body-Eval, empirisch via `_printChanges`, 100 % CPU).
    @State var seriesTarget: SeriesDetailTarget?
    /// Lade-Generation (Muster `CatalogGroupGridScreen`/`ChannelGroupScreen`, B-211-Klasse).
    @State var loadEpoch = 0
    /// B-524: Stand des `ImportFlowController.completionCount` beim letzten Laden
    /// (`-1` = noch nie geladen). Bleibt über Push/Pop. Beim Zurückkommen wird nur neu geladen, wenn
    /// seither ein Import fertig wurde — sonst bleibt die Liste (und der Scroll) stehen.
    @State var loadedCompletionCount = -1
    /// B-439: Sortierwahl, geräte-lokal — dieselbe Serien-Wahl wie im Xtream-Grid (`sortOrder.series`).
    @AppStorage("sortOrder.series") var sortRaw = CatalogSortOrder.nameAsc.rawValue
    /// B-908 P6-8a-2: Zustand der titelweiten Abzeichen (nur bei offenem Schreib-Tor), Sperrstand und Wecker für Schalter und (Debug) Lese-Tor.
    @State var gridFavorites = GridTitleFavoritesModel()
    @Environment(ParentalControlModel.self) var parentalControl
    @AppStorage(TitleGroupingUserSetting.key) var observedGroupingSwitch = TitleGroupingUserSetting.defaultValue
    #if DEBUG
    @AppStorage(TitleGroupingReadGate.debugKey) var observedDebugGate: Bool?
    #endif

    // Nicht mehr `private` (Task 3, s. Typ-Doku): `+TVLayout.swift` baut den Sortier-Text im
    // tvOS-Header.
    var sort: CatalogSortOrder { CatalogSortOrder(rawValue: sortRaw) ?? .nameAsc }

    let pageSize = 150

    // B-745: nicht mehr auf tvOS beschränkt — Begründung im Filme-Zwilling.
    /// A–Z-Sprungleiste: Fenster-Zustand, s. `JumpWindowState`-Doku.
    @State var jumpWindow = JumpWindowState()
    /// Sichtbarkeits-Tracking EIGENständig statt Teil von
    /// `jumpWindow`, s. `JumpVisibilityTracker`-Doku — Karten-Appear/Disappear dürfen nicht den
    /// ganzen Screen-`body` (und `indexedRows`) mitreißen.
    @State var jumpVisibilityTracker = JumpVisibilityTracker()
    /// B-724: Zeile, an der die ScrollView nach einem Buchstaben-Sprung ausgerichtet wird —
    /// `IndexedSeriesRow.id` der Ankerzeile. Zweiwegig, Begründung im Filme-Zwilling
    /// (`CatalogGroupGridScreen.jumpAnchorID`).
    @State var jumpAnchorID: String?
    /// B-745: Entscheidet mit, ob die Sprungleiste erscheint — bei den
    /// Barrierefreiheits-Schriftgrößen weicht sie einem einzelnen VoiceOver-Bedienelement
    /// (Nutzerentscheid „wie das System es macht", s. `AlphabetJumpRailVisibility`).
    @Environment(\.dynamicTypeSize) var dynamicTypeSize

    // Spalten-/Kartengrößen-Muster: `CatalogGroupGridScreen`-Struktur-Zwilling (Datei-Doc oben).
    // B-898 R2: Spaltenzahl, Abstand, Rand und Kartengröße kommen aus derselben Rechnung wie das
    // Filme-Raster (`CatalogGroupGridScreen.gridLayout(for:)`, Plan 4.2/4.3) — eine Wahrheit, kein
    // Zwilling mehr. Frühere Notizen: B-533 ② Task 3 (Spec 7c/8f, 7 Spalten auf dem Apple TV) und
    // B-815 (Fensterbreiten-Logik auf iPhone und iPad).
    /// Gemessene Breite des Fensters (B-898 R7c): Der Seitentitel in Lade- und Leerzustand steht auf derselben Randlinie
    /// wie die erste Spalte. Ändert sich nur mit der Fensterbreite, nie beim Scrollen.
    @State var gridWidth: CGFloat = 0
    #if !os(tvOS)
    @Environment(\.horizontalSizeClass) var horizontalSizeClass
    #endif

    func cardSize(for totalWidth: CGFloat) -> CGSize {
        CatalogGroupGridScreen.cardSize(for: totalWidth, reservesJumpRail: true)
    }

    init(sourceID: UUID, groupTitle: String?, channelCount: Int? = nil) {
        self.sourceID = sourceID
        self.groupTitle = groupTitle
        self.channelCount = channelCount
        _matchingSources = Query(filter: #Predicate<Source> { $0.id == sourceID })
        let kindRaw = ChannelKind.series.rawValue
        // Query über die Quelle, Gruppen-Fold in Swift (`favoriteSeriesKeys`) — eine vierte
        // Predicate-Bedingung sprengt den Type-Checker (Muster `SeriesDirectory.fetchEpisodes`);
        // Favoriten sind Nutzer-Auswahl, die Menge bleibt klein.
        _seriesFavorites = Query(filter: #Predicate<FavoriteChannel> {
            $0.sourceID == sourceID && $0.kindRawValue == kindRaw && $0.seriesKey != nil
        })
    }

    // Nicht mehr `private` (Task 3, s. Typ-Doku): `+TVLayout.swift` baut denselben Quellen-Snapshot
    // fürs Serien-Ziel.
    var source: Source? { matchingSources.first }
    var sourceName: String { source?.displayName ?? "" }

    /// Favorisierte Serienschlüssel dieser Gruppe — Gruppen-Fold in Swift:
    /// nil-Bucket inkl. `""`-Alt-Zeilen, dieselbe Regel wie Repository/Verzeichnis.
    /// Nicht mehr `private` (Task 3, s. Typ-Doku): `+TVLayout.swift` braucht den Favoriten-Status
    /// für die tvOS-Karte.
    var favoriteSeriesKeys: Set<String> {
        let group = FavoriteRepository.foldedSeriesGroup(groupTitle)
        return Set(seriesFavorites.compactMap { favorite in
            FavoriteRepository.foldedSeriesGroup(favorite.seriesGroupTitle) == group
                ? favorite.seriesKey : nil
        })
    }

    // Nicht mehr `private` (Task 3, s. Typ-Doku): `+TVLayout.swift` braucht den Titel für
    // `TVPosterGridChrome`.
    var navigationTitleText: String {
        groupTitle ?? String(localized: "Ohne Gruppe")
    }

    /// B-876 PR 6: Tor in der Zielansicht — eine gesperrte Kategorie zeigt statt ihres Inhalts nur
    /// „Gesperrt". Jeder Einstieg (Kategorieliste, Rail-Kopf, Deep Link) läuft hier durch.
    var body: some View {
        ParentalTargetGate(target: .group(
            HiddenGroupKey(sourceID: sourceID, kind: .series, groupTitle: groupTitle)
        )) { isCovered in unlockedBody(isCovered: isCovered) }
    }

    /// Lade-, Leer- und Rasterzustand der freigegebenen Sicht (`title`: der gerade geltende Gruppenname).
    @ViewBuilder
    private func unlockedContent(title shownTitle: String) -> some View {
        Group {
            if isLoadingInitial {
                // B-578: Kopfzeile bleibt auch ohne Rasterzeilen stehen (s. `tvHeaderedState`).
                titledState(title: shownTitle) { tvHeaderedState { ProgressView() } }
            } else if seriesRows.isEmpty {
                titledState(title: shownTitle) {
                    tvHeaderedState {
                        ContentUnavailableView {
                            Label("Keine Serien", systemImage: "film.stack")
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
        // B-898 R7c: Der Gruppenname ist die erste Zeile des scrollenden Inhalts und steht — wie `navigationTitle`
        // unten — ausschließlich in `unlockedBody`, also nie bei geschlossener Sperre (Muster `CatalogGroupGridScreen`).
        // B-533 ② Task 3: tvOS ersetzt ihn durch `TVPosterGridChrome`.
        // B-578/B-579: tvOS rendert die Kopfzeile innerhalb des Scrollbereichs.
        #if !os(tvOS)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { gridWidth = $0 }
        #endif
        .background(DesignTokens.background(for: colorScheme))
        #if os(tvOS)
        .navigationTitle("")
        #else
        // Die Leiste zeichnet keinen Titel (`hidesNavigationBarTitle`); der Name bleibt für VoiceOver und das
        // Rücksprung-Menü erhalten — und fällt mit dem Tor weg.
        .leinwandPageBar(verbatim: shownTitle)
        #endif
        // Auf tvOS unterdrückt — `+TVLayout.swift` hängt dasselbe
        // `sortMenu` bereits IN den 60-pt-Glaskreis von `TVPosterGridChrome` (Task 3), ein
        // zusätzlicher Toolbar-Button ergäbe zwei fokussierbare Sortier-Controls.
        #if !os(tvOS)
        // B-815: Sortieren bleibt bei schmalen vertikalen Bars möglichst in der Leiste.
        .toolbar {
            ToolbarItem(placement: .primaryAction) { sortMenu }
                .duoVisibilityPriority(.high)
        }
        #endif
        .gridTitleFavoritesRun(model: gridFavorites, wake: gridFavoritesKey, input: { gridFavoritesInput })
        // Reiner Wert-Zugriff — KEINE Query-/Model-Reads hier (siehe `seriesTarget`-Doku).
        .navigationDestination(item: $seriesTarget) { target in
            M3USeriesDetailEntry(series: target.series, source: target.source)
        }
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
        // B-524: Laden beim Erscheinen NUR, wenn seit dem letzten Laden ein Import
        // fertig wurde (`completionCount`) — fängt auch einen Import ab, der lief, WÄHREND der Grid
        // hinter dem Detail lag. Bloßes Zurückkommen ohne Import lädt nicht neu → Scroll bleibt.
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

    /// Toolbar-Sortier-Menü (B-439, Muster `CatalogGroupGridScreen.sortMenu`) — `Button`-Zeilen
    /// statt `Picker` (tvOS-27-Leerseiten-Klasse B-416), Häkchen markiert die aktive Wahl. Nicht
    /// mehr `private` (Task 3, s. Typ-Doku): `+TVLayout.swift` hängt dasselbe Menü in den
    /// 60-pt-Kreis von `TVPosterGridChrome`.
    var sortMenu: some View {
        Menu {
            ForEach(CatalogSortOrder.allCases, id: \.self) { option in
                Button {
                    sortRaw = option.rawValue
                } label: {
                    if sort == option {
                        Label(Self.sortLabel(option), systemImage: "checkmark")
                    } else {
                        Text(Self.sortLabel(option))
                    }
                }
            }
        } label: {
            Label("Sortieren", systemImage: "arrow.up.arrow.down")
        }
        #if !os(tvOS)
        // DES-0011: Toolbar-Symbole monochrom; Amber nur für einen Zustand. Ein `Menu` in der
        // Toolbar übernimmt die App-Tönung und ignoriert `foregroundStyle` am Label — deshalb
        // die Tönung am Menü selbst.
        .tint(.primary)
        #endif
    }

    static func sortLabel(_ sort: CatalogSortOrder) -> LocalizedStringKey {
        switch sort {
        case .nameAsc: "A–Z"
        case .nameDesc: "Z–A"
        case .recentlyAdded: "Neueste zuerst"
        case .oldestAdded: "Älteste zuerst"
        }
    }

    // MARK: - Laden (Fenster aufs Verzeichnis, Muster `CatalogGroupGridScreen`)

    private func loadInitial() async {
        loadEpoch += 1
        let epoch = loadEpoch
        isLoadingInitial = true
        isLoadingMore = false
        seriesRows = []
        cardFaces.reset()
        offset = 0
        reachedEnd = false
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
        let groupTitle = groupTitle
        let offset = offset
        let pageSize = pageSize
        let sort = sort
        // Heal koalesziert mit dem Launch-Hintergrundjob — hier awaiten ist ok (User ist schon
        // im Screen), blockiert aber nicht den Kaltstart.
        await SeriesDirectoryHealCoordinator.shared.ensureHealed(
            container: container, sourceID: sourceID
        )
        let result = try? await CatalogBackgroundRead.cache(container) {
            try await $0.series(
                sourceID: sourceID, groupTitle: groupTitle, limit: pageSize, offset: offset, sort: sort
            )
        }
        // Epochen-Guard NACH dem await, VOR jeder Mutation (Muster `CatalogGroupGridScreen`).
        guard epoch == loadEpoch else { return }
        guard let page = result else {
            // B-633: Ein fehlgeschlagener Cache-Read sagt nichts über das Katalogende aus.
            // `reachedEnd` bleibt daher für die tatsächlich unvollständige letzte Seite reserviert.
            return
        }
        await cardFaces.hold(page, store: artworkLoaderProvider.sharedArtworkStore) { epoch == loadEpoch }
        guard epoch == loadEpoch else { return }
        seriesRows.append(contentsOf: page)
        self.offset += page.count
        if page.count < pageSize {
            reachedEnd = true
        }
    }
}

/// Wert-Ziel für den Serien-Push (B-425): Serie + Quellen-Snapshot zusammen, damit die
/// `navigationDestination`-Closure ohne Query-/Model-Zugriff auskommt (Schleifen-Fix, s. o.).
struct SeriesDetailTarget: Identifiable, Hashable {
    let series: CachedSeriesSnapshot
    let source: SourceSnapshot?
    var id: String { series.id }
}

/// Fenster-Position + Verzeichnis-ID — siehe `CatalogChannelIndexedRow`-Doku (`CatalogGroupGridScreen`,
/// inkl. `absoluteOffset`-Begründung für den tvOS-Rückwärts-Prepend, Task 4).
struct IndexedSeriesRow: Identifiable {
    /// LOKALE Fensterposition — treibt weiterhin den Nachlade-Auslöser an der letzten Karte.
    let index: Int
    let series: CachedSeriesSnapshot
    /// Position in der vollen sortierten Liste; über ein Voranstellen hinweg stabil.
    let absoluteOffset: Int
    var id: String { "\(absoluteOffset)|\(series.id)" }
}
