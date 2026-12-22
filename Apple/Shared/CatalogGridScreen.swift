import SwiftUI
import SwiftData
import IPTVModels
import IPTVSync
import IPTVDesignSystem
import IPTVMetadata

/// Gruppen-Übersicht für Filme (`.vod`) und Serien (`.series`):
/// (B-410 Teil 2, User-Go für die Scope-Erweiterung): vorher zog dieser Screen den GESAMTEN
/// Kanal-Bestand EINER Art über ALLE sichtbaren Quellen via `@Query<CachedChannel>` — dieselbe
/// ungedeckelte Anatomie wie der ursprüngliche B-410-Fund im LiveTV-Tab (kind-`@Query` ohne
/// Limit, O(N)-Filter pro Render, `ForEach` über alles). Die B-415-Heuristik liefert seit diesem
/// Branch erstmals auch für M3U-Quellen `.vod`/`.series`-Klassifizierung statt pauschal `.live` —
/// reale M3U-Playlists können also plötzlich zigtausende Einträge in diese Tabs spülen, wo vorher
/// nur Xtream-Quellen nennenswerte Mengen beisteuerten. Muster wie `LiveListScreen`/
/// `SourceChannelListView`: erste Ebene eine gedeckelte Gruppen-Liste
/// (`ChannelCacheRepository.groups(sourceIDs:kind:)`), zweite Ebene ein paginiertes Poster-Grid
/// pro Gruppe (`CatalogGroupGridScreen`, eigene Datei).
struct CatalogGridScreen: View {
    let kind: ChannelKind
    let title: LocalizedStringKey

    // B-440 „Quelle = Space": die App zeigt IMMER nur die eine aktive Quelle (kein Vermischen).
    // Muster `HomeScreen`: SwiftData leitet einen bereits gesetzten `@Query`-Filter nicht
    // automatisch aus einem später geänderten init-Parameter neu ab, deshalb `.id(active)`.
    @AppStorage("activeSourceID") private var activeSourceIDRaw: String = ""
    @Query(sort: [SortDescriptor(\Source.createdAt)]) private var allSources: [Source]
    @Environment(SourceSwitchCoordinator.self) private var sourceSwitchCoordinator

    var body: some View {
        let committed = UUID(uuidString: activeSourceIDRaw)
        let active = sourceSwitchCoordinator.effectiveSourceID(committedSourceID: committed)
        let prepared = sourceSwitchCoordinator.preparedCategories(for: active)?.catalog(for: kind)
        CatalogGroupContent(
            kind: kind,
            title: title,
            activeSourceID: active,
            prepared: prepared
        )
        .id("\(active?.uuidString ?? "-")|\(prepared == nil ? 0 : 1)")
    }
}

// B-533 ② (Task 1): mehrere Member unten sind bewusst NICHT mehr `private` — SE-0169 bindet
// `private` an die DATEI, nicht an den Typ. `CatalogGridScreen+TVLayout.swift` (eigene Datei,
// tvOS-only) verzweigt `list`/`catalogHeader` auf einen eigenen Aufbau und braucht dafür Zugriff
// auf `sources`, `groupTarget`, `showsFavorites`, `favoriteCount`, `colorScheme`, `sections`,
// `hideGroup`, `untitledGroupKey` (Muster `HomeContent`, `HomeScreen.swift`). Modul-intern bleibt
// die Sichtbarkeit unverändert eingeschränkt (kein `public`).
struct CatalogGroupContent: View {
    let kind: ChannelKind
    let title: LocalizedStringKey
    @Query var sources: [Source]
    /// Klein (Nutzer-Auswahl) — steuert NUR die Sichtbarkeit + den Zähler der
    /// „Favoriten"-Zeile (B-428); die Kanal-Auflösung übernimmt `FavoritesScreen`.
    @Query var favorites: [FavoriteChannel]
    /// Nicht `private`: `CatalogGridScreen+Hero.swift` leitet daraus die Ausblende-Menge des
    /// Kopfes ab (SE-0169 bindet `private` an die DATEI, nicht an den Typ — dieselbe Begründung
    /// wie beim tvOS-Aufbau oben).
    @Query var hiddenGroups: [HiddenGroup]
    /// B-834: Kategorie-Sterne — treibt nur Lade-ID und Identität (`+Header.swift` schreibt sie).
    @Query var favoriteGroups: [FavoriteGroup]

