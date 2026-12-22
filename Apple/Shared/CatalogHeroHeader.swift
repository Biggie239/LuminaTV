import SwiftData
import SwiftUI
import IPTVDesignSystem
import IPTVMetadata
import IPTVModels
import IPTVSync

// B-782 PR 3 — Der Plakat-Kopf über den Kategorienlisten, sichtbar auf beiden Plattformen.
//
// **Alles Wissen über Auswahl und Daten liegt woanders** (Paket + `CatalogHeroStore`). Diese Datei
// tut drei Dinge: die feste Fläche halten, die fertigen Werte zeigen und den Tipp auf eines der
// vorhandenen Detail-Ziele legen.

/// Ein Kopfplatz mit mehreren Fassungen desselben Titels — ein Knopf im Auswahlblatt.
struct CatalogHeroVersionChoice: Identifiable {
    let id: String
    let displayName: String
    let target: CatalogHeroPickedTarget
}

/// Genau eine Fassung, fertig aufgelöst. Die drei Fälle sind dieselben wie beim Trend-Routing —
/// nur ohne dessen vierten (`.miss`), den es hier nicht geben kann.
enum CatalogHeroPickedTarget {
    case movie(ChannelDetailTarget)
    case xtreamSeries(ChannelDetailTarget)
    case m3uSeries(M3USeriesDetailTarget)
}

/// Das Auswahlblatt „Welche Fassung?" (Muster B-780).
struct CatalogHeroChoiceSheet: Identifiable {
    let id: String
    let choices: [CatalogHeroVersionChoice]
}

/// **Die gerätelokalen TMDB-Werte, die den Kopf verändern können**.
///
/// **Seit B-796 ist davon die Schlüssel-Generation übrig.** Die beiden Unterschalter „Artwork" und
/// „Infos & Bewertungen" sind entfallen, die Anreicherung ist fest an — ein Wert, den niemand mehr
/// ändern kann, gehört nicht in eine Identität, die beantwortet, wann neu gebaut werden muss.
struct CatalogHeroConfiguration: Equatable {
    /// Steigt, sobald ein TMDB-Schlüssel eintrifft, ersetzt oder entfernt wird.
    let credentialGeneration: Int
}

/// **Wann der Kopf den Speicher erneut fragt.**
///
/// Diese Identität muss dieselben fachlichen Eingaben abbilden wie der Memo-Schlüssel des Stores.
/// Tut sie es nicht, entsteht die Lücke, die dieser PR zunächst hatte: Der Datenweg unterscheidet
/// korrekt, aber die Ansicht fragt nie nach — ein bereits sichtbarer Kopf bleibt dann stehen.
/// Ein überflüssiger Aufruf kostet nichts (der Store hat sein Memo), ein fehlender kostet einen
/// veralteten Bildschirm.
struct CatalogHeroTaskID: Equatable {
    let sourceID: UUID
    let kind: String
    /// **Immer sortiert** — die Normalisierung liegt im Initializer und nicht bei der Aufrufstelle.
    /// Die Ausblendungen kommen aus einer `Set`, ihre Reihenfolge ist also
    /// bedeutungslos und zwischen zwei Durchläufen nicht zugesichert. Sortierte die nur die
    /// Aufrufstelle, wäre die Zusage eine Frage der Sorgfalt beim nächsten Anfassen; hier trägt sie
    /// der Typ, und der Test kann sie überhaupt erst prüfen.
    let hiddenGroupIDs: [String]
    /// Ob der Tab dieses Kopfes gerade der gewählte ist. Eine neue Trendliste baut den sichtbaren
    /// Kopf nicht um: Der Store erneuert still im Hintergrund, und erst die Rückkehr in den Tab
    /// (diese Zutat wechselt) fragt ihn erneut — er antwortet dann aus dem Memo.
    let isTabSelected: Bool
    let configuration: CatalogHeroConfiguration
    let startGroupKey: String
    /// B-908 P6-5-1: Betriebsart der Titel-Listen samt Sperrzähler, Katalogzähler und Katalog-Generation (`nil` ohne
    /// Betriebsart, dann ändert sich die Kennung bei keinem dieser Wechsel). **Auslöser = Erfassung:** Dieselben Bestandteile
    /// verwirft die Übernahme (`CatalogHeroAdoption`), also braucht jeder von ihnen einen neuen Lauf.
    let titleList: TitleListTrigger?

