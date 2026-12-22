import SwiftUI
import IPTVModels
import IPTVSync
import IPTVMetadata
import IPTVPlayerSession
import IPTVDesignSystem

/// tvOS-Aufbau der LiveTV-Senderliste (B-533 ②, Task 5, Handoff-Design 8d):
/// `ChannelGroupScreen.channelListContent`/`.safeAreaInset` verzweigen per `#if os(tvOS)` hierher,
/// NUR für `kind == .live`. iOS/iPadOS verwenden ihre eigene Senderlisten-Hülle.
///
/// **EPG-/Pagination-Lifecycle unverändert:** `loadMore()`/`fetchPage` (B-410, 200er-Fenster),
/// `NowNextViewStore` (`rowAppeared`/`rowDisappeared`/`tick`/`loadIfNeeded`) laufen exakt wie
/// im iOS-Zweig — diese Datei fügt nur die Kopfzeile
/// (`tvHeader`), die Zeilenliste (`TVLiveChannelRow`) und die Filter-Chips Alle/HD/★ hinzu.
///
/// **Filter-Chips sind geräte-lokaler View-State (Spec-Vorgabe, NICHT persistiert):** Alle/HD
/// filtern die BEREITS geladene, paginierte `channels`-Fensterliste; ★ lädt separat die
/// aufgelösten Favoriten der Gruppe (`favoriteChannelSnapshots(kind:sourceIDs:)`, clientseitig
/// auf `groupTitle` gefiltert) — Favoriten sind unabhängig vom Pagination-Fenster/Offset
/// („Dutzende, nicht Tausende", Muster `FavoriteChannelLookup`).
extension ChannelGroupScreen {
    // MARK: - Kopfzeile (‹ LiveTV / Gruppenname / Zähler + Filter-Chips)

    /// **Kopf der Senderliste** (B-898 R8a-3, Plan 8): Brotkrume und Zähler in Meta (25), Titel in der Rolle Seitentitel
    /// (57) einzeilig mit Schrumpfen bis 80 %, Chips und Sortierknopf in der Leinwand-Sprache. Randlinie 80 ab Fensterkante
    /// (`tvCanvasEdges` am Bildschirm). Der Kopf bleibt ein `safeAreaInset` — er ist von der ersten Zeile aus erreichbar
    /// (am Ist belegt, Schritt 0).
    ///
    /// **Jugendschutz:** Der Gruppenname steht nur, wenn `title` ihn trägt. Der Bildschirm übergibt im verdeckten
    /// Zustand (Tor deckt nach einer neuen Sperre, Daten nicht mehr zulässig) einen leeren Wert — sichtbar wie für VoiceOver.
    /// Die Brotkrume „‹ Live-TV“ nennt keinen Gruppennamen.
    func tvHeader(title: String) -> some View {
        HStack(alignment: .center, spacing: Spacing.s24) {
            VStack(alignment: .leading, spacing: Spacing.s8) {
                // Dekorativer Breadcrumb, kein echter Zurück-Button (Muster `TVPosterGridChrome`) —
                // String-Interpolation statt `Text` + `Text` (seit tvOS 26 deprecated).
                Text("‹ \(Text(AppTab.liveTV.title))")
                    .font(TextRole.meta.font(isTV: true))
                    .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
                Text(verbatim: title)
                    .font(TextRole.pageTitle.font(isTV: true))
                    .foregroundStyle(DesignTokens.primaryText(for: colorScheme))
                    .lineLimit(1)
                    .minimumScaleFactor(TextRole.displayMinimumScaleFactor)
                    .accessibilityAddTraits(.isHeader)
                // Näherungswert (Wichtige Rahmenbedingung B-533 ②): die Größe des geladenen
                // Fensters, wächst mit jeder nachgeladenen Seite bis zum echten Gruppenende —
                // UNABHÄNGIG vom aktiven Filter (nennt nie die Filtermenge, kein neuer Count-Query).
                Text(CountedText.stations(channels.count))
                    .font(TextRole.meta.font(isTV: true))
                    .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
            }
            Spacer(minLength: Spacing.s24)
            GenreChipRow(
                selection: tvFilterSelection,
                genres: tvFilterGenres,
                horizontalPadding: 0,
                verticalPadding: 0,
                // R8a-3: Bei einem Filter ohne Treffer bleibt der Fokus auf dem gewählten Chip (`ChipFocusHold`).
                contentIsEmpty: tvVisibleChannels.isEmpty,
                focusHold: $tvFilterFocusHold
            )
            // B-878 (Nutzerwunsch 2026-11-14): Die Ansicht sitzt am rechten Rand, auf Höhe der
            // Filter-Pillen — wie die Sprach-Pillen in der LiveTV-Übersicht.
            tvLayoutChipRow
                .fixedSize(horizontal: true, vertical: false)
            // B-903: Sortierknopf der Kataloge am rechten Ende.
            TVSortCircleButton(
                current: LiveChannelSortOrder(storedValue: liveSortRaw),
                options: LiveChannelSortOrder.allCases,
                label: Self.liveSortLabel
            ) { liveSortRaw = $0.rawValue }
        }
        .padding(.horizontal, tvEdge)
        .padding(.top, Spacing.s40)
        .padding(.bottom, Spacing.s24)
        .background(DesignTokens.background(for: colorScheme))
    }