    @Environment(\.modelContext) var modelContext
    @Environment(ImportFlowController.self) var importController
    @Environment(\.colorScheme) var colorScheme // CINÉ-Redesign (B-460 Hellmodus-Fix)
    /// Quelle des Nachlaufs nach Ausblende-/Stern-Saves; in der App der prozessweite Strom (Messtest: `.quiet`).
    @Environment(\.modelSaveTicks) private var saveTicks
    @Environment(\.horizontalSizeClass) var horizontalSizeClass
    /// B-898 R7a: gemessene Fensterbreite — der Rand folgt ihr (Plan 3), nicht der Size Class. Gemessen wird per
    /// `onGeometryChange` an der Hülle, nicht mit einem `GeometryReader` um die Liste (Leistenkopplung, Plan 2.4/4).
    /// `0` bis zur ersten Messung; `effectiveWindowWidth` fällt dann auf die Size Class zurück.
    @State var windowWidth: CGFloat = 0
    /// B-876: Sperrstand der Kategorieliste (Schicht B) — verbirgt beim Lesen und markiert in offener Sitzung.
    @Environment(ParentalControlModel.self) var parentalControl
    @State var groups: [CatalogGroupRow] = []
    /// B-876: Der Lesepfad hat in dieser Liste Gesperrtes verborgen — treibt „Gesperrte Inhalte anzeigen".
    @State var hasLockedContent = false
    /// B-876: Für welche Lese-Epoche (Sperrstand plus Katalog-Zähler) die veröffentlichten Daten
    /// gelesen wurden (`isDataPermitted`).
    @State var loadedLockEpoch: ContentLockEpoch?
    /// Wert-Ziel des Gruppen-Push (B-426, Button-Zeilen — siehe `rows(for:)`).
    @State var groupTarget: CatalogGroupRow?
    @State var showsFavorites = false
    /// B-906: Die Seite „Inhalt“ ist aufgeschoben (Kopfknopf „Inhalt verwalten“).
    @State var showsContentOverview = false
    /// B-908 P6-7c-2a: Die Zahl der Zeile „Favoriten“ (treibt Einstieg + Zähler) als gehaltener Wert; `favoriteCount` liest ihn nur unter
    /// gültigem Schlüssel und Sperr-Epoche (`CatalogGridScreen+FavoriteCount.swift`).
    @State var counts = CatalogCountState()
    /// Der Ladezähler der **einen** Wiederholung bei abweichender Marke (`TitleFavoriteSettle.Outcome.retry`), im Ladeschlüssel; und der
    /// Wiederholungszustand selbst (am fachlichen Auftrag, ohne diesen Zähler).
    @State var countRetryCount = 0
    @State var countRetry = TitleFavoriteRetry<CatalogCountSubject>()
    /// Die vorbereitete Zahl des Quellwechsels (Antwort der Gruppenlesung samt Stand), bis `validatePreparedCount` sie übernommen oder verworfen hat.
    @State var preparedCount: PreparedCount?
    /// Zähler der Ausblendungs-/Favoriten-Kategorien-Saves (Teil des fachlichen Auftrags der Zahl).
    @State var countHiddenTick = 0
    /// NUR beim allerersten Laden `true` (Muster `LiveListScreen`) — die Selbstheilung
    /// (`ChannelGroupDirectory`-Doc) kann bei einer Bestands-Quelle mit vielen Kanälen einmalig
    /// Sekunden dauern.
    @State var isLoading = true
    #if os(tvOS)
    /// Letzte fokussierte Kategorienkarte und der Fokus der Coverflow-Bühne für den Rückweg.
    @FocusState var tvFocusedCategoryID: String?
    /// B-876: PIN-Eingabe aus der letzten Karte („Gesperrte Inhalte anzeigen").
    @State var parentalSheetMode: ParentalPINMode?
    /// Nach der Aktion der letzten Karte den Fokus auf sie zurücksetzen, sobald die Liste neu gebaut ist.
    @State var tvRestoreFooterFocus = false
    @FocusState var tvHeroReturnGuideFocused: Bool
    @FocusState var tvHeroStageFocused: Bool
    @State var tvHeroTransition = CoverflowStagePresentation.expanded
    /// Das Kontextmenü einer Kategorienkarte ist offen — der Fokusverlust ist dann kein Weg nach außen.
    @State var tvContextMenuOpen = false
    /// Scrollposition der Kategorienliste — der Wiedereintritt aus der Leiste setzt sie an den Anfang.
    @State var tvCategoryScroll = ScrollPosition(edge: .top)
    #endif
    /// Die Erfassung der **angezeigten** vorbereiteten Zahl; `nil`, sobald eine Ladung die Zahl übernommen hat: Danach gehört die Zahl zu
    /// dieser Ladung, nie mehr zur Vorbereitung. Nicht `private`: `adoptCount` löscht sie (SE-0169).
    @State var preparedIdentity: SourceSwitchPreparedIdentity?
    /// B-876: Mit welcher Epoche die vorbereitete Liste entstand; eine andere liest neu.
    let preparedLockEpoch: ContentLockEpoch?
    /// Lade-Generation (B-211-Klasse): nur der zuletzt gestartete Lauf darf schreiben.
    @State var loadEpoch = 0
    /// B-441: globaler, geräte-lokaler Sprach-Sicht-Filter (leer = „Alle"). Ein Key für alle drei
    /// Tabs (Filme/Serien/Live) — eine Wahl gilt überall.
    @AppStorage("catalogLanguageFilter") var languageFilter = ""
    /// B-542: nach asynchronem Serien-Heal den Favoriten-Zähler neu laden.
    @AppStorage(SeriesDirectoryHealCoordinator.revisionKey) var seriesHealRevision = 0
    /// Start-Kategorien: die Bühne baut neu, sobald sich Entdecken oder die Start-Bühne ändert.
    /// Nicht `private`: `CatalogGridScreen+Hero.swift` liest die Zähler (SE-0169).
    @AppStorage(DiscoverGroupSelectionListPersistence.revisionKey) var discoverSelectionRevision = 0
    @AppStorage(HeroGroupSelectionPersistence.revisionKey) var heroSelectionRevision = 0
    /// B-908 P6-7c-2a: Wecker für Nutzerschalter und (nur Debug) Lese-Tor, nur zum Neuzeichnen; den Wert liefert
    /// `TitleListMode.current` (`titleListTrigger`).
    @AppStorage(TitleGroupingUserSetting.key) var observedGroupingSwitch = TitleGroupingUserSetting.defaultValue
    #if DEBUG
    @AppStorage(TitleGroupingReadGate.debugKey) var observedDebugGate: Bool?
    #endif

