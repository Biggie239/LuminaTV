import SwiftUI
import SwiftData
import IPTVModels
import IPTVSync
import IPTVDesignSystem

/// Echte Suche (ersetzt den LuminaTV-Mock im Suchen-Tab, Design 2026-07-08): Titel/Gruppe über
/// die eine aktive Quelle (B-440 „Quelle = Space" — kein Vermischen), Filme/Serien als
/// Poster-Reihen, Live als Zeilenliste.
struct SearchScreen: View {
    // Muster `HomeScreen`: @Query-Filter leitet sich nicht aus geänderten init-Parametern neu ab
    // — ein Quellwechsel erzwingt Neuaufbau über .id(active).
    @AppStorage("activeSourceID") private var activeSourceIDRaw: String = ""
    @Query(sort: [SortDescriptor(\Source.createdAt)]) private var allSources: [Source]
    @Environment(SourceSwitchCoordinator.self) private var sourceSwitchCoordinator

    var body: some View {
        let committed = UUID(uuidString: activeSourceIDRaw)
        let active = sourceSwitchCoordinator.effectiveSourceID(committedSourceID: committed)
        SearchContent(activeSourceID: active)
            .id(active)
    }
}

/// Nicht mehr `private` (SE-0169, B-585): Karten, Routing und Ergebnis-Darstellung wohnen seit
/// der Auslagerung in `SearchScreen+Results.swift` (Datei-Längen-Gate) — `private` bindet in Swift
/// an die Datei, nicht an den Typ. Gleiches Muster wie `HomeContent`.
struct SearchContent: View {
    @Query var sources: [Source]
    @Environment(\.modelContext) var modelContext
    /// B-876: Sperrstand der Suche (Schicht B) — gesperrte Treffer entstehen gar nicht erst.
    @Environment(ParentalControlModel.self) var parentalControl
    /// B-908 P6-2: Zähler von Stack und Tab für die Welt des Listen-Tipps (`GroupedEntryWorld`).
    @Environment(SourceSwitchCoordinator.self) var sourceSwitchCoordinator
    @Environment(AppRouter.self) var router
    /// Quelle der Nachlauf-Ticks (in der App immer `.live`, wie bisher `ModelSaveTicks.stream`).
    @Environment(\.modelSaveTicks) private var modelSaveTicks
    @Environment(ArtworkLoaderProvider.self) private var artworkLoaderProvider
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    /// Speicher für Verlauf und sichtbare Bereiche (in der App `.standard`, siehe `EnvironmentValues.appDefaults`).
    @Environment(\.appDefaults) private var appDefaults
    /// CINÉ-Redesign (B-460 Hellmodus-Fix): warmer Neutral-Hintergrund statt System-Weiß/-Schwarz
    /// — reine ScrollView-Inhalte (Leerzustand/Verlauf/Ergebnisse), Muster `CatalogGroupGridScreen`.
    @Environment(\.colorScheme) var colorScheme