    /// Randlinie 80 ab Fensterkante (`GridMetrics`, Plan 4.2) — dieselbe Zahl für Kopf, Liste und Raster.
    var tvEdge: CGFloat { GridMetrics(windowWidth: 1_920, isTV: true).margin }

    /// B-878, R8b-2 (N4 = b): „Ansicht: Liste · Raster“ als Chips und daneben der eigene Chip „Programm“ — eigene Zeile mit
    /// sichtbarer Beschriftung, getrennt von den Filtern Alle/HD/★ (die Filter wirken auf die Zeilen, die Ansicht auf ihren
    /// Inhalt). Ohne Programmdaten entfallen die Ansicht-Chips (Gruppe „Ansicht“ samt Beschriftung) und der Chip „Programm“
    /// nur bei nachweislich fehlendem Programm; nichts davon ist je `.disabled`.
    /// Für VoiceOver eine Gruppe „Ansicht“; die sichtbare Beschriftung wäre sonst doppelt.
    @ViewBuilder
    private var tvLayoutChipRow: some View {
        HStack(spacing: Spacing.s24) {
            if !offeredLiveViews.isEmpty {
                HStack(spacing: Spacing.s16) {
                    Text("Ansicht")
                        .font(TextRole.meta.font(isTV: true))
                        .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
                        .accessibilityHidden(true)
                    // `focusRequest`: Die Menü-Taste im Raster holt den Fokus hierher zurück (B-878 D).
                    GenreChipRow(
                        selection: tvLayoutSelection,
                        genres: offeredLiveViews.map(\.localizedTitle),
                        horizontalPadding: 0,
                        verticalPadding: 0,
                        focusRequest: tvLayoutFocusRequest
                    )
                }
                .accessibilityElement(children: .contain)
                .accessibilityLabel(Text("Ansicht"))
            }
            if LiveCategoryChoice.programmeSwitchApplies(signal: sourceSignal) {
                tvProgrammeChip
            }
        }
    }

    /// Der Chip „Programm“: ein Schalter als Chip (gewählt = Programm an). Der Auswahlzustand steht in der Füllung des Chips
    /// **und** in der Ansage („Programm anzeigen, Schalter, An/Aus“). Im Raster bleibt er fokussierbar und wirkungslos auf
    /// die Ansicht — der Wert gilt wieder in der Liste (nie `.disabled` an einem Fokusziel); die Ansage sagt das dazu.
    private var tvProgrammeChip: some View {
        let isOn = liveChoice.showsProgramme
        return Button {
            liveProgrammeSelection.wrappedValue.toggle()
        } label: {
            Text("Programm")
        }
        .buttonStyle(.leinwandChip(isSelected: isOn))
        .accessibilityLabel(Text("Programm anzeigen"))
        .accessibilityValue(Text(isOn ? "An" : "Aus"))
        .accessibilityHint(liveLayout == .grid ? Text("Gilt in der Listenansicht.") : Text(verbatim: ""))
        .accessibilityAddTraits(.isToggle)
    }

