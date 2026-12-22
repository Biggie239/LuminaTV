import SwiftUI
import SwiftData
import IPTVModels
import IPTVSync
import IPTVPlayerSession
import IPTVDesignSystem

// B-898 R8a-2 — Seitenaufbau der Senderliste (Tor, Titel, Leiste, Lade- und Leerzustand), abgetrennt von
// `ChannelGroupScreen.swift` (SwiftLint `type_body_length`). Rein organisatorisch; die Member sind modul-intern statt
// `private` (SE-0169 bindet `private` an die Datei).
extension ChannelGroupScreen {
    /// Breite, nach der Rand, Titel und Logofeld rechnen: die gemessene Fensterbreite. Vor der ersten Messung trägt die
    /// Size Class nur als Anfangswert, danach gilt allein die Breite (Muster `CatalogGroupGridScreen`).
    var effectiveWindowWidth: CGFloat {
        GridMetrics.resolvedWindowWidth(measured: windowWidth, isRegularSizeClass: horizontalSizeClass == .regular)
    }

    /// `isCovered`: Das Tor hält den Inhalt nach einer neuen Sperre bis zum Ergebnis der Prüfung verdeckt weiter
    /// gerendert. Der Gruppenname — **sichtbar wie semantisch** — gilt dann nicht (und auch nicht, solange die Daten der
    /// Ansicht nicht mehr zum Sperrstand passen, `isDataPermitted`): Die Abdeckung verbirgt nur das Bild, der
    /// `navigationTitle` ginge sonst weiter an VoiceOver und das Rücksprung-Menü. Nur der **Wert** wechselt, nie der
    /// Aufbau (R8a-2, Plan 6.1; Muster `CatalogGroupGridScreen.unlockedBody`).
    @ViewBuilder
    func unlockedBody(isCovered: Bool) -> some View {
        withLifecycle(pageChrome(isCovered: isCovered))
            .reportingStores(to: storeProbe, nowNext: nowNextStore, grid: epgGridStore)
    }

    @ViewBuilder
    private func pageChrome(isCovered: Bool) -> some View {
        let shownTitle = isCovered || !isDataPermitted ? "" : navigationTitleText
        screenContent(title: shownTitle)
        #if os(tvOS)
        .safeAreaInset(edge: .top, spacing: 0) {
            // B-533 ②, PR #167: der 8d-Header (Breadcrumb/Zähler/Alle-HD-★-Chips)
            // gehört NUR zur LiveTV-Senderliste. Auf Apple TV wird `ChannelGroupScreen` nur von
            // `LiveListScreen` (`kind: .live`) aufgerufen; `.vod`/`.series` kämen ausschließlich über
            // `SourceChannelListView`, und die ist auf Apple TV nicht erreichbar (R12 PR A).
            if kind == .live {
                tvHeader(title: shownTitle)
            }
        }
        // R8a-3: Rand 80 ab Fensterkante für die Live-Liste samt Kopf und Raster (Begründung am Modifier). Film- und
        // Serienlisten dieses Bildschirms behalten den Sicherheitsrand.
        .tvCanvasEdges(isActive: kind == .live)
        #else
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { windowWidth = $0 }
        #endif
        // CINÉ-Redesign (B-460 Hellmodus-Fix): siehe `colorScheme`-Doku oben.
        .leinwandFormBackground(colorScheme)
        #if os(tvOS)
        .navigationTitle("")
        .inlineNavigationTitle()
        #else
        // R8a-2: Die Leiste zeichnet keinen Titel; der Gruppenname steht als erste Zeile des Inhalts. Der Leistenname
        // (VoiceOver, Rücksprung-Menü) fällt mit dem Tor weg — vorher stand dort der maschinelle Name der
        // Navigationsebene (`NavigationStackHosting`, Hinweis 1 aus Schritt 0).
        .leinwandPageBar(verbatim: shownTitle)
        #endif
    }