    @State var queryText = ""
    @State var liveHits: [CachedChannel] = []
    @State var movieHits: [CachedChannel] = []
    /// **Serien-Kanaltreffer samt dem Schlüssel, nach dem der Katalog sie geordnet hat** (B-724).
    ///
    /// Die Reihe sortiert sie ein zweites Mal — sie muss beide Ströme (Kanäle und Verzeichnis)
    /// ineinanderlegen, statt erst alle Kanäle und dann alle Serien zu zeigen. Dafür braucht sie
    /// **denselben** Vergleich, den der Deckel im Paket benutzt hat; sonst zeigt die Reihe eine
    /// andere Auswahl-Reihenfolge, als der Deckel tatsächlich getroffen hat (die Fehlerklasse aus
    /// PR #213). Der Rohname der aufgelösten Zeile genügt dafür nicht: Ob nach Kurztitel oder
    /// Rohname geordnet wurde, weiß nur der Lesepfad — deshalb reist der Schlüssel mit.
    @State var seriesHits: [ResolvedSeriesHit] = []
    /// B-585: M3U-Serien kommen als Verzeichnis-Treffer (eine Karte je Serie), nicht als
    /// Episoden-Kanäle — deshalb ein eigener Zustand neben `seriesHits` (Xtream).
    @State var seriesDirectoryHits: [CachedSeriesSnapshot] = []
    /// B-833: Welche Kanal-Treffer (Live, Filme; `cardIdentity`) Favoriten sind — beim Auflösen aus
    /// `SearchResults.favoriteChannelIDs` festgehalten, damit das Snapshot-ID-Format nicht in der
    /// Oberfläche nachgebaut wird.
    @State var favoriteCardIDs: Set<String> = []
    /// B-833: Welche M3U-Verzeichnis-Treffer (`CachedSeriesSnapshot.id`) Favoriten sind.
    @State var favoriteDirectoryIDs: Set<String> = []
    /// B-876: Für welche Lese-Epoche (Sperrstand plus Katalog-Zähler) die Treffer gesucht wurden.
    /// Unter greifender Sperre zeigt die Liste nach einem Wechsel **sofort** nichts, ehe die neue
    /// Suche zurückkehrt (`hitsArePermitted`).
    @State var hitsEpoch: ContentLockEpoch?
    /// B-838: Suchfilter für Erwachseneninhalte — gerätelokal, ab Werk an (Einstellungen → Suche).
    @AppStorage(AdultSearchFilterSetting.key) var excludesAdult = AdultSearchFilterSetting.defaultValue
    /// B-877: Ausgeblendete Bereiche werden nicht durchsucht. Der Zähler macht `visibleKinds`
    /// reaktiv und steht deshalb im Task-Schlüssel.
    @AppStorage(ContentSectionVisibility.revisionKey) private var contentSectionVisibilityRevision = 0
    /// B-972: entsteht und läuft außerhalb des Bedien-Threads; die Erzeugung ist synchron angestoßen, `runSearch` bekommt
    /// dadurch kein zusätzliches `await` vor der Erfassung seiner Werte.
    @State private var searcher: Task<CatalogSearcher, Never>?
    @State var artworkStore: RailArtworkStore?
    /// B-972: Plakate der Trefferkarten; eine gezeigte Karte wechselt ihr Bild nicht mehr.
    @State var cardFaces = CardFaceHolds()
    @State var selectedChannel: CachedChannel?
    /// B-908 P6-2: Zähler der Trefferliste — steigt bei **jeder** Zuweisung und bei `clearHits`. Dieselbe Karte in einer
    /// neuen Liste ist für einen wartenden Listen-Tipp ein anderer Auslöser (`GroupedEntrySubject.list`).
    @State var hitsGeneration = 0
    /// B-908 P6-2: Reservierungsfach des Listen-Tipps (Doppeltipp, ersetzter Auftrag).
    @State var listReservation = GroupedEntryReservation()
    /// B-908 P6-2: Wecker des Nutzerschalters — nur der Anstoß zum Neuzeichnen; der Wert kommt aus `TitleListMode.current`.
    @AppStorage(TitleGroupingUserSetting.key) var observedGroupingSwitch = TitleGroupingUserSetting.defaultValue
    #if DEBUG
    /// B-908 P6-2: Wecker des Debug-Öffners des Lese-Tors (Bestandsmuster `MovieDetailScreen`); im Release ist das Tor
    /// konstant und braucht keinen Wecker.
    @AppStorage(TitleGroupingReadGate.debugKey) var observedDebugGate: Bool?
    #endif
    /// „Zuletzt gesucht" (B-460 Phase 5, Mockup 3e) — geräte-lokal via `RecentSearchStore`,
    /// gespiegelt im `@State`, damit Tap-Aktionen (auswählen/entfernen) ohne erneutes
    /// `UserDefaults`-Lesen sofort die Liste aktualisieren.
    @State var recentSearches: [String] = []
    /// B-898 R2: Breite des Ergebnisbereichs — Grundlage des Rasters der Plakat-Reihen.
    @State var resultsWidth: CGFloat = 0
    /// Wert-Ziele (B-432) — siehe Schleifen-Doku an `routedCardSelection`.
    @State var seriesTarget: ChannelDetailTarget?
    @State var movieTarget: ChannelDetailTarget?
    /// B-585: M3U-Serienkarte → Seriendetail (dasselbe Wert-Ziel wie Favoriten und Serien-Grid).
    @State var m3uSeriesTarget: SeriesDetailTarget?

