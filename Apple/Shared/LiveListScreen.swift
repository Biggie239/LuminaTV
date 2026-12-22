import SwiftUI
import SwiftData
import IPTVModels
import IPTVSync
import IPTVDesignSystem
import IPTVMetadata

/// Live-Tab mit vorberechneter, gedeckelter Gruppen-Übersicht statt einer ungedeckelten
/// Senderliste; eine Kategorie führt zur paginierten Kanalliste.
struct LiveListScreen: View {
    // B-440 „Quelle = Space": die App zeigt IMMER nur die eine aktive Quelle (kein Vermischen).
    // Muster `HomeScreen`: SwiftData leitet einen bereits gesetzten `@Query`-Filter nicht
    // automatisch aus einem später geänderten init-Parameter neu ab, deshalb `.id(active)`.
    @AppStorage("activeSourceID") private var activeSourceIDRaw: String = ""
    @Query(sort: [SortDescriptor(\Source.createdAt)]) private var allSources: [Source]
    @Environment(SourceSwitchCoordinator.self) private var sourceSwitchCoordinator

    var body: some View {
        let committed = UUID(uuidString: activeSourceIDRaw)
        let active = sourceSwitchCoordinator.effectiveSourceID(committedSourceID: committed)
        let prepared = sourceSwitchCoordinator.preparedCategories(for: active)
        LiveListContent(activeSourceID: active, prepared: prepared)
            .id("\(active?.uuidString ?? "-")|\(prepared == nil ? 0 : 1)")
    }
}

struct LiveListContent: View {
    @Query var sources: [Source]
    /// Klein (Nutzer-Auswahl) — steuert NUR die Sichtbarkeit + den Zähler der
    /// „Favoriten"-Zeile (B-428); die Kanal-Auflösung übernimmt `FavoritesScreen`.
    @Query private var favorites: [FavoriteChannel]
    @Query private var hiddenGroups: [HiddenGroup]
    /// B-834: Kategorie-Sterne — treibt Lade-ID und Identität (Schreiben: `+Header.swift`).
    @Query private var favoriteGroups: [FavoriteGroup]