    init(
        sourceID: UUID,
        kind: String,
        hiddenGroupIDs: [String],
        isTabSelected: Bool,
        configuration: CatalogHeroConfiguration,
        startGroupKey: String = "",
        titleList: TitleListTrigger?
    ) {
        self.sourceID = sourceID
        self.kind = kind
        self.hiddenGroupIDs = hiddenGroupIDs.sorted()
        self.isTabSelected = isTabSelected
        self.configuration = configuration
        self.startGroupKey = startGroupKey
        self.titleList = titleList
    }
}

/// **Der Kopf über der Kategorienliste** (B-782).
///
/// **Eigene View statt eines Blocks in `CatalogGroupContent`:** Sie hält ihren eigenen Lade- und
/// Sprungzustand, und die Kategorienliste darunter soll davon nichts merken — sie ist sofort da und
/// bedienbar, während der Kopf noch baut (Plan Abschnitt 5).
struct CatalogHeroHeader: View {
    let kind: ChannelKind
    let sourceID: UUID
    let source: SourceSnapshot?
    let hiddenGroupKeys: Set<HiddenGroupKey>
    /// Kategorien der Startseite für diese Art, plus die Start-Bühne bei Filmen.
    /// Der Neuzugangs-Zufluss bleibt auf diese Gruppen beschränkt.
    let startGroupTitles: [String?]
    let onMoveDown: (() -> Void)?
    /// tvOS-Katalog: der Aufrufer besitzt den Fokus und reicht ihn hier nur durch.
    var stageFocused: FocusState<Bool>.Binding?
    /// tvOS-Katalog: Die Bühne ist eingeklappt. Sie bleibt montiert, dreht aber nicht weiter.
    var isStageHidden = false
    /// B-876: Die Lese-Epoche (Sperrstand plus Katalog-Zähler), gegen die der Kopf gebaut wird. Das
    /// Sperr-Urteil fällt im Scan des Speichers; die Epoche entscheidet, ob veröffentlichte Plätze
    /// noch gezeigt werden dürfen. Bis zum Neuaufbau und bei Wechsel von Sperrstand oder Katalog bleibt
    /// der Kopf leer.
    var lockEpoch: ContentLockEpoch = .off

    @Environment(CatalogHeroStore.self) private var store
    @Environment(AppRouter.self) private var router
    @Environment(ParentalControlModel.self) private var parentalControl
    @Environment(SourceSwitchCoordinator.self) private var sourceSwitchCoordinator
    @Environment(\.modelContext) private var modelContext
    @Environment(\.colorScheme) private var colorScheme
    // Derselbe gerätelokale Wert, den auch die Startseite beobachtet (`HomeScreen`, B-780).
    @AppStorage(TMDBKeyConfiguration.keyGenerationKey) private var tmdbKeyGeneration = 0
    // B-908 P6-5-1: Wecker für den Nutzerschalter und (nur Debug) das Lese-Tor; der Wert kommt aus `titleList`.
    @AppStorage(TitleGroupingUserSetting.key) private var observedGroupingSwitch = TitleGroupingUserSetting.defaultValue
    #if DEBUG
    @AppStorage(TitleGroupingReadGate.debugKey) private var observedDebugGate: Bool?
    #endif
    #if !os(tvOS)
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    #endif