    let activeSourceID: UUID?

    var layoutMetrics: SearchLayoutMetrics {
        #if os(tvOS)
        .television
        #else
        // Der Rand folgt der Fensterbreite (B-898 R7d); die Size Class liefert nur die übrigen Maße.
        (horizontalSizeClass == .compact ? SearchLayoutMetrics.compact : .regular)
            .withHorizontalInset(GridMetrics(windowWidth: effectiveWindowWidth).margin)
        #endif
    }

    #if !os(tvOS)
    /// Breite, nach der Rand und Reihen rechnen: die gemessene Breite des Inhaltsbereichs. Vor der ersten
    /// Messung gilt die Breite eines Standardgeräts (iPad: die Untergrenze der Klasse M); die Size Class trägt nur
    /// als Anfangswert.
    var effectiveWindowWidth: CGFloat {
        resultsWidth > 0 ? resultsWidth : (horizontalSizeClass == .regular ? GridMetrics.mediumThreshold : 393)
    }
    #endif

    init(activeSourceID: UUID?) {
        self.activeSourceID = activeSourceID
        let sid = activeSourceID ?? ActiveSourceStore.noActiveSourceSentinel
        _sources = Query(
            filter: #Predicate<Source> { $0.id == sid },
            sort: [SortDescriptor(\Source.createdAt)]
        )
    }

