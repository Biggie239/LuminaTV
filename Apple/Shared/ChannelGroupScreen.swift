import SwiftUI
import IPTVPlayerSession
import SwiftData
import IPTVModels
import IPTVSync
import IPTVDesignSystem

/// Gepushtes Ziel EINER Gruppe (B-410 Teil 2 — Gruppen-Navigation): paginierte Kanal-Liste über
/// `ChannelCacheRepository.channels(sourceID:kind:groupTitle:limit:offset:)`, Fenstergröße 200,
/// Nachladen wenn die letzte sichtbare Zeile erscheint. Snapshot-basiert (`CachedChannelSnapshot`)
/// statt `@Query<CachedChannel>` — genau DAS ungedeckelte `@Query` über zehntausende Kanäle war der
/// AttributeGraph-Crash-Auslöser (B-410 Ursprungsfund). Aufrufer: `LiveListScreen` (kind: `.live`)
/// und `SourceChannelListView` (alle drei `ChannelKind`s einer Quelle).
///
/// **`ForEach`-Zeilen-Identität:** NICHT `CachedChannelSnapshot.id` direkt —
/// enthält dieselbe M3U-Playlist denselben Stream-Link mehrfach in derselben (Quelle, Art,
/// Gruppe)-Kombination, tragen beide Cache-Zeilen denselben `streamID`-Digest (SHA256 der URL),
/// `id` kollidiert. Doppelte `ForEach`-IDs sind undefined behavior (Flackern, falsches Zeilen-
/// Recycling) — siehe `ChannelGroupIndexedRow` unten.
struct ChannelGroupScreen: View {
    let sourceID: UUID
    let groupTitle: String?
    let kind: ChannelKind

    /// Für Routing (Serie/Xtream-VOD → Detail-Seite) und den Player-Aufruf wird die volle
    /// `Source` gebraucht (Credential-Referenz, `SourceKind`) — Muster `SourceChannelListView`:
    /// per `@Query` nachgeladen statt über zwei Navigationsebenen als `@Model` durchgereicht.
    @Query private var matchingSources: [Source]
    /// Klein (nur Favoriten DIESES sourceID+kind), NICHT der Kanal-Bestand selbst. Nicht mehr
    /// `private` (B-533 ②, Task 5, SE-0169): `ChannelGroupScreen+TVLayout.swift` beobachtet diese
    /// Query, um den ★-Bestand nach einem Favoriten-Toggle neu aufzulösen.
    @Query var favorites: [FavoriteChannel]