    @Environment(\.modelContext) var modelContext
    @Environment(ImportFlowController.self) private var importController
    @Environment(LiveGroupPreheater.self) var liveGroupPreheater
    /// B-876: Sperrstand der Kategorieliste (Schicht B) — verbirgt beim Lesen und markiert in offener Sitzung.
    @Environment(ParentalControlModel.self) var parentalControl
    /// CINÉ-Redesign (B-460 Hellmodus-Fix): warmer Neutral-Hintergrund statt kaltem System-
    /// Listenhintergrund — Muster `SourceChannelListView`/`HiddenGroupsScreen`.
    @Environment(\.colorScheme) var colorScheme
    @Environment(\.horizontalSizeClass) var horizontalSizeClass
    /// Quelle des Nachlaufs nach Ausblende-/Stern-Saves; in der App der prozessweite Strom (Messtest: `.quiet`).
    @Environment(\.modelSaveTicks) private var saveTicks
    /// B-898 R7b: gemessene Fensterbreite — der Rand folgt ihr (Plan 3), nicht der Size Class. Gemessen wird per
    /// `onGeometryChange` an der Hülle, nicht mit einem `GeometryReader` um die Liste (Leistenkopplung, Plan 2.4/4).
    /// `0` bis zur ersten Messung; `effectiveWindowWidth` fällt dann auf die Size Class zurück.
    @State var windowWidth: CGFloat = 0
    @State var groups: [LiveGroupRow] = []
    /// B-547: fertige Sprachzuordnung der geladenen Gruppen. Sie ersetzt die frühere
    /// Renderzeit-Analyse in `availableLanguages`/`filteredGroups`.
    @State var languageIndex = LiveGroupLanguageIndex.empty
    /// Wert-Ziel des Gruppen-Push (B-426, Button-Zeilen — siehe `rows(for:)`).
    @State var groupTarget: LiveGroupRow?
    /// B-906: Die Seite „Inhalt“ ist aufgeschoben (Kopfknopf „Inhalt verwalten“).
    @State var showsContentOverview = false
    @State var showsFavorites = false
    /// Auflösbare Favoriten (derselbe Join wie `FavoritesScreen`) — treibt Einstieg + Zähler.
    @State var favoriteCount = 0
    /// B-876: Der Lesepfad hat in dieser Liste Gesperrtes verborgen — treibt „Gesperrte Inhalte anzeigen".
    @State var hasLockedContent = false
    /// B-876: Für welche Lese-Epoche (Sperrstand plus Katalog-Zähler) die veröffentlichten Daten
    /// gelesen wurden (`isDataPermitted`).
    @State var loadedLockEpoch: ContentLockEpoch?
    /// NUR beim allerersten Laden `true` (siehe `loadGroups`) — die Selbstheilung (`liveGroups`-
    /// Doc) kann bei einer Bestands-Quelle mit vielen Kanälen einmalig Sekunden dauern, deshalb
    /// hier ein Spinner statt eines leeren Zwischenzustands.
    @State var isLoading = true
    #if os(tvOS)
    /// B-866: Fokus der Kategorienkarten — nötig für `.defaultFocus` (erste Karte beim Eintritt von oben).
    @FocusState var tvFocusedCategoryID: String?
    /// B-876: PIN-Eingabe aus der letzten Karte („Gesperrte Inhalte anzeigen").
    @State var parentalSheetMode: ParentalPINMode?
    /// Nach der Aktion der letzten Karte den Fokus auf sie zurücksetzen, sobald die Liste neu gebaut ist.
    @State var tvFooterRestore = TVFooterRestoreState()
    #endif
    private let preparedIdentity: SourceSwitchPreparedIdentity?
    /// B-876: Mit welcher Epoche die vorbereitete Liste entstand; eine andere liest neu.
    private let preparedLockEpoch: ContentLockEpoch?
    @State var loadEpoch = 0
    /// B-441: globaler, geräte-lokaler Sprach-Sicht-Filter (leer = „Alle"), geteilter Key mit den
    /// Katalog-Tabs — eine Wahl gilt überall.
    @AppStorage("catalogLanguageFilter") private var languageFilter = ""

    private let activeSourceID: UUID?