    // Kein eigener `NavigationStack` (Abweichung vom Plan-Entwurf): `AppRootView.searchStack`
    // stellt — wie bei Home/Grids/Live — bereits den EINEN `NavigationStack` des Tabs; ein
    // zweiter hier würde ihn verschachteln (doppelte Navigationsleiste, `devToolbar` liefe ins
    // Leere). `.searchable` braucht nur einen Vorfahren-`NavigationStack`, keinen eigenen.
    var body: some View {
        resultList
            // B-898 R7d: Die Breite des Inhaltsbereichs steht für alle Zustände bereit (Rand, Reihen) — nicht
            // mehr nur für die Ergebnisse. Kein umschließender `GeometryReader`: Er könnte die Kopplung des festen
            // Suchfelds an die Leiste stören.
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { resultsWidth = $0 }
            // R8a-1: Logofeldklasse aus derselben Messung wie der Rand.
            .logoFieldClass(windowWidth: resultsWidth)
            #if os(tvOS)
            .navigationTitle("Suchen")
            #else
            // B-898 R7d (Nutzerentscheid 2026-11-25): Die Suche zeigt **keinen sichtbaren Seitentitel**; das Suchfeld
            // trägt die Seite. „Suchen“ bleibt als `navigationTitle` für VoiceOver und das Rücksprung-Menü gesetzt
            // (die Leiste zeichnet ihn nicht). Das Systemfeld bleibt fest in der Leiste (`searchable`).
            .leinwandPageBar("Suchen", showsTitle: true)
            #endif
            // CINÉ-Redesign (B-460 Hellmodus-Fix): warmer Neutral-Hintergrund statt System-Weiß/
            // -Schwarz — ScrollView ist transparent, reiner Farbtausch hinter allen drei Zuständen.
            .background(DesignTokens.background(for: colorScheme))
            .channelPlayerPresenter(selectedChannel: $selectedChannel, source: sourceForChannel)
            .seriesDetailDestination(target: destination($seriesTarget))
            .movieDetailDestination(target: destination($movieTarget))
            // B-585: M3U-Serienkarte → Seriendetail (Muster `FavoritesScreen`/`SeriesGroupGridScreen`).
            .navigationDestination(item: destination($m3uSeriesTarget)) { target in
                M3USeriesDetailEntry(series: target.series, source: target.source)
            }
            // `placement` auf iOS explizit auf „immer als Leiste" gepinnt (statt `.automatic`):
            // verhindert, dass das Feld bei kleinerem Titel-Zustand zum reinen Lupen-Icon
            // einklappt — Mockup 3e zeigt es durchgehend als Glas-Pille. tvOS kennt diesen
            // Placement-Fall nicht, dort bleibt `.automatic`. Platzhaltertext an 3e angeglichen
            // (reine Kopie, keine Such-LOGIK).
            .searchable(text: $queryText, placement: searchFieldPlacement, prompt: Text(LocalizedStringKey(
                ContentSectionVisibility.searchPrompt(kinds: visibleKinds)
            )))
            .onSubmit(of: .search) {
                recordCurrentQueryInHistory()
            }
            // Verlauf einmalig beim Erscheinen laden (Muster `ActiveSourceStore`: reiner
            // `UserDefaults`-Lesevorgang, kein Netz/Actor — ein `.task` ohne `id` reicht).
            .task {
                recentSearches = RecentSearchStore.stored(appDefaults)
                notifyProbeReady()
            }
        // Debounce: neuer Tastendruck bricht die schlafende Task ab; erst nach 250 ms Ruhe
        // läuft die Suche (lokaler Fetch — Komfort, kein Netz). Zusätzlich an die sichtbare
        // Quellen-Menge gekoppelt: verschwindet eine Quelle
        // (gelöscht/anderem Profil zugewiesen), ändert sich der Kanal-Cache nicht zwingend —
        // ohne den Schlüsselteil blieben ihre Treffer in der offenen Suche stehen.
        .restartingTask(id: SearchTaskKey(
            query: queryText, sources: visibleSourceIDs, excludesAdult: excludesAdult, kinds: visibleKinds,
            lockEpoch: parentalControl.lockEpoch, titleList: titleListTrigger
        )) {
            notifyProbeKeyTaskStarted() // Release: leer
            guard (try? await Task.sleep(for: .milliseconds(250))) != nil else { return }
            await runSearch()
        }
        // B-876: Sperrt sich die Sitzung (Hintergrund, „Wieder sperren") oder importiert ein Lauf
        // unter greifender Sperre, müssen die Treffer SOFORT weg — nicht erst nach der Entprellung der
        // neuen Suche. Offen → gesperrt leert, gesperrt → offen lässt die Treffer stehen, bis die
        // neue Suche (mit mehr Treffern) zurückkehrt.
        .onChange(of: parentalControl.lockEpoch) { _, epoch in
            guard epoch.snapshot.isEnforcing else { return }
            clearHits()
        }
        // Cache-Änderungen unter offener Query: Quellen-Refresh/Sync
        // ersetzt CachedChannel-Zeilen — ohne Neulauf blieben die @State-Treffer veraltet
        // („Keine Treffer" trotz frisch gefülltem Katalog) oder zeigten gelöschte Modelle.
        // Der Import speichert in Batches; der kleine Schlaf koalesziert die Tick-Flut.
        .task {
            // `HiddenGroup` löst denselben Nachlauf aus: eine offene
            // Suche muss Ausblenden/Einblenden sofort spiegeln — auch wenn die Änderung aus
            // einem anderen Tab oder per CloudKit-Sync kommt, nicht nur bei Kanal-Cache-Saves.
            // `CachedSeries` seit B-585 mit dabei: Das Serien-Verzeichnis
            // wird in einem EIGENEN Save geschrieben (`replaceSeriesDirectory`). Läuft während
            // einer offenen Suche ein Import oder eine Heilung, käme der Kanal-Tick, BEVOR die
            // neuen Verzeichnis-Zeilen liegen — die Serien-Treffer blieben leer oder veraltet,
            // bis der Nutzer den Suchtext ändert.
            for await _ in modelSaveTicks.stream(["CachedChannel", "HiddenGroup", "CachedSeries", "FavoriteChannel"]) {
                try? await Task.sleep(for: .milliseconds(500))
                await runSearch()
            }
        }
    }