    @State private var slides: [CatalogHeroSlideModel] = []
    /// B-876: Für welche Lese-Epoche `slides` gebaut wurden (`visibleSlides`).
    @State private var slidesEpoch: ContentLockEpoch?
    @State private var isBuilding = true
    @State private var movieTarget: ChannelDetailTarget?
    @State private var seriesTarget: ChannelDetailTarget?
    @State private var m3uSeriesTarget: M3USeriesDetailTarget?
    @State private var choiceSheet: CatalogHeroChoiceSheet?
    /// B-908 P4e-1: Die Reservierung des gruppierten Einstiegs gehört dem Auslöser; nur der Halter gibt sie frei.
    @State private var groupedReservation = GroupedEntryReservation()
    /// B-908 P4e-1: zählt jeden Neuaufbau der Bühnenauswahl (nur steigend); dieselbe Platz-Kennung danach ist ein anderer Auslöser.
    @State private var slidesGeneration = 0

    var body: some View {
        content
            // **Feste Höhe, unabhängig vom Inhalt** (Plan Abschnitt 5): Solange die Auswahl läuft,
            // steht ein Platzhalter derselben Höhe. Die Kategorienliste darunter verschiebt sich
            // beim Eintreffen des Kopfes nicht.
            .frame(height: metrics.height)
            .restartingTask(id: BuildID(base: taskID, epoch: lockEpoch)) { await build() }
            .movieDetailDestination(target: $movieTarget)
            .seriesDetailDestination(target: $seriesTarget)
            .navigationDestination(item: $m3uSeriesTarget) { target in
                M3USeriesDetailEntry(series: target.series, source: target.source)
            }
            .confirmationDialog(
                "Welche Fassung?",
                isPresented: Binding(
                    get: { choiceSheet != nil },
                    set: { if !$0 { choiceSheet = nil } }
                ),
                titleVisibility: .visible
            ) {
                if let choiceSheet {
                    ForEach(choiceSheet.choices) { choice in
                        Button(choice.displayName) {
                            self.choiceSheet = nil
                            open(choice.target)
                        }
                    }
                }
                Button("Abbrechen", role: .cancel) { choiceSheet = nil }
            }
    }

    @ViewBuilder
    private var content: some View {
        if visibleSlides.isEmpty {
            placeholder
        } else {
            // Rotation, Fokus-Pause, Wisch und Fernbedienungs-Kommandos bleiben beim bewährten
            // Container; er bringt seit B-800 nur noch die Standzeit von vier Sekunden und die
            // beiden Barrierefreiheits-Pausen mit. Punkte und Übergang liefert die Bühne selbst.
            HomeHeroSlideshow(
                slides: visibleSlides,
                pagesWithHorizontalMoves: true,
                slideDuration: CoverflowAutoAdvance.dwell,
                showsPageDots: false,
                contentAnimatesItself: true,
                pausesForAccessibility: true,
                isStageHidden: isStageHidden,
                onMoveDown: onMoveDown
            ) { stage in
                CoverflowStageView(
                    slides: stage.slides.map(stageSlide(for:)),
                    activeIndex: stage.activeIndex,
                    metrics: metrics,
                    onOpenDetails: { select(stage.activeSlide) },
                    onJump: stage.jump,
                    stageFocused: stageFocused
                )
            }
        }
    }

    /// Übersetzt einen Kopfplatz in die Werte, die die Bühne zeigt. **Die Beschreibung entfällt**
    /// (B-800): Zwischen fünf Karten und den Kategorien darunter ist kein Platz für zwei bis vier
    /// Zeilen Text; Titel, Wertung, Jahr und Genre bleiben.
    private func stageSlide(for built: CatalogHeroSlideModel) -> CoverflowStageSlide {
        let slide = store.shown(built)
        return CoverflowStageSlide(
            id: slide.id,
            posterURL: slide.posterURL.flatMap(URL.init(string:)),
            placeholderGradient: CatalogItemMapping.placeholderGradient(seed: slide.id),
            title: slide.title,
            categoryTitle: slide.categoryTitle,
            ratingText: slide.ratingText,
            yearText: slide.yearText,
            genreText: slide.genreText
        )
    }