    /// Nicht mehr `private` (B-533 ②, Task 5): `+TVLayout.swift` braucht den Container für
    /// `ChannelCacheRepository.make(modelContainer:)` im ★-Filter-Ladepfad.
    @Environment(\.modelContext) var modelContext
    /// Nicht mehr `private` (B-903): `reloadAfterLiveSortChange` (`+Loading.swift`) liest neu nur
    /// außerhalb eines Imports.
    @Environment(ImportFlowController.self) var importController
    /// CINÉ-Redesign (B-460 Hellmodus-Fix): warmer Neutral-Hintergrund statt kaltem System-
    /// Listenhintergrund — Muster `SourceChannelListView`/`HiddenGroupsScreen`. Nicht mehr
    /// `private` (B-533 ②, Task 5): `+TVLayout.swift` braucht das Schema für `DesignTokens`.
    @Environment(\.colorScheme) var colorScheme
    /// B-876: Sperrstand der Senderlisten (Schicht B) — die Einzelsperre filtert nach dem Seitenabruf.
    @Environment(ParentalControlModel.self) var parentalControl
    /// B-787 PR 2: Raster für die iOS/iPadOS-Live-Liste (20/32 pt, Design.md „LiveTV „Jetzt"").
    /// Auf tvOS liefert der Schlüssel stets `nil`/`.regular` (siehe
    /// `CatalogGridScreen`-Präzedenzfall) und bleibt hier ungenutzt.
    /// Nicht `private` (B-787 PR 2): `ChannelGroupScreen+Loading.swift` liest ihn für die
    /// Live-Liste (s. `ChannelGroupIndexedRow`-Doku oben zur SwiftLint-Auslagerung).
    @Environment(\.horizontalSizeClass) var horizontalSizeClass
    /// Nicht mehr `private` (B-533 ②, Task 5, SE-0169): `+TVLayout.swift` filtert/zählt dieses
    /// Fenster für Alle/HD und den Kopfzeilen-Näherungswert.
    @State var channels: [CachedChannelSnapshot] = []
    /// B-607: Zu jeder sichtbaren Zeile ihre Position im ROHEN Katalog — parallel zu `channels`.
    ///
    /// Seit Promo-Platzhalter herausgefiltert werden, ist die Position in `channels` nicht mehr
    /// identisch mit dem Katalog-Offset. Genau diese Gleichsetzung trug bisher aber den
    /// Live-Zap-Kontext: `LiveZapContext.startIndex` ist ein roher Index, mit dem der
    /// Zap-Controller ein Fenster per `offset` NEU abfragt — und dabei ungefilterte Zeilen
    /// bekommt. Ohne diese Übersetzung zentrierte das Zapping auf den falschen Sender, sobald in
    /// der Gruppe ein Promo-Eintrag steht.
    /// Intern statt private (B-607, Datei-Split): der ausgelagerte Ladepfad
    /// (`ChannelGroupScreen+Loading.swift`) arbeitet auf diesem Zustand.
    @State var channelRawOffsets: [Int] = []
    /// Intern statt private (B-607, Datei-Split): der ausgelagerte Ladepfad
    /// (`ChannelGroupScreen+Loading.swift`) arbeitet auf diesem Zustand.
    @State var isLoadingInitial = true
    /// B-876: Für welche Lese-Epoche (Sperrstand plus Katalog-Zähler) `channels` gelesen wurden. Weicht
    /// sie ab (Wieder-Sperren, Import), zeigt die Ansicht **sofort** die neutrale Fläche, ehe das
    /// Neuladen zurückkehrt (`isDataPermitted`).
    @State var loadedLockEpoch: ContentLockEpoch?
    /// Nicht mehr `private` (B-533 ②, Task 5): steuert den Lade-Indikator der tvOS-Liste.
    @State var isLoadingMore = false
    /// Nicht mehr `private` (B-533 ②, Task 5): Abbruchbedingung der HD-Nachlade-Schleife.
    @State var reachedEnd = false
    /// B-618: Der LETZTE Ladeversuch dieser Epoche ist an einem Abfragefehler gescheitert.
    ///
    /// Strikt getrennt von `reachedEnd`: Dieses Flag bedeutet „hier ist gerade nichts gekommen",
    /// `reachedEnd` bedeutet „hier kommt nichts mehr". Vorher hat der Fehlerpfad `reachedEnd`
    /// gesetzt und damit einen vorübergehenden Fehlschlag als Katalogende festgeschrieben — die
    /// Liste hörte still mitten in der Gruppe auf. Das Flag ist ausschließlich Abbruchbedingung
    /// der Nachlade-Schleifen (iOS `fetchPage`, tvOS `tvLoadMoreForFilter`) und wird von jedem
    /// neuen Ladevorgang zurückgesetzt, damit ein einmaliger Fehler die Liste nicht dauerhaft
    /// blockiert.
    @State var lastLoadFailed = false
    /// Intern statt private (B-607, Datei-Split): der ausgelagerte Ladepfad
    /// (`ChannelGroupScreen+Loading.swift`) arbeitet auf diesem Zustand.
    @State var offset = 0
    /// Nicht mehr `private` (B-878 C): Das Raster prüft nach dem Schließen des Players den Anker.
    @State var selectedPlayback: ChannelPlaybackSelection?
    /// Nicht mehr `private` (B-533 ②, Task 5): `TVLiveChannelRow` braucht denselben Store wie die
    /// iOS-Zeile (EPG-Lifecycle 1:1, B-410/B-454).
    @State var nowNextStore: NowNextViewStore?
    /// B-878: Ansicht der Live-Kategorien („Liste" / „Raster"), gerätelokal und für alle Live-Kategorien
    /// gemeinsam. Ein gespeichertes `plain` ist der Altwert „EPG aus" (bis R8b-1). Rohwert, Auswertung in
    /// `liveChoice` (`+Loading.swift`).
    @AppStorage(LiveCategoryLayout.storageKey) var liveLayoutRaw = LiveCategoryLayout.list.rawValue
    /// B-898 R8b-2 (N5 = a): „Programm anzeigen", ein zweiter, unabhängiger gerätelokaler Wert. Leer = nie gesetzt;
    /// dann leitet `liveChoice` ihn aus dem Altwert der Ansicht ab.
    @AppStorage(LiveCategoryChoice.programmeStorageKey) var liveProgrammeRaw = ""
    /// B-903: Sortierwahl der Live-Senderliste — gerätelokal, ein Schlüssel für den ganzen
    /// Live-Bereich (wie `sortOrder.<kind>` bei Filmen und Serien). Das ist der WUNSCH (Häkchen im
    /// Menü); gelesen wird nach `loadedLiveSort`.
    @AppStorage(LiveChannelSortOrder.storageKey) var liveSortRaw = LiveChannelSortOrder.playlist.rawValue
    /// B-903: Die Ordnung, in der `channels` gerade gelesen wird. Ausschließlich `loadInitial()`
    /// schreibt sie, im selben synchronen Schritt wie `loadEpoch += 1` — Seitenabrufe, ★-Bestand
    /// und Zap-Kontext lesen nur diesen Wert, nie `liveSortRaw`. Sonst könnte eine Seite der alten
    /// Ordnung an eine Liste der neuen angehängt werden.
    @State var loadedLiveSort = LiveChannelSortOrder.playlist
    /// B-878 C: Speicher des EPG-Rasters — EINE Instanz je Bildschirm, entsteht beim ersten Betreten
    /// des Rasters und wird nie ersetzt, nur an Ort und Stelle invalidiert.
    @State var epgGridStore: EPGGridViewStore?
    /// B-878 C: Hat die Quelle Programmdaten? `nil` = noch nicht gelesen. Ohne Programm kein Raster.
    /// Vier Zustände statt `Bool?` — „Abfrage fehlgeschlagen" ist nicht „kein Programm". Die Zeilenhöhe
    /// (`rowLayoutMode`) und das grobe `sourceHasProgrammes` (Raster, Umschalter) folgen beide diesem einen Wert.
    @State var sourceSignal: SourceProgrammeSignal = .unknown
    /// B-905 PR 5d: die eine Schreibstelle des Quellsignals bei offenem Schalter (`SourceSignalGate`).
    @State var signalGate = SourceSignalGate()
    /// Testnähte (`ChannelGroupTestSeams.swift`); in der App immer `nil`.
    @Environment(\.sourceSignalReadOverride) var signalReadOverride
    @Environment(\.channelGroupStoreProbe) var storeProbe
    /// Lade-Generation (Muster `ImportFlowController.runEpoch`, B-211):
    /// dritte Ausprägung dieser Stale-Async-Klasse im Projekt — endet ein Import, während der
    /// Nutzer tief in der Gruppe steckt und `loadMore()` gerade eine Seite awaited, resettet
    /// `loadInitial()` `channels`/`offset`, aber der alte Seiten-Task lief bis dahin unbeirrt
    /// weiter und hätte seine VOR-Refresh-Seite sonst DANACH noch angehängt (vermischte/
    /// duplizierte Zeilen). Jede `fetchPage`-Anfrage fängt ihre Epoche ein; das Ergebnis wird nur
    /// angewendet, wenn die Epoche beim Rückkehren noch aktuell ist — `loadInitial()` erhöht sie.
    /// Intern statt private (B-607, Datei-Split): der ausgelagerte Ladepfad
    /// (`ChannelGroupScreen+Loading.swift`) arbeitet auf diesem Zustand.
    @State var loadEpoch = 0
    /// B-533④ Task 6: Gesamtzahl DIESER Live-Gruppe für den Zap-Kontext (`LiveZapContext
    /// .totalCount`) — ein billiger Read über die vorberechnete Gruppen-Tabelle (Spec 9a), NICHT
    /// über einen Channel-Scan. `nil` vor dem ersten Laden/für `kind != .live` (dort ungenutzt).
    /// Intern statt private (B-607, Datei-Split): der ausgelagerte Ladepfad
    /// (`ChannelGroupScreen+Loading.swift`) arbeitet auf diesem Zustand.
    @State var liveGroupChannelCount: Int?
    /// R8a-2: Gemessene Breite des Bildschirms (`onGeometryChange`, einmal je Bildschirm, nie je Zeile) — Rand, Titel
    /// und Logofeldklasse der Zeilen rechnen nach ihr, nie nach der Size Class (Plan 6.1). `0` bis zur ersten Messung.
    @State var windowWidth: CGFloat = 0