    // MARK: - Sichtbarkeit (aktive Quelle, B-440)

    /// Genau die eine aktive Quelle (leer, falls keine aktiv) — direkt aus `activeSourceID`
    /// abgeleitet statt aus `sources` (Auftrag: kein quellübergreifendes Aggregat mehr).
    var visibleSourceIDs: Set<UUID> {
        activeSourceID.map { Set([$0]) } ?? []
    }

    var sourceNamesByID: [UUID: String] {
        Dictionary(uniqueKeysWithValues: sources.map { ($0.id, $0.displayName) })
    }

    var sourcesByID: [UUID: Source] {
        Dictionary(uniqueKeysWithValues: sources.map { ($0.id, $0) })
    }

    func sourceForChannel(_ channel: CachedChannel) -> Source? {
        channel.sourceID.flatMap { sourcesByID[$0] }
    }

    // MARK: - Suche

    /// Führt die Suche im Package aus und löst die Treffer-Snapshots gegen den lokalen Cache auf
    /// (Muster `HomeScreen.fetchChannel`): Routing/Presenter brauchen `CachedChannel`, das
    /// getestete Package-Format bleibt `SearchResults` (Snapshots). Fehler sind still-tolerant —
    /// Suche ist Komfort, kein Kernfeature (Design-Doc).
    /// Schlüssel der Debounce-Task: Text UND sichtbare Quellen — beide Änderungen müssen die
    /// offene Suche neu anstoßen (siehe Kommentar am `.task`).
    private struct SearchTaskKey: Equatable {
        let query: String
        let sources: Set<UUID>
        /// B-838: Umschalten des Filters startet die offene Suche neu.
        let excludesAdult: Bool
        /// B-877: Ein- oder Ausblenden eines Bereichs startet die offene Suche neu.
        let kinds: [ChannelKind]
        /// B-876: Eine neue Lese-Epoche (Sperrstand oder Katalog-Zähler) startet die offene Suche neu.
        let lockEpoch: ContentLockEpoch
        /// B-908 P6-2: Betriebsart, Katalogzähler und Katalog-Generation — `nil` ohne Betriebsart (dann ändert sich der
        /// Schlüssel bei keinem Katalogwechsel und es entsteht kein zusätzlicher Lauf).
        let titleList: TitleListTrigger?
    }

    /// B-876: Die Treffer dürfen unter der aktuellen Epoche noch gezeigt werden. Beim Wieder-Sperren
    /// und nach einem Import unter Sperre **synchron** falsch — vor jedem `await` der neuen Suche.
    var hitsArePermitted: Bool { parentalControl.lockEpoch.permitsData(builtFor: hitsEpoch) }

    /// B-877: Die sichtbaren Arten (Filme, Serien, LiveTV).
    var visibleKinds: [ChannelKind] {
        _ = contentSectionVisibilityRevision
        return ContentSectionVisibility.visibleKinds(defaults: appDefaults)
    }