    @ViewBuilder
    private func withLifecycle<Content: View>(_ content: Content) -> some View {
        content
        // B-533④ Task 2: Poster (Kanal-Logo) + Sendergruppe; `liveZap` seit ⑤ Task 3 plattformübergreifend befüllt.
        .channelPlayerPresenter(
            selection: $selectedPlayback,
            source: { _ in source },
            context: { selection in
                var overlayContext = PlayerOverlayContext(
                    posterURL: selection.channel.logoURL,
                    categoryLabel: groupTitle
                )
                // B-741: Tap-Offset kommt mit dem Präsentationswert. Nicht aus Senderdaten
                // rekonstruieren — Kennungen dürfen mehrfach vorkommen — und nicht aus einem
                // parallelen `@State` lesen, den der Cover-Aufbau noch nicht sieht.
                overlayContext.liveZap = LiveZapStartMapping.context(
                    kind: kind,
                    sourceID: sourceID,
                    groupTitle: groupTitle,
                    rawCatalogOffset: selection.rawCatalogOffset,
                    totalCount: liveGroupChannelCount,
                    order: selection.liveSort
                )
                return overlayContext
            }
        )
        // Lädt beim ersten Erscheinen (Startwert `false`)
        // und erneut, sobald ein Import-Lauf endet (`isPresented` → false) — Muster
        // `LiveListScreen`/`SourceChannelListView`, vorher fehlte dieser Trigger hier.
        .restartingTask(id: ChannelGroupLoadID(
            importPresented: importController.isPresented, lockEpoch: parentalControl.lockEpoch
        )) {
            guard !importController.isPresented else { return }
            // Vor dem Seiten-Fetch initialisieren: damit kann B-454 jede zurückkehrende Live-
            // Seite sofort einreihen, ohne Rennen gegen einen unabhängigen View-Task. Die Zeilen-
            // Task-ID (`storeReady`) bleibt als Schutz für andere Aufbaupfade bestehen.
            if nowNextStore == nil {
                nowNextStore = NowNextViewStore(container: modelContext.container, sourceID: sourceID)
                // B-878: Wer mit „EPG aus" hereinkommt, startet pausiert; der Store bleibt bestehen.
                applyProgrammeLoading()
            }
            // B-878 C: Quellensignal vor den Sendern lesen — bis dahin steht der Ladeindikator,
            // ein gespeichertes Raster blitzt also nicht erst als Liste auf.
            // Ein Import hat geendet: Das Raster liest neu (Plan §2 Regel 2), ohne neue Instanz. Ein inzwischen
            // ersetzter Auftrag bricht nach der Quellabfrage ab, s. `runLifecycleReload`.
            // Der Rasterstand beim Auftragsbeginn (Z Q4): Wurde das Raster seither ersetzt, leert dieser Auftrag es nicht.
            await Self.runLifecycleReload(
                refreshSignal: { await refreshSourceProgrammeSignal() }, gridMarker: { epgGridStore?.lifecycleMarker() },
                invalidateGrid: { epgGridStore?.invalidateForLifecycle(since: $0) }, loadList: { await loadInitial() })
        }
        .task { await followSourceSignalEvents() } // B-905 PR 5d: offen liest jedes Ereignis das Quellsignal neu
        .onAppear {
            // B-878: Im Aus-Modus bleibt der Store pausiert (`resume()` würde sichtbare Einträge
            // laden, die es in dieser Ansicht gar nicht gibt).
            applyProgrammeLoading()
        }
        // Fallback für Änderungen, die nicht über den Umschalter dieses Bildschirms kommen
        // (zweites Fenster, Einstellungsänderung). Idempotent zum Setter des Umschalters.
        .onChange(of: liveLayout) { applyProgrammeLoading() }
        // B-903: Umsortieren liest die Liste neu (Muster Katalog-Sortierung). Bewusst nicht über die
        // `.task(id:)`-Kennung oben: Die würde bei jedem Wechsel auch das Programm-Raster verwerfen.
        .onChange(of: liveSortRaw) { reloadAfterLiveSortChange() }
        #if !os(tvOS)
        .toolbar {
            if kind == .live {
                ToolbarItem(placement: .primaryAction) { liveOptionsMenu }.duoVisibilityPriority(.high)
            }
        }
        #endif
        .onDisappear {
            nowNextStore?.suspend()
            epgGridStore?.suspend()
        }
    }

    @ViewBuilder
    func screenContent(title: String) -> some View {
        // R8a-1: Logofeldklasse aus der gemessenen Breite, für alle Zeilen der Liste. Seit R8a-2 aus
        // derselben Messung wie Rand und Titel (`windowWidth`), nicht aus einer zweiten.
        channelListContent(title: title).logoFieldClass(windowWidth: effectiveWindowWidth)
    }

    @ViewBuilder
    func channelListContent(title: String) -> some View {
        if isLoadingInitial || !isDataPermitted {
            titledState(title: title) { ProgressView() }
        } else if channels.isEmpty {
            titledState(title: title) {
                ContentUnavailableView {
                    Label("Keine Kanäle", systemImage: "tv.slash")
                } description: {
                    Text("Diese Gruppe enthält keine Kanäle mehr.")
                }
            }
        } else if kind == .live {
            // B-533 ② (Task 5, Spec 8d): tvOS zeigt die Zeilenliste mit EPG/Fortschritt/Stern +
            // Filter-Chips (`ChannelGroupScreen+TVLayout.swift`). iOS/iPadOS zeigen seit B-787
            // PR 2 dieselbe `ChannelRow`-Senderliste statt der früheren Zeitschiene.
            //
            // B-878: „Liste" und „EPG aus" sind zwei EIGENE Zweige mit eigener View-Identität. Ein
            // Wechsel baut die Zeilen ab (und meldet sie dabei am Store ab) und neu auf (und meldet
            // sie neu an) — `NowNextRegistration` hat nur einen Merker je Zeile und könnte einen
            // bloßen `nil`-Store nicht nachträglich wieder anmelden.
            // B-878 C/D: das Raster als dritter eigener Zweig, auf allen Plattformen.
            switch liveLayout {
            case .grid: liveGridBranch(title: title)
            case .list: liveListBranch(showsProgramme: true, title: title)
            case .plain: liveListBranch(showsProgramme: false, title: title)
            }
        } else {
            list(title: title)
        }
    }