    #if os(tvOS)
    /// Filter-Chips Alle/HD/★ (B-533 ②, Task 5, Spec 8d) — geräte-lokaler View-State, NICHT
    /// persistiert (Spec-Vorgabe). `TVChannelFilter` lebt in `ChannelGroupScreen+TVLayout.swift`
    /// (tvOS-only, Muster `JumpWindowState`/`CatalogGroupGridScreen`s `#if os(tvOS)`-Block).
    @State var tvFilter: TVChannelFilter = .all
    /// ★-Chip-Bestand (Task 5): aufgelöste Favoriten DIESER Gruppe — separat von `channels`
    /// (Pagination-Fenster), weil Favoriten unabhängig vom geladenen Fenster/Offset ermittelt
    /// werden (`favoriteChannelSnapshots(kind:sourceIDs:)`, s. `+TVLayout.tvLoadFavorites`).
    /// B-876 PR 7a: mit **eigener** Lese-Epoche — die Epoche der Seitenlesung gilt nicht für diesen Bestand.
    /// B-903: zusätzlich an die Lade-Epoche gebunden (`tvFavoritesLoadEpoch`) — nach
    /// einem Umsortieren zeigt die Ansicht keinen Bestand der alten Ordnung.
    @State var tvFavorites = EpochBoundList<CachedChannelSnapshot>()
    /// B-903: Lade-Epoche, unter der `tvFavorites` gelesen wurde (`LoadEpochClaim.current`).
    @State var tvFavoritesLoadEpoch: Int?
    /// B-903: Kennung des zuletzt angeforderten ★-Abrufs — mehrere Auslöser
    /// (Filter, Favoriten, Sperrstand) laufen nebeneinander; übernommen wird nur der jüngste.
    @State var tvFavoritesRequest = 0
    /// Schützt die HD-Nachlade-Schleife gegen überlappende Zeilen- und Filter-Trigger — seit B-903
    ///  je Lade-Epoche: Ein Lauf einer ersetzten Liste sperrt den der neuen nicht.
    @State var tvFilterPageClaim = LoadEpochClaim()
    /// Aktiver Sender; die Liste hält ihn unter dem Kategorienkopf sichtbar.
    @FocusState var tvFocusedChannelID: String?
    /// B-878 D: Zählt hoch, wenn die Menü-Taste im Raster den Fokus auf den Ansicht-Umschalter
    /// zurückholen soll (erster Druck; der zweite verlässt die Kategorie).
    @State var tvLayoutFocusRequest = 0
    /// R8a-3: Haltung des Fokus auf dem gewählten Filter-Chip (`ChipFocusHold`). Liegt **hier**, nicht in der Chip-Reihe: Beim Tausch
    /// Liste → Leerzustand verliert die Reihe ihren eigenen Zustand (gemessen: ein dortiger `@State` war nach dem Sprung leer).
    @State var tvFilterFocusHold: ChipFocusHold?
    @Environment(\.accessibilityReduceMotion) var reduceMotion
    #endif
    /// Intern statt private (B-607, Datei-Split): der ausgelagerte Ladepfad paginiert damit.
    let pageSize = 200
    // B-440 „Quelle = Space": kein quellübergreifendes Profil-Aggregat mehr — `sourceID` (bereits
    // das explizite Scope-Argument dieses Screens) reicht als Filter.
    init(sourceID: UUID, groupTitle: String?, kind: ChannelKind) {
        self.sourceID = sourceID
        self.groupTitle = groupTitle
        self.kind = kind
        _matchingSources = Query(filter: #Predicate<Source> { $0.id == sourceID })
        let kindRaw = kind.rawValue
        _favorites = Query(
            filter: #Predicate<FavoriteChannel> {
                $0.sourceID == sourceID && $0.kindRawValue == kindRaw
            }
        )
    }