    private func runSearch() async {
        // Aktor/Store bei Bedarf HIER erzeugen (Muster `HomeScreen.loadArtwork`, Klasse aus
        // PR #28): ein separater Erzeugungs-`.task` kann das Rennen gegen die erste
        // Suche verlieren — die würde dann still verschluckt und für diesen Suchtext nie
        // wiederholt.
        let container = modelContext.container
        let searcher = self.searcher ?? Task { await CatalogSearcher.makeBackground(modelContainer: container) }
        if self.searcher == nil { self.searcher = searcher }
        let store = artworkStore ?? artworkLoaderProvider.sharedArtworkStore
        if artworkStore == nil { artworkStore = store }

        // Drift-Guards: der Cache-Nachlauf hängt NICHT an
        // `.task(id:)` — tippt der Nutzer oder ändert sich die Quellen-Sichtbarkeit, während
        // dessen Suche läuft, würde deren (älteres) Ergebnis sonst die neueren Treffer
        // überschreiben bzw. Treffer inzwischen unsichtbarer Quellen zuweisen. Der
        // Abbruch-Guard allein deckt beides nicht: die Listener-Task wird weder bei Query-
        // noch bei Quellen-Änderungen abgebrochen.
        let interval = TitleListSignpost.begin("TitleListSearch")
        var isIntervalOpen = true
        defer { if isIntervalOpen { TitleListSignpost.end(interval) } }
        let requestedQuery = queryText
        let requestedSources = visibleSourceIDs
        let requestedM3USources = m3uSourceIDs
        let requestedExcludesAdult = excludesAdult
        let requestedKinds = visibleKinds
        let requestedEpoch = parentalControl.lockEpoch
        // Erst heilen, dann unterdrücken. Auf Bestands-Installationen mit
        // einem vor B-425 importierten Katalog fehlen `CachedSeries` und die `seriesKey`-Backfills
        // noch — die anderen Verzeichnis-Bildschirme (Serien-Grid, Favoriten, Home) planen die
        // Heilung deshalb über denselben Coordinator ein. Ohne das hier verwirft die Suche zwar
        // alle M3U-Episoden,
        // findet im leeren Verzeichnis aber auch keine Serien: Wer suchte, bevor er je den
        // Serien- oder Favoriten-Tab geöffnet hatte, bekäme gar keine M3U-Serien.
        // `ensureHealed` prüft selbst, ob überhaupt etwas zu tun ist, und bündelt parallele
        // Läufe — der Aufruf ist im Normalfall ein No-op und darf deshalb im Debounce-Pfad stehen.
        //
        // Die Mindestlänge MUSS hier gegengeprüft werden: Die
        // Debounce-Task ruft `runSearch()` auch bei leerer oder einzelner Eingabe auf, damit die
        // Trefferlisten geleert werden — die Mindestlängen-Regel selbst greift erst IM Aktor.
        // Ohne diese Prüfung löste bereits das bloße Öffnen des Suchen-Tabs auf einem
        // Bestands-Katalog den vollständigen Verzeichnis-Aufbau aus; dessen innere Task läuft
        // zudem weiter, wenn die Bildschirm-Task längst abgebrochen ist.
        let isActiveQuery = requestedQuery
            .trimmingCharacters(in: .whitespacesAndNewlines).count >= CatalogSearcher.minimumQueryLength
        if isActiveQuery, !requestedM3USources.isEmpty {
            await SeriesDirectoryHealCoordinator.shared.ensureHealed(
                container: modelContext.container, sourceIDs: Array(requestedM3USources)
            )
        }
        // B-908 P6-2: Suchen, prüfen, übernehmen — `nil` heißt verworfen (siehe `adoptedResults`).
        let run = SearchRun(
            query: requestedQuery, sources: requestedSources, m3uSources: requestedM3USources,
            excludesAdult: requestedExcludesAdult, kinds: requestedKinds, epoch: requestedEpoch,
            mode: TitleListMode.current, capture: { TitleListCapture.fresh(sourceID: activeSourceID, parentalControl: parentalControl, mode: $0) }
        )
        guard let results = await adoptedResults(run, searcher: searcher) else { return }
        // B-876: Die Auflösung gegen den Cache fällt ihr Urteil in der Klammer ihrer Zeilen — ein Treffer
        // aus einer inzwischen gesperrten Kategorie findet keine Zeile (und keinen Rückfall darauf).
        let rows = lookupRows(
            results.live + results.movies + results.series, locks: requestedEpoch.snapshot
        )
        let live = resolve(results.live, favoriteIDs: results.favoriteChannelIDs, rows: rows)
        let movies = resolve(results.movies, favoriteIDs: results.favoriteChannelIDs, rows: rows)
        hitsEpoch = requestedEpoch
        hitsGeneration += 1
        liveHits = live.map(\.channel)
        movieHits = movies.map(\.channel)
        favoriteCardIDs = Set((live + movies).filter(\.isFavorite).map { cardIdentity($0.channel) })
        favoriteDirectoryIDs = results.favoriteSeriesIDs
        seriesHits = resolveKeepingSortKey(results.series, favoriteIDs: results.favoriteChannelIDs, rows: rows)
        // B-585: Verzeichnis-Treffer brauchen KEINE Auflösung gegen den Kanal-Cache — der
        // Snapshot trägt bereits alles, was Karte und Detail-Push benötigen.
        seriesDirectoryHits = results.m3uSeries
        TitleListSignpost.end(interval)
        isIntervalOpen = false
        notifyProbeShown()
        await loadCardArtwork(store: store)
    }