    /// **Der Platzhalter hält dieselbe Fläche frei**, auch im Leerfall. Ohne Kopf-Inhalt bleibt er
    /// stumm sichtbar statt zu verschwinden — sonst spränge die Kategorienliste beim Eintreffen
    /// des Kopfes um seine volle Höhe nach unten.
    @ViewBuilder
    private var placeholder: some View {
        // **Kartenform statt voller Fläche** (B-800): Die Bühne hat keinen seitlichen Einzug mehr;
        // ein formatfüllender Block wäre über die ganze Breite und Höhe eine schwere cremefarbene
        // Platte. Ein Rechteck in Größe der aktiven Karte steht dort, wo gleich das erste Plakat
        // steht — die Höhe hält der äußere Rahmen, nicht diese Fläche.
        // raster-ausnahme: Platzhalterkontur bleibt auf allen Plattformen 12 (A5, wertgleich; Apple TV liegt damit unter Radius.tv.card)
        let flaeche = RoundedRectangle(cornerRadius: 12, style: .continuous)
            .fill(DesignTokens.elevatedBackground(for: colorScheme))
            .frame(width: metrics.cardWidth, height: metrics.cardHeight)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        if isBuilding {
            flaeche
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text("Empfehlungen werden geladen"))
        } else {
            // Fertig gebaut und trotzdem leer: Die Fläche bleibt stehen, damit nichts springt —
            // aber sie hat nichts zu sagen und gehört deshalb nicht in die VoiceOver-Reihenfolge.
            flaeche.accessibilityHidden(true)
        }
    }

    // MARK: - Anzeige

    /// Die Sprachpille filtert nur die Kategorienliste darunter. Die Bühne bleibt bei jedem
    /// Wechsel dieselbe; höchstens zehn Plätze.
    private var visibleSlides: [CatalogHeroSlideModel] {
        // B-876: Plätze, die unter einer anderen Epoche gebaut wurden, erscheinen unter einem
        // greifenden Stand nie — beim Wieder-Sperren und nach einem Import sofort, vor jedem Neuaufbau.
        guard lockEpoch.permitsData(builtFor: slidesEpoch) else { return [] }
        return Array(slides.prefix(CatalogHeroSelection.slideLimit))
    }

    /// Aufbau-Kennung: die bestehende Kennung plus die Lese-Epoche.
    private struct BuildID: Equatable {
        let base: CatalogHeroTaskID
        let epoch: ContentLockEpoch
    }

    // MARK: - Maße

    private var metrics: CoverflowStageMetrics {
        #if os(tvOS)
        .tv
        #else
        horizontalSizeClass == .regular ? .pad : .phone
        #endif
    }

    // MARK: - Aufbau

    private var taskID: CatalogHeroTaskID {
        CatalogHeroTaskID(
            sourceID: sourceID,
            kind: kind.rawValue,
            // Unsortiert übergeben: `CatalogHeroTaskID` normalisiert selbst.
            hiddenGroupIDs: hiddenGroupKeys
                .map { "\($0.sourceID.uuidString)|\($0.kind.rawValue)|\($0.groupTitle ?? "")" },
            isTabSelected: router.selectedTab == (kind == .vod ? .films : .series),
            configuration: CatalogHeroConfiguration(credentialGeneration: tmdbKeyGeneration),
            startGroupKey: startGroupTitles.map { $0 ?? "\u{0}" }.joined(separator: "\u{1F}"),
            titleList: titleList
        )
    }

    /// Der Auslöser der Titel-Listen (`nil` ohne Betriebsart): einmal je Lauf gelesen, im Aufgabenschlüssel und für die
    /// Übernahme. Die beiden Wecker lassen den `body` neu rechnen.
    private var titleList: TitleListTrigger? {
        _ = observedGroupingSwitch
        #if DEBUG
        _ = observedDebugGate
        #endif
        return TitleListTrigger.current(sourceID: sourceID, parentalControl: parentalControl)
    }

    private func build() async {
        isBuilding = true
        let epoch = lockEpoch
        // Die Betriebsart wird einmal beim Auslöser gelesen und reist mit (Plan §30.b Grundsatz 3).
        let started = titleList
        // Nach jedem `await` neu geprüft: abgebrochen, andere Lese-Epoche oder anderer Auslöser der Titel-Listen.
        func isCurrent() -> Bool {
            CatalogHeroAdoption.mayAdopt(
                isCancelled: Task.isCancelled || !RestartingTaskRun.isCurrentRun, startEpoch: epoch, nowEpoch: lockEpoch,
                startTitleList: started, nowTitleList: titleList
            )
        }
        var built = await store.slides(
            sourceID: sourceID, kind: kind, hiddenGroupKeys: hiddenGroupKeys,
            startGroupTitles: startGroupTitles, locks: epoch.snapshot, titleMode: started?.mode
        )
        // Ein Aufbau, den ein Wechsel der Katalog-Generation entwertet hat, kommt leer zurück
        // (fail-closed); ein einziger neuer Versuch liest dann neu.
        // Ohne Betriebsart wörtlich der heutige Weg (nur der Abbruch zählt); in Betriebsart gilt dieselbe Prüfung wie an der Zuweisung.
        if built.isEmpty, case .enforced = epoch.snapshot, started == nil ? !Task.isCancelled && RestartingTaskRun.isCurrentRun : isCurrent() {
            built = await store.slides(
                sourceID: sourceID, kind: kind, hiddenGroupKeys: hiddenGroupKeys,
                startGroupTitles: startGroupTitles, locks: epoch.snapshot, titleMode: started?.mode
            )
        }
        guard isCurrent() else {
            CatalogHeroProbe.finished(sourceID: sourceID, adopted: false)
            return
        }
        slidesEpoch = epoch
        // **Einmal setzen, nicht zweimal** (Plan Abschnitt 5): Der Kopf ist das erste Element des
        // Bildschirms; ein sichtbares Umsortieren wäre genau das Ruckeln, das vermieden werden soll.
        slides = built
        slidesGeneration += 1
        isBuilding = false
        CatalogHeroProbe.finished(sourceID: sourceID, adopted: true)
    }

    // MARK: - Tippen

    /// **Der Tipp auf einen Platz** (B-908 P4e-1, Plan §28.2, S-G2). Betriebsart aus (oder kein Kandidat): wörtlich der
    /// heutige synchrone Weg, ohne Reservierung und ohne Leser. Sonst Reservierung und Ticket beim Auslöser, dann ein
    /// Auftrag, der nur Werte und Hände trägt; Ziel oder Blatt entstehen nach dem Leser in einem synchronen Zug unter
    /// dem Ticket, und der Platz muss dann noch sichtbar sein.
    private func select(_ slide: CatalogHeroSlideModel) {
        guard isTargetFree else { return }
        let id = slide.id
        GroupedEntryRouting.tap(
            entry: .known(GroupedEntryCandidates(slide: slide)),
            isGrouping: TitleGroupingReadGate.isOpen && TitleGroupingUserSetting.isEnabled(),
            reserve: { groupedReservation.reserve() }, hands: groupedHands(slideID: id),
            flow: .init(
                immediate: { apply(routing(for: slide)) },
                base: {
                    guard let current = visibleSlides.first(where: { $0.id == id }) else {
                        return GroupedEntryRouting.Base(outcome: nil, candidates: nil)
                    }
                    return GroupedEntryRouting.Base(outcome: routing(for: current), candidates: GroupedEntryCandidates(slide: current))
                },
                landing: { landing in
                    // Die Gruppe des Ziels muss jetzt nachweislich sichtbar sein; sonst gilt der Basisweg.
                    GroupedEntryHidden.isHidden(landing, rows: GroupedEntryHidden.rows(sourceID: sourceID, in: modelContext))
                        ? nil : Routing.single(CatalogHeroPickedTarget(landing: landing, source: source))
                },
                apply: { apply($0) }
            )
        )
    }

    private func open(_ target: CatalogHeroPickedTarget) {
        switch target {
        case let .movie(value): movieTarget = value
        case let .xtreamSeries(value): seriesTarget = value
        case let .m3uSeries(value): m3uSeriesTarget = value
        }
    }

    private enum Routing {
        case single(CatalogHeroPickedTarget)
        case choice(CatalogHeroChoiceSheet)
    }

    /// **Ein Fehltreffer ist hier nicht vorgesehen und auch nicht konstruierbar** — das Ziel liegt
    /// seit dem Bauen am Slide (`CatalogHeroTarget` hat keinen `miss`-Fall). Deshalb gibt es hier
    /// keinen dritten Zweig und keine „Noch nicht verfügbar"-Seite wie bei den Trend-Reihen.
    private func routing(for slide: CatalogHeroSlideModel) -> Routing {
        switch slide.target {
        case let .movie(versions):
            routing(versions, id: slide.id, displayName: \.name) {
                .movie(ChannelDetailTarget(channel: $0, source: source))
            }
        case let .xtreamSeries(versions):
            routing(versions, id: slide.id, displayName: \.name) {
                .xtreamSeries(ChannelDetailTarget(channel: $0, source: source))
            }
        case let .m3uSeries(versions):
            routing(versions, id: slide.id, displayName: \.displayTitle) {
                .m3uSeries(M3USeriesDetailTarget(series: $0, source: source))
            }
        }
    }

    /// Eine Fassung springt direkt, mehrere öffnen das Auswahlblatt — mit dem ROHEN Katalognamen,
    /// weil genau der die Fassungen unterscheidet (4K/SD/Jahr), und nach Namen sortiert.
    ///
    /// **Der nichtleere Fassungstyp trägt hier den Direktsprung**: `versions.first` existiert
    /// garantiert, deshalb gibt es keinen Zweig „gar keine Fassung" und keinen Zugriff auf Index 0.
    private func routing<Item: Sendable & Equatable>(
        _ versions: CatalogHeroVersions<Item>,
        id: String,
        displayName: KeyPath<Item, String>,
        single: (Item) -> CatalogHeroPickedTarget
    ) -> Routing {
        guard versions.hasMultipleVersions else { return .single(single(versions.first)) }
        let sorted = versions.all.sorted { $0[keyPath: displayName] < $1[keyPath: displayName] }
        return .choice(CatalogHeroChoiceSheet(
            id: id,
            choices: sorted.enumerated().map { index, version in
                CatalogHeroVersionChoice(
                    id: "\(id)|\(index)",
                    displayName: version[keyPath: displayName],
                    target: single(version)
                )
            }
        ))
    }
}