    /// Intern statt private (R8a-2): `ChannelGroupScreen+Page.swift` reicht sie an den Player-Presenter.
    var source: Source? { matchingSources.first }

    /// Nicht mehr `private` (B-533 ②, Task 5): `+TVLayout.swift` braucht dieselbe Favoriten-Menge
    /// wie die iOS-Zeile (Stern-Zustand je Kanal).
    var favoriteStreamIDs: Set<String> {
        Set(favorites.map(\.channelStreamID))
    }

    /// Kombiniert die Position im geladenen Fenster mit `channel.id` — eindeutig auch bei
    /// Duplikat-`streamID`s innerhalb derselben Seite (siehe Typ-Doku). Die Position bleibt
    /// stabil, solange eine Zeile sichtbar ist: `channels` wächst nur append-only (`loadMore`),
    /// bis ein `loadInitial`-Reset (Epoche hoch, `channels = []`) ohnehin ALLE Zeilen-Identitäten
    /// neu aufbaut — kein Fall, in dem sich der Index EINER bestehenden Zeile unter ihr ändert.
    private var indexedChannels: [ChannelGroupIndexedRow] {
        channels.enumerated().map { ChannelGroupIndexedRow(index: $0.offset, channel: $0.element) }
    }

    /// Nicht mehr `private` (B-533 ②, Task 5): `+TVLayout.swift`s Kopfzeile zeigt denselben
    /// Gruppennamen wie der iOS-Titel.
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