    /// B-876: Leert alle Treffer (die Suche läuft danach mit dem neuen Sperrstand neu).
    private func clearHits() {
        liveHits = []
        movieHits = []
        seriesHits = []
        seriesDirectoryHits = []
        favoriteCardIDs = []
        favoriteDirectoryIDs = []
        hitsGeneration += 1
        notifyProbeCleared()
    }

    /// B-585: Quellen, deren `.series`-Zeilen EPISODEN sind — nur für sie sucht der Katalog im
    /// Serien-Verzeichnis. Bei genau einer aktiven Quelle (B-440) ist das entweder leer oder
    /// genau diese eine.
    private var m3uSourceIDs: Set<UUID> {
        Set(sources.filter { $0.kind == .m3uURL }.map(\.id)).intersection(visibleSourceIDs)
    }

    /// Wie `resolve`, behält aber den Sortierschlüssel des Snapshots — siehe `seriesHits`.
    private func resolveKeepingSortKey(
        _ snapshots: [CachedChannelSnapshot], favoriteIDs: Set<String>, rows: [String: CachedChannel]
    ) -> [ResolvedSeriesHit] {
        snapshots.compactMap { snapshot in
            guard let channel = rows[snapshot.id] else { return nil }
            return ResolvedSeriesHit(
                channel: channel, sortKey: snapshot.sortKey, isFavorite: favoriteIDs.contains(snapshot.id)
            )
        }
    }

    /// Die Reihenfolge der Snapshots (Favoriten vorn) bleibt erhalten; das Favoriten-Flag kommt
    /// aus den Mengen des Katalogs (B-833).
    private func resolve(
        _ snapshots: [CachedChannelSnapshot], favoriteIDs: Set<String>, rows: [String: CachedChannel]
    ) -> [(channel: CachedChannel, isFavorite: Bool)] {
        snapshots.compactMap { snapshot in
            guard let channel = rows[snapshot.id] else { return nil }
            return (channel, favoriteIDs.contains(snapshot.id))
        }
    }