    init(activeSourceID: UUID?, prepared: PreparedSourceCategories? = nil) {
        self.activeSourceID = activeSourceID
        let sid = activeSourceID ?? ActiveSourceStore.noActiveSourceSentinel
        _sources = Query(
            filter: #Predicate<Source> { $0.id == sid },
            sort: [SortDescriptor(\Source.createdAt)]
        )
        let kindRaw = ChannelKind.live.rawValue
        _favorites = Query(
            filter: #Predicate<FavoriteChannel> {
                $0.kindRawValue == kindRaw && $0.sourceID == sid
            }
        )
        _hiddenGroups = Query(
            filter: #Predicate<HiddenGroup> {
                $0.kindRawValue == kindRaw && $0.sourceID == sid
            }
        )
        _favoriteGroups = Query(
            filter: #Predicate<FavoriteGroup> { $0.kindRawValue == kindRaw && $0.sourceID == sid }
        )
        _groups = State(initialValue: prepared?.liveGroups ?? [])
        _languageIndex = State(initialValue: prepared?.liveLanguageIndex ?? .empty)
        _favoriteCount = State(initialValue: prepared?.liveFavoriteCount ?? 0)
        _hasLockedContent = State(initialValue: prepared?.liveHasLockedContent ?? false)
        _loadedLockEpoch = State(initialValue: prepared?.epoch)
        _isLoading = State(initialValue: prepared == nil)
        preparedIdentity = prepared?.liveIdentity
        preparedLockEpoch = prepared?.epoch
    }

    var body: some View {
        Group {
            if isLoading || !isDataPermitted {
                loadingState
            } else if groups.isEmpty && favoriteCount == 0 && listFooter == nil {
                // Sind ALLE Kategorien ausgeblendet, aber Favoriten
                // vorhanden, muss die Liste (mit dem Favoriten-Einstieg) sichtbar bleiben —
                // der Leer-Zustand würde den einzigen Zugang verdecken.
                titledState { emptyState }
            } else {
                list
            }
        }
        // B-568: Vollfläche erzwingen, sonst rutscht die Kopfzeile im Leer-/Ladezustand mittig
        // (`ContentUnavailableView` hat eine intrinsische Höhe). Identisch in `CatalogGridScreen`.
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        #if os(tvOS)
        // B-898 R7e: Der Kopf steht im selben Aufbau statt in einer Inset-Ebene (erreichbar per Fernbedienung), und
        // der Rand 80 gilt ab Fensterkante (Muster `CatalogGroupContent`).
        .tvTopHeader(isShown: showsTitle) { liveHeader }
        .tvCanvasEdges()
        #else
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { windowWidth = $0 }
        #endif
        // CINÉ-Redesign (B-460 Hellmodus-Fix): siehe `colorScheme`-Doku oben.
        .leinwandFormBackground(colorScheme)
        #if os(tvOS)
        .navigationTitle("")
        #else
        // B-898 R7b: Titel im Inhalt, Kopfknopf in der Systemleiste (Muster `CatalogGroupContent`, R7a). Der Titel
        // steht unter derselben Bedingung wie bisher der feste Kopf: nicht beim Laden, nicht ohne Freigabe.
        .leinwandPageBar(AppTab.liveTV.title, showsTitle: showsTitle)
        .toolbar {
            if showsTitle, sources.first != nil {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(
                        "Inhalt verwalten",
                        systemImage: "line.3.horizontal.decrease",
                        action: openContentOverviewAction()
                    )
                    .labelStyle(.iconOnly)
                }
                .duoVisibilityPriority(.high)
            }
        }
        #endif
        // B-426: Wert-Navigation der Button-Gruppen-Zeilen (siehe `rows(for:)`).
        .navigationDestination(item: $groupTarget) { row in
            ChannelGroupScreen(sourceID: row.sourceID, groupTitle: row.groupTitle, kind: .live)
        }
        .navigationDestination(isPresented: $showsContentOverview) {
            // B-906: Alle Geräte schieben die Seite „Inhalt“ an Ort und Stelle auf, vorgewählt mit LiveTV;
            // „Zurück“ (Apple TV: die Menü-Taste) führt in den Katalog.
            #if os(tvOS)
            TVContentOverviewScreen(entry: .tabHeader(.live), placement: .fullScreen, openLockedChannels: nil)
            #else
            ContentOverviewPage(entry: .tabHeader(.live))
            #endif
        }
        .navigationDestination(isPresented: $showsFavorites) {
            FavoritesScreen(kind: .live)
        }
        #if os(tvOS)
        .modifier(TVParentalFooterSupport(
            sheetMode: $parentalSheetMode, restoresFocus: $tvFooterRestore.restoresFocus, groups: groups,
            isSessionOpen: parentalControl.isSessionOpen, focusedCardID: $tvFocusedCategoryID,
            scrollToEnd: { tvFooterRestore.scroll.scrollTo(edge: .bottom) }
        ))
        #endif
        .restartingTask(id: LiveGroupLoadTaskID(
            sourceIDs: sources.map(\.id),
            importPresented: importController.isPresented,
            favoriteIDs: favorites.map(\.id),
            hiddenGroupIDs: hiddenGroups.map(\.id),
            favoriteGroupIDs: favoriteGroups.map(\.id),
            lockEpoch: parentalControl.lockEpoch
        )) {
            guard !importController.isPresented else { return }
            if let preparedIdentity, preparedIdentity.matches(
                currentFavoriteIDs: favorites.map(\.id),
                currentHiddenGroupIDs: hiddenGroups.map(\.id),
                currentFavoriteGroupIDs: favoriteGroups.map(\.id)
            ), preparedLockEpoch == parentalControl.lockEpoch {
                return
            }
            await loadGroups()
        }
        // „Einblenden" in den Einstellungen (oder ein CloudKit-Sync der
        // Ausblende-Liste) erreicht die @State-Gruppen eines bereits gemounteten Tabs sonst
        // nicht — Nachlauf auf HiddenGroup-Saves, Muster `SearchScreen`. Der kleine Schlaf
        // koalesziert Sync-Batches; das Import-Overlay speichert keine HiddenGroup-Zeilen.
        .task {
            for await _ in saveTicks.stream(["HiddenGroup", "FavoriteGroup"]) {
                try? await Task.sleep(for: .milliseconds(300))
                await loadGroups()
            }
        }
    }

    // Laden: `LiveListScreen+Load.swift`.

    // MARK: - Sprach-Filter (B-441, Muster `CatalogGridScreen`)

    var allLanguagesLabel: String { String(localized: "Alle") }

    /// Vorkommende Codes nach Häufigkeit (B-519, positionsunabhängig über `CategoryLanguageTagger`
    /// statt der bisherigen `TitleSanitizer.languageCode(forGroupName:)` — nur Anfang/Ende). Der
    /// Index entsteht beim Laden, damit der View-Body keine Gruppenliste mehr scannt (B-547).
    var availableLanguages: [String] {
        languageIndex.availableCodes
    }

    private var effectiveLanguage: String {
        availableLanguages.contains(languageFilter) ? languageFilter : ""
    }

    var filteredGroups: [LiveGroupRow] {
        effectiveLanguage.isEmpty
            ? groups
            : groups.filter { languageIndex.code(for: $0) == effectiveLanguage }
    }

    var languageSelection: Binding<String> {
        Binding(
            get: { effectiveLanguage.isEmpty ? allLanguagesLabel : effectiveLanguage },
            set: { languageFilter = ($0 == allLanguagesLabel) ? "" : $0 }
        )
    }

    // MARK: - Sektionen (Quelle/Profil)

    /// Sektionen pro Quelle NUR wenn mehr als eine sichtbare Quelle Live-Gruppen beisteuert
    /// (Muster `CatalogGridScreen`), sonst flach — gegen die tatsächliche Gruppen-Verteilung
    /// geprüft, nicht gegen die rohe Quellenzahl. Der flache Zweig (Normalfall B-440: EINE
    /// aktive Quelle) muss dieselbe gefilterte Liste rendern wie der Mehrquellen-Zweig — sonst
    /// filtert eine Sprach-Pille im häufigsten Fall gar nichts (B-449).
    var sections: [LiveGroupSection] {
        let bySource = Dictionary(grouping: filteredGroups) { $0.sourceID }
        guard bySource.count > 1 else {
            return [LiveGroupSection(id: "flat", title: nil, rows: filteredGroups)]
        }
        return sources.compactMap { source in
            guard let rows = bySource[source.id], !rows.isEmpty else { return nil }
            return LiveGroupSection(id: source.id.uuidString, title: source.displayName, rows: rows)
        }
    }

    // MARK: - Inhalt

    private var list: some View {
        // B-533 ②: tvOS bekommt seit hier den eigenen 2-Spalten-Karten-Grid-Aufbau
        // (`tvList`, `LiveListScreen+TVLayout.swift`, Apple/tvOS-only) — iOS/iPadOS nutzen die Liste darunter.
        #if os(tvOS)
        tvList
        #else
        CatalogCategoryList(colorScheme: colorScheme) { listRows }
        #endif
    }

    /// Titel und Titelbedingung wie bisher der feste Kopf: nur bei geladenen, freigegebenen Daten.
    var showsTitle: Bool { !isLoading && isDataPermitted }

    /// Muster `CatalogGridScreen.hideGroup` — frischer Aktor pro Aufruf, danach Reload.
    func hideGroup(_ row: LiveGroupRow) {
        let container = modelContext.container
        Task {
            do {
                try await HiddenGroupRepository.make(modelContainer: container).hide(
                    sourceID: row.sourceID, kind: .live, groupTitle: row.groupTitle
                )
            } catch {
                logQuietFailure(error, "LiveListScreen.hideGroup")
            }
            await loadGroups()
        }
    }

    var untitledGroupKey: String { String(localized: "Ohne Gruppe") }

}