    /// Nicht mehr `private` (B-533 ②, Task 5): `+TVLayout.swift`s Zeilen routen denselben Player-
    /// Presenter wie die übrigen Senderlisten. `windowIndex`: Position in `channels`;
    /// die Übersetzung in den rohen Katalog sitzt in `LiveZapStartMapping`.
    func selectChannel(_ channel: CachedChannelSnapshot, windowIndex: Int? = nil) {
        // B-607: `windowIndex` ist die Position in der SICHTBAREN Liste (beide Aufrufer zählen in
        // `channels`); der Zap-Kontext braucht den rohen Katalog-Index. B-741: beides gehört auf
        // denselben Präsentationswert, sonst sieht der Cover-Aufbau die frische Position nicht.
        selectedPlayback = Self.liveSelection(
            channel: channel,
            windowIndex: windowIndex,
            channelRawOffsets: channelRawOffsets,
            liveSort: loadedLiveSort
        )
    }

    /// Film-/Serienzeilen setzen nur den Sender; Live-Taps gehen über `selectChannel`.
    private var selectedChannelBinding: Binding<CachedChannelSnapshot?> {
        Binding(
            get: { selectedPlayback?.channel },
            set: { newValue in
                selectedPlayback = newValue.map {
                    ChannelPlaybackSelection(channel: $0, rawCatalogOffset: nil)
                }
            }
        )
    }

    func list(title: String) -> some View {
        List {
            #if !os(tvOS)
            // R8a-2: Der Gruppenname ist die erste Zeile der Liste (Film- und Seriengruppen, ohne Umschalter; A8).
            // Diese Liste trägt den Rand selbst (Systemrand der Kartenliste, `contentMargins`): Der Titel steht auf
            // dessen Kante und rückt nicht ein zweites Mal ein (`appliesHorizontalMargin: false`).
            LeinwandPageTitle(
                verbatim: title, metrics: PageTitleMetrics(windowWidth: effectiveWindowWidth, kind: .pushed),
                appliesHorizontalMargin: false
            )
            .leinwandTitleRow()
            #endif
            ForEach(indexedChannels) { indexed in
                channelRow(for: indexed.channel)
                    // Ein-Schuss-Nachladen: feuert genau EINMAL, wenn die aktuell letzte Zeile im
                    // `List`/`ForEach` entsteht — wird `channels` neu befüllt (`loadInitial`),
                    // verschwindet diese Zeilen-Identität, ihr `.task` wird automatisch
                    // abgebrochen (kein manueller Epochen-Zähler nötig, Muster `ChannelRow`s
                    // eigener Zeilen-`.task`).
                    .task {
                        guard indexed.index == channels.count - 1 else { return }
                        await loadMore()
                    }
            }
            // B-493 Fix (b): am ForEach, nicht am List — sonst wirkungslos.
            .leinwandListRowBackground(colorScheme)
            if isLoadingMore {
                HStack {
                    Spacer()
                    ProgressView()
                    Spacer()
                }
                .leinwandListRowBackground(colorScheme)
            }
        }
    }

    // MARK: - Zeile (Routing + Favoriten-Toggle)