    /// Chip-Beschriftung ↔ Ansicht über dieselbe Auswahl wie der iOS-Umschalter (`liveViewSelection` stellt den
    /// Now/Next-Store vor dem Zweigwechsel um).
    private var tvLayoutSelection: Binding<String> {
        Binding(
            get: { liveViewSelection.wrappedValue.localizedTitle },
            set: { label in
                guard let view = offeredLiveViews.first(where: { $0.localizedTitle == label }) else {
                    return
                }
                liveViewSelection.wrappedValue = view
            }
        )
    }

    private var tvAllLabel: String { String(localized: "Alle") }
    private var tvHDLabel: String { "HD" }
    private var tvFavoritesLabel: String { "★" }
    private var tvFilterGenres: [String] { [tvAllLabel, tvHDLabel, tvFavoritesLabel] }

    private func tvFilterCase(forLabel label: String) -> TVChannelFilter {
        switch label {
        case tvHDLabel: return .hd
        case tvFavoritesLabel: return .favorites
        default: return .all
        }
    }

    private func tvFilterLabel(for filter: TVChannelFilter) -> String {
        switch filter {
        case .all: return tvAllLabel
        case .hd: return tvHDLabel
        case .favorites: return tvFavoritesLabel
        }
    }

    private var tvFilterSelection: Binding<String> {
        Binding(
            get: { tvFilterLabel(for: tvFilter) },
            set: { tvFilter = tvFilterCase(forLabel: $0) }
        )
    }

    // MARK: - Sichtbare Zeilen (Filter Alle/HD/★)

    /// Alle/HD filtern die geladene Pagination-Fensterliste (`channels`); ★ zeigt den separat
    /// geladenen Favoriten-Bestand (`tvFavoriteSnapshots`, s. `tvLoadFavorites`).
    /// Der ★-Bestand, soweit er unter der aktuellen Lese-Epoche gelesen wurde — sonst synchron leer.
    private var tvFavoriteSnapshots: [CachedChannelSnapshot] {
        // B-903: nur der Bestand der aktuellen Lade-Epoche (Ordnung), nie einer ersetzten Liste.
        LoadEpochClaim.current(
            tvFavorites.visible(for: parentalControl.lockEpoch), loadedFor: tvFavoritesLoadEpoch, now: loadEpoch
        )
    }

    private var tvVisibleChannels: [CachedChannelSnapshot] {
        switch tvFilter {
        case .all: return channels
        case .hd: return channels.filter { ChannelQualityBadge.isHD(name: $0.name) }
        case .favorites: return tvFavoriteSnapshots
        }
    }

    /// B-533④: `absoluteOffset` trägt zusätzlich zu `index`
    /// (Position in der GEFILTERTEN, gerenderten Liste — `ForEach`-Identität/Nachlade-Trigger) die
    /// wahre Position im rohen Pagination-Fenster (`channels`) — Muster
    /// `CatalogChannelIndexedRow.absoluteOffset` (`CatalogGroupGridScreen.swift`). Für `.all` sind
    /// beide identisch. Für `.hd` weicht `index` (Position in der gefilterten Teilmenge) von der
    /// wahren `channels`-Position ab — genau DAS lieferte `channels.firstIndex(of:)` im Kontext-
    /// Builder vorher implizit falsch bei Equatable-gleichen Duplikaten; jetzt reicht der Tap den
    /// echten Wert direkt durch. Für `.favorites` bewusst `nil` (Favoriten liegen außerhalb des
    /// geladenen Fensters, s. `ChannelGroupScreen`-Kontext-Builder-Doku) — graceful `liveZap ==
    /// nil` bleibt dort erhalten.
    private var tvIndexedVisibleChannels: [TVIndexedChannelRow] {
        switch tvFilter {
        case .all:
            return channels.enumerated()
                .map { TVIndexedChannelRow(index: $0.offset, channel: $0.element, absoluteOffset: $0.offset) }
        case .hd:
            return channels.enumerated()
                .filter { ChannelQualityBadge.isHD(name: $0.element.name) }
                .enumerated()
                .map {
                    TVIndexedChannelRow(
                        index: $0.offset, channel: $0.element.element, absoluteOffset: $0.element.offset
                    )
                }
        case .favorites:
            return tvFavoriteSnapshots.enumerated()
                .map { TVIndexedChannelRow(index: $0.offset, channel: $0.element, absoluteOffset: nil) }
        }
    }