    /// R8a-2: Lade- und Leerzustand zeigen **denselben Titel an derselben Stelle** wie die Liste (Plan 6.1, Zustände;
    /// `CategoryTitledState`) — innerhalb des Tors, mit dem Wert aus `unlockedBody`. tvOS trägt den Titel im Kopf.
    @ViewBuilder
    func titledState<Content: View>(title: String, @ViewBuilder _ content: () -> Content) -> some View {
        #if os(tvOS)
        // R8a-3: Lade- und Leerzustand füllen die Fläche. Ein kleiner Inhalt ließe den Container die Einheit aus Kopf und
        // Inhalt mittig setzen — der Kopf stünde dann an anderer Stelle als in der Liste.
        content().frame(maxWidth: .infinity, maxHeight: .infinity)
        #else
        CategoryTitledState(verbatimTitle: title, windowWidth: effectiveWindowWidth) { content() }
        #endif
    }

    /// Der Schalter im Menü der Leiste (B-982): Im Raster zeigt er „an“, weil das Programm dort immer zu sehen ist. Nur die
    /// Anzeige weicht ab; geschrieben wird über `liveProgrammeSelection`, und im Raster ist der Schalter ausgegraut. Der
    /// Apple-TV-Chip bleibt auf `liveProgrammeSelection`: Er ist im Raster bedienbar und zeigt den Wert, den er ändert.
    var liveProgrammeMenuSelection: Binding<Bool> {
        Binding(
            get: { liveChoice.programmeSwitchShowsOn(signal: sourceSignal) },
            set: { liveProgrammeSelection.wrappedValue = $0 }
        )
    }
}

#if !os(tvOS)
extension ChannelGroupScreen {
    /// Titel und Umschalter als die beiden ersten Zeilen der Liste (R8a-2, N6): Sie scrollen mit, tragen weder
    /// Einrückung noch Trenner noch Fläche. Der feste Kopf samt deckender Fläche entfällt.
    @ViewBuilder
    func liveHeaderRows(title: String) -> some View {
        LeinwandPageTitle(
            verbatim: title, metrics: PageTitleMetrics(windowWidth: effectiveWindowWidth, kind: .pushed)
        )
        .leinwandTitleRow()
        // R8b-2 (N4 = b): Ohne Programmdaten entfällt der Umschalter samt seiner Zeile.
        if !offeredLiveViews.isEmpty {
            liveLayoutPicker
                .leinwandTitleRow()
        }
    }

    /// Umschalter „Liste · Raster“ in einer eigenen Zeile unter dem Titel (B-878, R8b-2). Nur Live, nur mit Programmdaten.
    /// „Programm anzeigen“ liegt im Menü der Leiste (`liveOptionsMenu`).
    var liveLayoutPicker: some View {
        LiveLayoutPickerRow(
            selection: liveViewSelection, offered: offeredLiveViews,
            horizontalMargin: PageTitleMetrics(windowWidth: effectiveWindowWidth, kind: .pushed).horizontalMargin
        )
    }

    /// Titel und Umschalter **über** dem Raster (N6): Im Raster liegt die senkrechte Scrollfläche in der waagerechten,
    /// nichts kann darunter durchlaufen — daher ohne Fläche und ohne Schleier, an derselben Stelle wie in der Liste.
    @ViewBuilder
    func liveGridHeader(title: String) -> some View {
        VStack(spacing: 0) {
            LeinwandPageTitle(
                verbatim: title, metrics: PageTitleMetrics(windowWidth: effectiveWindowWidth, kind: .pushed)
            )
            if !offeredLiveViews.isEmpty { liveLayoutPicker }
        }
    }
}

/// Eigener Baustein, damit `dynamicTypeSize` ohne Zustand im Bildschirm gelesen wird.
///
/// „Liste · Raster“ (B-898 R8b-2). Normal: segmentierter Umschalter. Ab Accessibility-Größen skalieren
/// Segmentbeschriftungen kaum mit; dort derselbe `Picker` als Menü, dessen Zeile mit dem Text wächst.
struct LiveLayoutPickerRow: View {
    /// Kennung der Messmarke (nur Debug, `DesignMeasure`).
    static let measureID = "live-layout-picker"

    @Binding var selection: LiveCategoryView
    let offered: [LiveCategoryView]
    /// Randlinie aus der gemessenen Fensterbreite (`PageTitleMetrics.horizontalMargin`).
    let horizontalMargin: CGFloat

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        Group {
            if dynamicTypeSize.isAccessibilitySize {
                picker.pickerStyle(.menu)
            } else {
                picker.pickerStyle(.segmented).labelsHidden()
            }
        }
        .designMeasured(Self.measureID)
        .padding(.horizontal, horizontalMargin)
        .padding(.bottom, Spacing.s8)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var picker: some View {
        Picker("Ansicht", selection: $selection) {
            ForEach(offered, id: \.self) { layout in
                Text(verbatim: layout.localizedTitle).tag(layout)
            }
        }
    }
}
#endif