    /// Nicht `private`: `CatalogGridScreen+Hero.swift` braucht die aktive Quelle für den Kopf
    /// (SE-0169, dieselbe Begründung wie bei `hiddenGroups`).
    let activeSourceID: UUID?
    init(
        kind: ChannelKind,
        title: LocalizedStringKey,
        activeSourceID: UUID?,
        prepared: PreparedCatalogCategory? = nil
    ) {
        self.kind = kind
        self.title = title
        self.activeSourceID = activeSourceID
        let sid = activeSourceID ?? ActiveSourceStore.noActiveSourceSentinel
        _sources = Query(
            filter: #Predicate<Source> { $0.id == sid },
            sort: [SortDescriptor(\Source.createdAt)]
        )
        let kindRaw = kind.rawValue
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
        _groups = State(initialValue: prepared?.groups ?? [])
        // Die vorbereitete Zahl ist ein gehaltener Wert: Sie wirkt erst nach dem Vergleich ihres Schlüssels, nie hier im Initialisierer.
        // Die vorbereitete Zahl steht nicht im Anzeigestand: Sie wirkt nur über `preparedCount` und erst nach `settle`.
        _preparedCount = State(initialValue: prepared?.count)
        _hasLockedContent = State(initialValue: prepared?.hasLockedContent ?? false)
        _loadedLockEpoch = State(initialValue: prepared?.epoch)
        _isLoading = State(initialValue: prepared == nil)
        _preparedIdentity = State(initialValue: prepared?.identity)
        preparedLockEpoch = prepared?.epoch
    }