extension CatalogHeroHeader {
    private var isTargetFree: Bool { movieTarget == nil && seriesTarget == nil && m3uSeriesTarget == nil && choiceSheet == nil }

    private func apply(_ routing: Routing) {
        switch routing {
        case let .single(target): open(target)
        case let .choice(sheet): choiceSheet = sheet
        }
    }

    private func groupedHands(slideID: String) -> GroupedEntryHands {
        let container = modelContext.container
        return GroupedEntryHands(
            world: {
                GroupedEntryWorld.current(
                    sourceID: sourceID, parentalControl: parentalControl, coordinator: sourceSwitchCoordinator, router: router
                )
            },
            holder: { groupedReservation.holder },
            release: { groupedReservation.release($0) },
            isSubjectOpen: { isTargetFree },
            subject: {
                // Der Platz in der tatsächlich angezeigten Bühne, ihre Aufbau-Generation und der Ausblendungszustand.
                guard visibleSlides.contains(where: { $0.id == slideID }) else { return nil }
                return GroupedEntrySubject(
                    id: slideID, generation: slidesGeneration,
                    hidden: GroupedEntryHidden.fingerprint(GroupedEntryHidden.rows(sourceID: sourceID, in: modelContext))
                )
            },
            read: { [parentalControl] in
                await GroupedEntryReading.live(container: container, locks: parentalControl.lockEpoch.snapshot, candidates: $0)
            }
        )
    }
}