    @ViewBuilder
    private func channelRow(for channel: CachedChannelSnapshot) -> some View {
        let isFavorite = favoriteStreamIDs.contains(channel.streamID)
        Group {
            routedChannelRow(snapshot: channel, source: source, selectedChannel: selectedChannelBinding) { onTap in
                // R8a-2: Film- und Serienzeilen haben kein Programm — kompakte Zeile ohne Punkt (N7, N2); das entscheidet
                // die Inhaltsart in `ChannelRow` (`effectiveMode`), nicht dieser Aufrufer.
                ChannelRow(
                    channel: channel, nowNextStore: nowNextStore, isFavorite: isFavorite,
                    isLocked: parentalControl.marksLocked(channel), onTap: onTap
                )
            }
        }
        .contextMenu {
            favoriteToggleButton(for: channel, isFavorite: isFavorite)
            ParentalChannelLockMenuItem(channel: channel)
        }
        #if os(iOS)
        .swipeActions(edge: .trailing) {
            favoriteToggleButton(for: channel, isFavorite: isFavorite)
        }
        #endif
    }

    /// Nicht mehr `private` (B-787 PR 2): `ChannelGroupScreen+Loading.swift` nutzt denselben
    /// Button für die Live-Liste (s. `ChannelGroupIndexedRow`-Doku zur SwiftLint-Auslagerung).
    @ViewBuilder
    func favoriteToggleButton(for channel: CachedChannelSnapshot, isFavorite: Bool) -> some View {
        Button(
            isFavorite ? "Aus Favoriten entfernen" : "Zu Favoriten hinzufügen",
            systemImage: isFavorite ? "star.slash" : "star"
        ) {
            toggleFavorite(channel)
        }
    }

    /// Schreiben ist selten (Nutzer-Interaktion, kein Hot Path) — statt eines gecachten
    /// Store-Objekts reicht hier pro Aufruf ein frischer `FavoriteRepository` (Muster
    /// `SourceChannelListView`). B-440: kein `profileID` mehr — das Profil-Konzept wird abgelöst
    /// (`FavoriteRepository.toggle` hat einen `nil`-Default). Nicht mehr `private` (B-533 ②,
    /// Task 5): `TVLiveChannelRow`s Langdruck-Kontextmenü ruft denselben Toggle wie die iOS-Zeile.
    func toggleFavorite(_ channel: CachedChannelSnapshot) {
        let container = modelContext.container
        let streamID = channel.streamID
        let channelKind = channel.kind
        let sourceID = sourceID
        let lockBox = parentalControl.snapshotBox
        Task {
            do {
                try await FavoriteRepository.make(modelContainer: container).toggle(
                    channelStreamID: streamID, sourceID: sourceID, kind: channelKind, lockBox: lockBox
                )
            } catch {
                logQuietFailure(error, "ChannelGroupScreen.toggleFavorite")
            }
        }
    }
}

/// Siehe `ChannelGroupScreen`-Typ-Doku — `id` kombiniert Fenster-Position
/// und `channel.id`, damit Duplikat-`streamID`s innerhalb derselben Seite keine `ForEach`-ID-
/// Kollision auslösen.
///
/// **Ein Typ für beide `ChannelGroupScreen`-Dateien**: Diese `id`-Regel
/// ist kein Anzeige-Detail. Sie schützt Duplikat-Sender vor SwiftUI-Recyclingfehlern UND trägt
/// den Beweis, dass eine als „gleich" übersprungene Zeile noch ihren richtigen Zap-Offset hat
/// (siehe `ChannelRow.==`). Eine dritte Kopie hätte diese Invariante an einer weiteren Stelle
/// zu pflegen gegeben. Der frühere Namenskonflikt mit `PhoneChannelListSheet.swift` ist durch
/// eindeutige Namen aufgelöst (dort `PhoneSheetIndexedChannelRow`), nicht durch Duplizieren —
/// und ohne neue Datei, die die CocoaPods-Integration aus dem pbxproj reißen würde.
struct ChannelGroupIndexedRow: Identifiable {
    let index: Int
    let channel: CachedChannelSnapshot
    var id: String { "\(index)|\(channel.id)" }
}

extension ChannelGroupScreen {
    /// Ob ein Lauf der Epoche `epoch` noch schreiben darf: dieselbe Epoche **und** nicht von einer neueren Kennung seines
    /// `restartingTask` überholt (B-985). Die Marke braucht es, weil nicht jeder Nachfolger die Epoche erhöht: Öffnet sich ein
    /// Import, startet der neue Lauf gar kein `loadInitial`, und der alte schriebe sonst weiter. Außerhalb eines solchen
    /// Laufs (Nachladen, Sortierwechsel) zählt nur die Epoche.
    func isCurrentLoad(_ epoch: Int) -> Bool { epoch == loadEpoch && RestartingTaskRun.isCurrentRun }
}