    /// Löst neu, wenn sich die sichtbaren Quellen ändern (Profilwechsel/Quelle gelöscht) ODER ein
    /// Import-Lauf endet (Muster `LiveListScreen`/`SourceRow`) — der eigentliche Ladevorgang
    /// selbst wird übersprungen, SOLANGE das Import-Overlay sichtbar ist.
    var body: some View {
        Group {
            if isLoading || !isDataPermitted {
                titledState(showsTitle: isDataPermitted) { ProgressView() }
            } else if groups.isEmpty && favoriteCount == 0 && listFooter == nil {
                // Sind ALLE Kategorien ausgeblendet, aber Favoriten
                // vorhanden, muss die Liste (mit dem Favoriten-Einstieg) sichtbar bleiben —
                // der Leer-Zustand würde den einzigen Zugang verdecken.
                titledState(showsTitle: true) { emptyState }
            } else {
                list
            }
        }
        // B-568: Vollfläche erzwingen, sonst rutscht die Kopfzeile im Leer-/Ladezustand mittig
        // (ausführliche Begründung am identischen Fix in `LiveListScreen`).
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        #if os(tvOS)
        // B-460 Phase 3: großer Titel oben, nativer Titel geleert. B-898 R7e: Der Kopf steht im selben Aufbau statt
        // in einer Inset-Ebene (erreichbar per Fernbedienung), und der Rand 80 gilt ab Fensterkante.
        .tvTopHeader(isShown: isDataPermitted) { catalogHeader }
        .tvCanvasEdges()
        #else
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { windowWidth = $0 }
        #endif
        .leinwandFormBackground(colorScheme) // CINÉ-Redesign (B-460 Hellmodus-Fix)
        #if DEBUG
        .onChange(of: shownCount, initial: true) { notifyCountShown(shownCount) }
        #endif
        #if os(tvOS)
        .navigationTitle("")
        #else
        // B-898 R7a: Titel im Inhalt, Kopfknopf in der Systemleiste.
        .leinwandPageBar(title, showsTitle: isDataPermitted)
        .toolbar {
            if isDataPermitted, sources.first != nil {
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
        // B-425: M3U-Serien-Gruppen routen zu `SeriesGroupGridScreen` (nicht Episoden-Fenster).
        .navigationDestination(item: $groupTarget) { row in
            groupDestination(for: row)
        }
        .navigationDestination(isPresented: $showsContentOverview) {
            // B-906: Alle Geräte schieben die Seite „Inhalt“ an Ort und Stelle auf, vorgewählt mit dem Bereich dieses
            // Tabs; „Zurück“ (Apple TV: die Menü-Taste) führt in den Katalog.
            #if os(tvOS)
            TVContentOverviewScreen(entry: .tabHeader(kind), placement: .fullScreen, openLockedChannels: nil)
            #else
            ContentOverviewPage(entry: .tabHeader(kind))
            #endif
        }
        .navigationDestination(isPresented: $showsFavorites) {
            FavoritesScreen(kind: kind)
        }
        #if os(tvOS)
        .modifier(TVParentalFooterSupport(
            sheetMode: $parentalSheetMode, restoresFocus: $tvRestoreFooterFocus, groups: groups,
            isSessionOpen: parentalControl.isSessionOpen, focusedCardID: $tvFocusedCategoryID,
            scrollToEnd: { tvCategoryScroll.scrollTo(edge: .bottom) }
        ))
        #endif
        .restartingTask(id: CatalogGroupLoadTaskID(
            sourceIDs: sources.map(\.id),
            importPresented: importController.isPresented,
            favorites: FavoriteRowSignature.signatures(of: favorites),
            hiddenGroupIDs: hiddenGroups.map(\.id),
            favoriteGroupIDs: favoriteGroups.map(\.id),
            seriesHealRevision: seriesHealRevision,
            lockEpoch: parentalControl.lockEpoch,
            titleList: titleListTrigger,
            writeGate: countGate,
            countRetryCount: countRetryCount
        )) {
            guard !importController.isPresented else { return }
            // Eine vorbereitete Liste bleibt nur, wenn ihre Eingaben **und** ihre Zahl noch gelten. Die Vorbereitung (Identität und Zahl) wird
            // beim ersten Versuch **vollständig verbraucht**: Spätere Läufe prüfen nur ihren eigenen Auftrag und lassen eine bestätigte Zahl
            // bis zum neuen Ergebnis stehen.
            if let identity = preparedIdentity {
                preparedIdentity = nil
                if identity.matches(
                    currentFavoriteIDs: favorites.map(\.id),
                    currentHiddenGroupIDs: hiddenGroups.map(\.id),
                    currentFavoriteGroupIDs: favoriteGroups.map(\.id),
                    seriesHealRevision: kind == .series ? seriesHealRevision : identity.seriesHealRevision
                ), preparedLockEpoch == parentalControl.lockEpoch, validatePreparedCount() {
                    notifyCountPreparedKept()
                    return
                }
            }
            preparedCount = nil
            await loadGroups()
        }

        // „Einblenden" in den Einstellungen (oder ein CloudKit-Sync der
        // Ausblende-Liste) erreicht die @State-Gruppen eines bereits gemounteten Tabs sonst
        // nicht — Nachlauf auf HiddenGroup-Saves, Muster `SearchScreen`. Der kleine Schlaf
        // koalesziert Sync-Batches; das Import-Overlay speichert keine HiddenGroup-Zeilen.
        .task {
            for await _ in saveTicks.stream(["HiddenGroup", "FavoriteGroup"]) {
                // Der Save ist sofort ein anderer fachlicher Auftrag (ein laufender Zähllauf wird verworfen); der Nachlauf ist sein Nachfolger.
                countHiddenTick += 1
                try? await Task.sleep(for: .milliseconds(300))
                await loadGroups()
            }
        }
    }

    // Laden: `CatalogGridScreen+Load.swift`. Sprach-Filter: `+LanguageFilter.swift`.

    // MARK: - Sektionen (Quelle/Profil)

    /// Sektionen pro Quelle NUR wenn mehr als eine sichtbare Quelle Gruppen dieser Art
    /// beisteuert (Bestand-Muster) — gegen die tatsächliche Gruppen-Verteilung geprüft, nicht
    /// gegen die rohe Quellenzahl. Der flache Zweig (Normalfall B-440: EINE aktive Quelle) muss
    /// dieselbe gefilterte Liste rendern wie der Mehrquellen-Zweig — sonst filtert eine
    /// Sprach-Pille im häufigsten Fall gar nichts (B-449).
    var sections: [CatalogGroupSection] {
        let filtered = filteredGroups
        let bySource = Dictionary(grouping: filtered) { $0.sourceID }
        guard bySource.count > 1 else {
            return [CatalogGroupSection(id: "flat", title: nil, rows: filtered)]
        }
        return sources.compactMap { source in
            guard let rows = bySource[source.id], !rows.isEmpty else { return nil }
            return CatalogGroupSection(id: source.id.uuidString, title: source.displayName, rows: rows)
        }
    }

    // MARK: - Inhalt

    private var list: some View {
        // B-533 ②: tvOS bekommt seit hier den eigenen 2-Spalten-Karten-Grid-Aufbau
        // (`tvList`, `CatalogGridScreen+TVLayout.swift`, Apple/tvOS-only) — iOS/iPadOS bleiben
        // darunter byte-identisch (Produktentscheid-Dokument, Punkt „reine View-Ebene").
        #if os(tvOS)
        tvList
        #else
        CatalogCategoryList(colorScheme: colorScheme) { listRows }
        #endif
    }

    // Kategorie ausblenden/als Favorit markieren: `CatalogGridScreen+Header.swift`.

    /// B-425: M3U-Serien-Gruppen zeigen SERIEN-Karten (Verzeichnis, eine Karte pro Serie)
    /// statt des Episoden-Fensters; Xtream-Serien (1 Zeile = 1 Serie) und alle Filme-Gruppen
    /// bleiben beim Kanal-Grid.
    @ViewBuilder
    private func groupDestination(for row: CatalogGroupRow) -> some View {
        // B-533 ② Task 3: Gesamtzähler durchreichen (treibt NUR den tvOS-Header,
        // `TVPosterGridChrome` — iOS-Verhalten unverändert).
        if kind == .series, sourceKind(for: row.sourceID) == .m3uURL {
            SeriesGroupGridScreen(sourceID: row.sourceID, groupTitle: row.groupTitle, channelCount: row.channelCount)
        } else {
            CatalogGroupGridScreen(
                sourceID: row.sourceID, groupTitle: row.groupTitle, kind: kind, channelCount: row.channelCount
            )
        }
    }

    private func sourceKind(for sourceID: UUID) -> SourceKind? { sources.first(where: { $0.id == sourceID })?.kind }

    var untitledGroupKey: String { String(localized: "Ohne Gruppe") }

}