    /// Löst die Treffer-Snapshots gegen den lokalen Cache auf — **ein gebündelter Nachschlag je
    /// (Quelle, Art)** statt eines Abrufs je Treffer, und das Sperr-Urteil fällt in der Klammer der
    /// Zeilen (`CachedChannelLookup.channels(…, locks:)`). Die Gruppen-Identität MUSS mitgetragen
    /// werden: führt eine Playlist denselben `streamID` doppelt — einmal in
    /// einer ausgeblendeten, einmal in einer sichtbaren Gruppe —, bekommt der Treffer die exakte
    /// `groupTitle`-Zeile, nicht die irgendeiner anderen. Der Rückfall auf eine andere Zeile
    /// derselben Kennung kann seit B-876 keine gesperrte mehr liefern: Der Nachschlag gibt sie gar
    /// nicht erst zurück. Ein Lesefehler lässt die Treffer der betroffenen (Quelle, Art) weg.
    private func lookupRows(
        _ snapshots: [CachedChannelSnapshot], locks: ContentLockSnapshot
    ) -> [String: CachedChannel] {
        struct Target: Hashable {
            let sourceID: UUID
            let kind: ChannelKind
        }
        var grouped: [Target: [CachedChannelSnapshot]] = [:]
        for snapshot in snapshots {
            guard let sourceID = snapshot.sourceID else { continue }
            grouped[Target(sourceID: sourceID, kind: snapshot.kind), default: []].append(snapshot)
        }
        var resolved: [String: CachedChannel] = [:]
        for (target, group) in grouped {
            guard let rows = try? CachedChannelLookup.channels(
                in: modelContext, streamIDs: group.map(\.streamID), sourceID: target.sourceID,
                kind: target.kind, locks: locks
            ) else { continue }
            let byStreamID = Dictionary(grouping: rows, by: \.streamID)
            for snapshot in group {
                guard let matches = byStreamID[snapshot.streamID] else { continue }
                resolved[snapshot.id] = matches.first { $0.groupTitle == snapshot.groupTitle } ?? matches.first
            }
        }
        return resolved
    }

    // MARK: - Verlauf „Zuletzt gesucht" (B-460 Phase 5, Mockup 3e)
    //
    // Kein bestehender Suchverlauf im Projekt gefunden — als kleine, geräte-lokale Ergänzung
    // umgesetzt (`RecentSearchStore`/`RecentSearchHistory`, kein Datenmodell, kein Sync; Prompt-
    // Vorgabe). Gemerkt wird NUR bei explizitem Suchfeld-Submit (Return/Search-Taste), nicht bei
    // jedem Debounce-Tick — sonst würden Zwischen-Eingaben wie „ta"/„tat"/„tato" einzeln landen.

    /// Merkt die aktuelle Sucheingabe (Submit-Ausguss von `.onSubmit(of: .search)`).
    ///
    /// **B-876 PR 8:** Aus einer offenen Jugendschutz-Sitzung wird nie gemerkt
    /// (`ParentalControlModel.recordsSearchHistory`) — der Begriff stünde sonst auch nach dem
    /// Wieder-Sperren in der Liste. Bestehende Einträge bleiben.
    private func recordCurrentQueryInHistory() {
        guard parentalControl.recordsSearchHistory else { return }
        let trimmed = queryText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= CatalogSearcher.minimumQueryLength else { return }
        recentSearches = RecentSearchStore.record(trimmed, appDefaults)
    }

    /// Tap auf einen Verlauf-Eintrag: übernimmt den Begriff (`$queryText` löst die normale
    /// Debounce-Suche aus) und schiebt ihn wieder an Position „zuletzt".
    func selectRecentSearch(_ term: String) {
        queryText = term
        guard parentalControl.recordsSearchHistory else { return }
        recentSearches = RecentSearchStore.record(term, appDefaults)
    }

    /// Tap auf „X" — entfernt nur diesen Eintrag, keine laufende Suche betroffen.
    func removeRecentSearch(_ term: String) {
        recentSearches = RecentSearchStore.remove(term, appDefaults)
    }

    #if os(iOS)
    /// Erzwingt die durchgehende Leisten-Darstellung (Mockup 3e: Glas-Pille immer sichtbar) statt
    /// `.automatic`, das das Feld je nach Titel-Zustand zum reinen Lupen-Icon einklappen könnte.
    private var searchFieldPlacement: SearchFieldPlacement { .navigationBarDrawer(displayMode: .always) }
    #else
    private var searchFieldPlacement: SearchFieldPlacement { .automatic }
    #endif

}