    // MARK: - Liste

    /// `showsProgramme == false` ist „EPG aus" (B-878): dieselben Zeilen mit `nowNextStore: nil`.
    func tvLiveChannelList(showsProgramme: Bool) -> some View {
        tvFilteredContent {
            tvScrollList(showsProgramme: showsProgramme)
        }
    }

    // MARK: - Raster (B-878 D)

    /// **Spuren des Rasters aus denselben sichtbaren Zeilen wie die Liste**: Alle/HD
    /// aus dem geladenen Fenster mit der wahren Fensterposition (`absoluteOffset`), ★ aus dem
    /// Favoriten-Bestand mit `windowIndex: nil`. Die Kennungen entsprechen `TVIndexedChannelRow.id`.
    var tvGridRows: [EPGGridRow] {
        Self.gridRows(entries: tvIndexedVisibleChannels.map { (channel: $0.channel, windowIndex: $0.absoluteOffset) })
    }

    /// Liste und Raster teilen sich den Leerzustand des Filters und das Nachladen beim Filterwechsel —
    /// das Raster braucht beides genauso (★ lädt seinen eigenen Bestand, HD überspringt Seiten
    /// ohne Treffer).
    func tvFilteredContent<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        Group {
            if tvVisibleChannels.isEmpty {
                tvEmptyFilterState
            } else {
                content()
            }
        }
        // Filter-Wechsel: ★ lädt seinen eigenen Bestand; Alle/HD stoßen die Nachlade-Schleife an,
        // WENN das aktuell geladene Fenster (noch) keinen Treffer zeigt (sonst gäbe es keine Zeile,
        // an deren `.task` `tvLoadMoreForFilter()` unten hängen könnte — s. Typ-Doku).
        .task(id: tvFilter) {
            switch tvFilter {
            case .favorites:
                await tvLoadFavorites()
            case .all, .hd:
                guard tvVisibleChannels.isEmpty, !reachedEnd else { return }
                await tvLoadMoreForFilter()
            }
        }
        // Favoriten-Toggle (Gedrückt halten, `TVLiveChannelRow.contextMenu`) ändert `favorites`
        // (`@Query`) — auf dem ★-Tab muss die separat geladene Liste dem sofort folgen, sonst
        // bliebe ein gerade entfernter Favorit sichtbar. Muster `favoriteIDs: [UUID]`
        // (`FavoritesScreen`/`LiveListScreen`): Modell-Arrays direkt zu beobachten ist nicht das
        // Bestands-Muster — die ID-Projektion ist es.
        .task(id: favorites.map(\.id)) {
            guard tvFilter == .favorites else { return }
            await tvLoadFavorites()
        }
        // B-876 PR 7a: Eine neue Lese-Epoche (Wieder-Sperren, Import) liest den ★-Bestand neu.
        .restartingTask(id: parentalControl.lockEpoch) {
            guard tvFilter == .favorites else { return }
            await tvLoadFavorites()
        }
    }

    private func tvScrollList(showsProgramme: Bool) -> some View {
        ScrollViewReader { scrollProxy in
            ScrollView {
                LazyVStack(spacing: Spacing.s20) {
                    ForEach(tvIndexedVisibleChannels) { indexed in
                        tvChannelRow(for: indexed, showsProgramme: showsProgramme)
                            .id(indexed.id)
                            .focused($tvFocusedChannelID, equals: indexed.id)
                            .task {
                                guard tvFilter != .favorites, indexed.index == tvVisibleChannels.count - 1 else {
                                    return
                                }
                                await tvLoadMoreForFilter()
                            }
                    }
                    if tvFilter != .favorites, isLoadingMore {
                        ProgressView()
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, Spacing.s12)
                            .accessibilityLabel(Text("Weitere Sender werden geladen"))
                    }
                    tvFootnote
                        .padding(.top, Spacing.s12)
                }
                .padding(.horizontal, tvEdge)
                .padding(.top, Spacing.s8)
                .padding(.bottom, Spacing.s64)
            }
            // `safeAreaInset` zeichnet den Kategorienkopf über der ScrollView. Die automatische
            // tvOS-Scrolllogik berücksichtigt diesen Zusatzbereich nicht in jedem Fokuswechsel;
            // der sichtbare Fokus konnte deshalb beim Hochscrollen hinter den Kopf geraten.
            .onChange(of: tvFocusedChannelID) { _, channelID in
                guard let channelID else { return }
                if reduceMotion {
                    scrollProxy.scrollTo(channelID, anchor: .center)
                } else {
                    withAnimation(.easeOut(duration: 0.18)) {
                        scrollProxy.scrollTo(channelID, anchor: .center)
                    }
                }
            }
        }
    }

    /// B-533④: `onSelect` reicht `indexed.absoluteOffset` (die
    /// wahre `channels`-Fensterposition) an `selectChannel(_:windowIndex:)` durch — statt den
    /// Zap-Kontext-Builder später über `channels.firstIndex(of:)` raten zu lassen.
    @ViewBuilder
    private func tvChannelRow(for indexed: TVIndexedChannelRow, showsProgramme: Bool) -> some View {
        let channel = indexed.channel
        let isFavorite = favoriteStreamIDs.contains(channel.streamID)
        TVLiveChannelRow(
            channel: channel,
            nowNextStore: showsProgramme ? nowNextStore : nil,
            isFavorite: isFavorite,
            isLocked: parentalControl.marksLocked(channel),
            // R8a-3 (N7): derselbe Modus wie auf iPhone und iPad — eine Quelle der Zeilenhöhe.
            layoutMode: rowLayoutMode(showsProgramme: showsProgramme),
            onSelect: { selectChannel(channel, windowIndex: indexed.absoluteOffset) },
            onToggleFavorite: { toggleFavorite(channel) }
        )
    }

    /// Leerzustand des Filters. **Füllt die ganze Fläche** (R8a-3, Messtest „HD-Leerzustand"): Ein Inhalt in nur 240 pt Höhe ließ den
    /// Container die Einheit aus Kopf und Inhalt mittig setzen — der Kopf rutschte 213 pt nach unten. Mit voller Fläche bleibt der Kopf
    /// stehen, der Weg in den Kopf bleibt. **Das hält den Fokus nicht:** Der Tausch Liste → Leerzustand lässt tvOS den Fokus neu
    /// vergeben (er fiel von „HD“ auf „Alle“); den Fokus hält `GenreChipRow` über `ChipFocusHold` (Parameter `contentIsEmpty`).
    private var tvEmptyFilterState: some View {
        VStack(spacing: Spacing.s16) {
            Image(systemName: tvFilter == .favorites ? "star.slash" : "tv.slash")
                .font(TextRole.rowTitle.font(isTV: true))
                .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
            Text(tvEmptyFilterMessage)
                .font(TextRole.lineTitle.font(isTV: true))
                .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var tvEmptyFilterMessage: LocalizedStringKey {
        switch tvFilter {
        case .all: return "Keine Sender in dieser Gruppe"
        case .hd: return "Keine HD-Sender in dieser Gruppe"
        case .favorites: return "Keine Favoriten in dieser Gruppe"
        }
    }

    /// Ohne Zapp-Hinweis (Produktentscheid-Dokument #8: Zapping gehört zum Player-Teilprojekt).
    private var tvFootnote: some View {
        // B-876 PR 8: Mit offener Sitzung kommt „Sender sperren" ins Menü — der Hinweis nennt es dann.
        Text(parentalControl.canOfferLocking
            ? LocalizedStringKey("Auswählen: Sender starten · Gedrückt halten: Favorit oder Sperre")
            : LocalizedStringKey("Auswählen: Sender starten · Gedrückt halten: Zu Favoriten ★"))
            .font(TextRole.meta.font(isTV: true))
            .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
    }

    // MARK: - Nachladen (HD-Filter, Muster B-513-Promo-Skip)

    /// Lädt weitere Seiten (bestehendes `loadMore()`, UNVERÄNDERT), bis entweder eine neue Zeile
    /// zum aktiven Filter passt oder das Gruppenende erreicht ist — sonst wirkte eine Gruppe mit
    /// sparsam verteilten HD-Sendern leer, obwohl weitere Seiten noch Treffer enthalten (Spec-
    /// Vorgabe „leere gefilterte Seiten überspringen bis Treffer/EOF"). No-op für ★ (kein
    /// Pagination-Fenster, s. Typ-Doku). `tvIsResolvingFilterPage` verhindert überlappende Läufe,
    /// falls Zeilen-Trigger UND Filter-Wechsel-Trigger gleichzeitig feuern.
    func tvLoadMoreForFilter() async {
        guard tvFilter != .favorites, !reachedEnd else { return }
        // B-903: Die Schleife gehört zu EINER Lese-Epoche. Nach einem
        // Neuladen (Umsortieren, Import) zählte `before` sonst die alte Liste und die Schleife lüde
        // unter der neuen Epoche weiter. Auch die Sperre gegen Überlappung gilt je Epoche: Ein noch
        // wartender Lauf der alten Liste darf den ersten Lauf der neuen nicht aussperren, und nur der
        // Besitzer gibt sie frei.
        let epoch = loadEpoch
        guard tvFilterPageClaim.claim(epoch) else { return }
        defer { tvFilterPageClaim.release(epoch) }
        while !reachedEnd, isCurrentLoad(epoch), !Task.isCancelled {
            let before = tvVisibleChannels.count
            await loadMore()
            guard isCurrentLoad(epoch) else { return }
            // `lastLoadFailed` ist seit B-618 zwingend Teil der Abbruchbedingung: Ein Ladefehler
            // setzt `reachedEnd` nicht mehr, diese Schleife drehte sonst bei anhaltendem Fehler
            // ununterbrochen weiter. BEWUSST nicht im Guard oben — dort würde ein stehendes Flag
            // `loadMore()` gar nicht erst erreichen, und da nur `fetchPage` das Flag löscht, wäre
            // der HD-Filter nach einem einzigen vorübergehenden Fehler bis zum Screen-Neuaufbau
            // tot. So bleibt es bei genau einem Versuch je Auslöser, wie auf iOS.
            if tvVisibleChannels.count > before || reachedEnd || lastLoadFailed { break }
        }
    }

    /// ★-Bestand (seit B-903): `liveGroupFavorites` liest die Favoriten DIESER Gruppe in der Datenbank,
    /// in derselben Ordnung wie die Seite. Vorher kamen alle Favoriten der Quelle, gedeckelt vor dem
    /// Gruppenfilter, und wurden hier gefiltert. Den leeren Legacy-Gruppentitel (`""` → „Ohne
    /// Gruppe") faltet das Repository jetzt selbst, wie in der Seitenabfrage.
    func tvLoadFavorites() async {
        let cache = await ChannelCacheRepository.makeBackground(modelContainer: modelContext.container)
        // Vor dem gemeinsamen Abrufzähler (B-985): Ein abgebrochener oder von einer neueren Kennung
        // überholter Lauf darf die Nummer nicht mehr erhöhen, sonst verdrängt er den gültigen Abruf seines Nachfolgers.
        guard !Task.isCancelled, RestartingTaskRun.isCurrentRun else { return }
        let sourceID = sourceID
        let kind = kind
        let groupTitle = groupTitle
        // B-903: ★ folgt der Ordnung der Liste — gelesen in der Gruppe, sortiert wie die Seite
        // (`liveGroupFavorites`, faltet den leeren Gruppentitel selbst).
        let order = loadedLiveSort
        let epoch = loadEpoch
        // Filterwechsel, Favoriten-Änderung und Sperrstand stoßen je einen Abruf
        // an. Ein älterer, später zurückkehrender Abruf brächte sonst einen gerade entfernten
        // Favoriten zurück — auch über den Fehlerweg (leeres Ergebnis).
        tvFavoritesRequest += 1
        let request = tvFavoritesRequest
        // B-876 PR 7a: gefilterter Leseweg (Urteil in der Klammer der Zeilen, auch Einzelsperren), unter
        // der beim Start erfassten Epoche; ein Ergebnis anderer Epoche oder nach Abbruch wird verworfen.
        let model = parentalControl
        guard let loaded = await EpochBoundList<CachedChannelSnapshot>.read(current: { model.lockEpoch }, { locks in
            guard kind == .live else { return [] }
            return (try? await cache.liveGroupFavorites(
                sourceID: sourceID, groupTitle: groupTitle, order: order, locks: locks
            )) ?? []
        }) else { return }
        // B-903: Ein Rücklauf aus einer ersetzten Lese-Epoche (A → Z → A) wird verworfen —
        // geprüft an der Schreibstelle.
        guard request == tvFavoritesRequest, isCurrentLoad(epoch), order == loadedLiveSort else { return }
        tvFavorites = loaded
        tvFavoritesLoadEpoch = epoch
    }
}

/// Filter-Auswahl der Senderliste (Task 5) — lebt tvOS-only neben `TVLiveChannelRow`/dieser
/// Extension (Muster `JumpWindowState` in `Apple/Shared/JumpWindowState.swift`: ein `#if os(tvOS)`-Block
/// in `ChannelGroupScreen.swift` hält den zugehörigen `@State`, der TYP selbst wird hier definiert).
enum TVChannelFilter: Equatable, Sendable {
    case all, hd, favorites
}

/// Siehe `ChannelGroupScreen.IndexedChannelRow`-Doku — eigene, tvOS-lokale
/// Definition (Muster `CatalogChannelIndexedRow`/`ChannelGroupScreen`: `id` kombiniert Fenster-
/// Position und `channel.id`, damit Duplikat-`streamID`s innerhalb derselben Seite keine
/// `ForEach`-ID-Kollision auslösen). `index` zählt hier innerhalb der GEFILTERTEN Liste, nicht
/// des rohen `channels`-Fensters — der Nachlade-Trigger vergleicht bewusst gegen
/// `tvVisibleChannels.count - 1`.
///
/// `absoluteOffset` (B-533④): die wahre Position DIESES Kanals im
/// rohen Pagination-Fenster (`channels`), unabhängig vom aktiven Filter — s.
/// `tvIndexedVisibleChannels`-Doku. Wird 1:1 an `selectChannel(_:windowIndex:)` durchgereicht statt
/// den Zap-Kontext-Builder raten zu lassen (`channels.firstIndex(of:)`, kollidiert bei Equatable-
/// gleichen Duplikat-Kanälen mit der Position des ERSTEN Duplikats).
private struct TVIndexedChannelRow: Identifiable {
    let index: Int
    let channel: CachedChannelSnapshot
    let absoluteOffset: Int?
    var id: String { "\(index)|\(channel.id)" }
}
