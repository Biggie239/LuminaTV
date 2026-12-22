import SwiftUI
import SwiftData
import IPTVDesignSystem
import IPTVModels
import IPTVSync

/// Kategorie-Wahl 6c (B-525 Task 7, Handoff „Kategorie-Wahl (6c)"): Push aus 5a
/// („‹ <Quellenname>"). Titel „Start-Bühne" (bzw. „Filme/Serien entdecken" je `target`), Hinweis
/// „Filmgruppen oder Favoriten" nur beim Hero-Ziel. 2-spaltiges Grid: Standard-Zeile „Wie ‚Filme entdecken'"
/// zuerst (NUR Hero-Ziel), dann Gruppen mit Zähler-Pille; Accent-Häkchen auf der aktuellen Wahl.
/// Auswahl gilt sofort und poppt zurück (Muster `DiscoverGroupSelectionScreen.choose`).
///
/// Wiederverwendet exakt die Loader-/Persistenz-Logik aus `DiscoverGroupSelectionScreen` (iOS/
/// iPadOS) — `DiscoverGroupSelectionLoader.live(modelContainer:surface:)`,
/// `DiscoverGroupSelectionRepository.setList`/die Fassade `HeroGroupSelectionStore.choose…`. Die Selbstheilung
/// „ungültige Wahl → größte sichtbare Gruppe" liefert bereits `DiscoverGroupSelectionResolver`
/// (im `Loader.load`-Ergebnis `selected`) — keine eigene Heil-Logik hier nötig.
///
/// Ersetzt `TVSettingsRouteStubScreen` für `TVSettingsRoute.categorySelection`.
struct TVCategorySelectionScreen: View {
    let target: DiscoverGroupSelectionTarget

    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext
    @Environment(\.colorScheme) private var colorScheme
    @Environment(ImportFlowController.self) private var importController
    @Environment(ParentalControlModel.self) private var parentalControl
    @AppStorage(HeroGroupSelectionStore.revisionKey) private var heroSelectionRevision = 0
    @Query private var sources: [Source]
    /// B-979: Die Favoriten, aus denen die Zeile „Favoriten" (nur Start-Bühne) ihre Zahl bezieht.
    @Query private var favorites: [FavoriteChannel]

    /// B-876 PR 7b: Die Ladezustände tragen die Lese-Epoche (`LockBound`); gezeigt wird nur, was unter
    /// der jetzigen Epoche zulässig ist, sonst synchron „lädt" — nie ein alter gesperrter Name.
    @State private var stateBound = LockBound(DiscoverGroupSelectionLoadState.idle)
    /// B-786 PR 3: Entdecken ist eine Mehrfachauswahl, die Start-Bühne bleibt Einzelwahl.
    @State private var listBound = LockBound(DiscoverGroupSelectionListLoadState.idle)
    /// B-979: Die sperrgerechte Favoritenzahl, gebunden an die Lese-Epoche wie die Gruppen.
    @State private var favoriteCountBound = LockBound(HeroStageFavoriteCountState.loading)
    @State private var retryRevision = 0
    @State private var isPersistingList = false
    /// Letzter Tipp, bis `@Query` denselben Stand zeigt. Sonst läse der nächste Tipp die alte Liste.
    @State private var pendingGroupTitles: [String?]?
    @State private var pendingBaseline: DiscoverGroupSelectionListState = .unset

    private var isMultiSelect: Bool { target.surface == .discover }

    private var state: DiscoverGroupSelectionLoadState {
        stateBound.shown(under: parentalControl.lockEpoch, neutral: .loading)
    }

    private var listState: DiscoverGroupSelectionListLoadState {
        listBound.shown(under: parentalControl.lockEpoch, neutral: .loading)
    }

    private var favoriteCount: Int {
        favoriteCountBound.shown(under: parentalControl.lockEpoch, neutral: .loading).count
    }

    init(target: DiscoverGroupSelectionTarget) {
        self.target = target
        let sourceID = target.sourceID
        _sources = Query(filter: #Predicate<Source> { $0.id == sourceID })
    }

    private static let gridSpacing: CGFloat = Spacing.s20

    private var gridColumns: [GridItem] {
        [GridItem(.flexible(), spacing: Self.gridSpacing), GridItem(.flexible())]
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Spacing.s32) {
                header
                content
            }
            .padding(.horizontal, Spacing.s80)
            .padding(.vertical, Spacing.s48)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .leinwandScreenBackground(colorScheme)
        .restartingTask(id: loadID) { await loadGroups() }
        .task {
            for await _ in ModelSaveTicks.stream(touching: ["HiddenGroup", "CachedChannelGroup"]) {
                await loadGroups()
            }
        }
        .onChange(of: sources.first?.discoverVODSelectionData) { _, _ in
            clearPendingIfQueryMatches()
        }
        .onChange(of: sources.first?.discoverSeriesSelectionData) { _, _ in
            clearPendingIfQueryMatches()
        }
    }

    // MARK: - Kopf

    private var header: some View {
        VStack(alignment: .leading, spacing: Spacing.s8) {
            Text(navigationTitle)
                .font(TextRole.pageTitle.font)
                .foregroundStyle(DesignTokens.primaryText(for: colorScheme))
                .accessibilityAddTraits(.isHeader)
            // Handoff: Hinweis beim Hero-Ziel — die Bühne speist sich aus Filmgruppen (B-512) oder seit
            // B-979 aus den Favoriten, unabhängig davon, welche Kategorien die Quelle sonst anbietet.
            if target.surface == .heroStage {
                Text("Filmgruppen oder Favoriten")
                    .font(TextRole.body.font)
                    .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
            } else {
                // Die Regel gehört ÜBER die Auswahl, nicht darunter: Auf der Apple TV sieht man
                // das Ende einer langen Liste nicht, eine Fußnote unten läse also niemand.
                Text(multiSelectHint)
                    .font(TextRole.body.font)
                    .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
            }
        }
    }

    /// Identische Titel-Logik zu `DiscoverGroupSelectionScreen.navigationTitle`.
    private var navigationTitle: LocalizedStringKey {
        switch (target.surface, target.kind) {
        case (.heroStage, _):
            "Start-Bühne"
        case (.discover, .vod):
            "Filme entdecken"
        case (.discover, _):
            "Serien entdecken"
        }
    }

    // MARK: - Inhalt

    @ViewBuilder
    private var content: some View {
        if isMultiSelect {
            multiSelectContent
        } else {
            singleSelectContent
        }
    }

    @ViewBuilder
    private var singleSelectContent: some View {
        switch state {
        case .idle, .loading:
            ProgressView("Kategorien werden geladen …")
                .tint(DesignTokens.primaryText(for: colorScheme))
        case .empty:
            emptyState
        case .failed:
            failedState
        case let .content(groups, selected):
            grid(groups: groups, selected: selected)
        }
    }

    @ViewBuilder
    private var multiSelectContent: some View {
        switch listState {
        case .idle, .loading:
            ProgressView("Kategorien werden geladen …")
                .tint(DesignTokens.primaryText(for: colorScheme))
        case .empty:
            emptyState
        case .failed:
            failedState
        case let .content(groups):
            // Auswahl HIER ableiten statt mitzuführen — Begründung an
            // `DiscoverGroupSelectionPresentation`.
            TVCategoryMultiSelectGrid(
                groups: groups,
                selection: DiscoverGroupSelectionPresentation.selected(
                    groups: groups, stored: storedList
                ).map(\.groupTitle),
                columns: gridColumns,
                spacing: Self.gridSpacing,
                onToggle: toggle
            )
            .disabled(isPersistingList)
        }
    }

    /// Einzelwahl (Start-Bühne): gilt sofort und springt zurück. Alle Wahlen laufen über die Fassade des
    /// Stores (B-979): Sie schreibt Favoriten-Schalter und Kategorie und erhöht die Revision einmal.
    private func choose(_ groupTitle: String?) {
        HeroGroupSelectionStore.chooseCategory(groupTitle, sourceID: target.sourceID)
        dismiss()
    }

    private func chooseFavorites() {
        HeroGroupSelectionStore.chooseFavorites(sourceID: target.sourceID)
        dismiss()
    }

    /// Standard-Zeile: setzt die Bühnen-Wahl aktiv zurück auf „folgt Filme entdecken" (Kategorie-Wert
    /// entfernen, Favoriten aus).
    private func chooseFollowDefault() {
        HeroGroupSelectionStore.chooseFollowDefault(sourceID: target.sourceID)
        dismiss()
    }

    // MARK: - Laden

    private var selectionRevision: Int {
        switch target.surface {
        case .heroStage: heroSelectionRevision
        case .discover: 0
        }
    }

    /// **Ohne die Auswahlrevision bei der Mehrfachauswahl:** Der Lauf holt nur das
    /// Gruppenverzeichnis, und das ändert sich durch ein Häkchen nicht. Die Bühnen-Einzelwahl
    /// braucht ihre Revision weiterhin, weil ihr Ladepfad die Wahl selbst mitbringt.
    private var loadID: String {
        let revision = isMultiSelect ? 0 : selectionRevision
        // B-979: Ein neuer oder entfernter Stern zählt die Favoriten der Start-Bühne neu.
        let favoritesKey = target.surface == .heroStage ? HeroStageFavorites.fingerprint(of: favorites, sourceID: target.sourceID) : 0
        return "\(target.id)|\(revision)|\(retryRevision)|\(importController.isPresented)|\(parentalControl.lockEpochToken)|\(favoritesKey)"
    }

    /// Identische Sequenz zu `DiscoverGroupSelectionScreen.loadGroups`.
    private func loadGroups() async {
        guard !importController.isPresented else { return }
        if isMultiSelect {
            // Ein Abgleich löscht die sichtbare Auswahl NICHT: Jedes
            // Speichern stößt diesen Lauf an, ein bedingungsloses `.loading` nähme dem Nutzer
            // sofort wieder die Häkchen und sperrte die Zeilen. Regel und Begründung in
            // `DiscoverGroupSelectionListRefresh`.
            let epoch = parentalControl.lockEpoch
            listBound.start(under: epoch, neutral: .loading) { DiscoverGroupSelectionListRefresh.stateWhenStarting(from: $0) }
            let loader = DiscoverGroupSelectionListLoader.live(
                modelContainer: modelContext.container, lockScope: parentalControl.discoverLockScopeProvider
            )
            let loaded = await loader.load(sourceID: target.sourceID, kind: target.kind)
            guard !Task.isCancelled, RestartingTaskRun.isCurrentRun else { return }
            // Kein Epochen-Riegel mehr nötig: Dieser Lauf schreibt nur noch GRUPPEN. Die
            // Auswahl steht im Speicher und wird beim Zeichnen abgeleitet.
            // B-876 PR 7b: Ein Ergebnis unter älterer Epoche (später Tick-Lauf) wird verworfen.
            listBound.finish(loaded: loaded, captured: epoch, under: parentalControl.lockEpoch, neutral: .loading) {
                DiscoverGroupSelectionListRefresh.stateWhenFinishing(loaded: $0, current: $1)
            }
        } else {
            let epoch = parentalControl.lockEpoch
            stateBound.start(under: epoch, neutral: .loading) { _ in .loading }
            // Die Zahl bleibt über einen Abgleich in derselben Epoche stehen (kein Flackern der Zeile).
            favoriteCountBound.start(under: epoch, neutral: .loading) { $0 }
            let countedFavorites = HeroStageFavorites.fingerprint(of: favorites, sourceID: target.sourceID)
            let loader = DiscoverGroupSelectionLoader.live(
                modelContainer: modelContext.container, surface: target.surface,
                lockScope: parentalControl.discoverLockScopeProvider
            )
            let loaded = await loader.load(sourceID: target.sourceID, kind: target.kind)
            let count = await HeroStageFavoriteCountLoader.load(
                sourceID: target.sourceID, favorites: favorites, container: modelContext.container, epoch: epoch
            )
            guard !Task.isCancelled, RestartingTaskRun.isCurrentRun else { return }
            stateBound.finish(loaded: loaded, captured: epoch, under: parentalControl.lockEpoch, neutral: .loading) { loaded, _ in loaded }
            // Nur übernehmen, wenn die Favoriten seit dem Start unverändert sind — sonst zählt der Folgelauf.
            guard countedFavorites == HeroStageFavorites.fingerprint(of: favorites, sourceID: target.sourceID) else { return }
            favoriteCountBound.finish(loaded: count, captured: epoch, under: parentalControl.lockEpoch, neutral: .loading) { loaded, _ in loaded }
        }
    }
}

// MARK: - Mehrfachauswahl
//
// In eine Erweiterung derselben Datei ausgelagert: Der Struct-Rumpf reißt sonst den
// SwiftLint-`type_body_length`-Cap. Reine strukturelle Aufteilung, keine Verhaltensänderung;
// `private` bleibt innerhalb einer Datei zugänglich (SE-0169).

extension TVCategorySelectionScreen {
    /// Der gespeicherte Auswahlstand, synchron gelesen. Ein noch nicht in `@Query` angekommener
    /// Tipp gilt zuerst; weicht die Quelle vom Stand vor dem Tipp ab, hat Cloud gewonnen.
    private var storedList: DiscoverGroupSelectionListState {
        DiscoverGroupSelectionPending.displayed(
            pending: pendingGroupTitles,
            query: queryStoredList,
            baseline: pendingBaseline
        )
    }

    private var queryStoredList: DiscoverGroupSelectionListState {
        guard let source = sources.first else { return .unset }
        return DiscoverGroupSelectionStore.storedList(source: source, kind: target.kind)
    }

    /// Der Hinweis über der Auswahl nennt den Stand, nicht nur die Regel — auf der Apple TV ist
    /// „zwei von drei gewählt" die Information, die man beim Fokussieren tatsächlich braucht.
    private var multiSelectHint: String {
        let limit = DiscoverRailLimit.perKind
        guard case let .content(groups) = listState else {
            return String(localized: "Höchstens \(limit.formatted()) Kategorien")
        }
        let selected = DiscoverGroupSelectionPresentation.selected(
            groups: groups, stored: storedList
        )
        if selected.count >= limit {
            return String(localized: "Höchstens \(limit.formatted()) Kategorien — wähle zuerst eine ab")
        }
        return String(localized: "\(selected.count.formatted()) von \(limit.formatted()) gewählt")
    }

    /// Mehrfachauswahl: Tippen schaltet um und **bleibt auf der Seite** — anders als die
    /// Einzelwahl, die sofort zurückspringt. Wer drei Kategorien setzen will, soll dafür nicht
    /// dreimal navigieren müssen.
    ///

    /// Gelesen wird die angezeigte Auswahl, geschrieben der Cloud-Speicher. Der Tipp gilt sofort
    /// als Anzeige, damit der nächste Tipp denselben Stand liest — auch bevor `@Query` den neuen
    /// Blob zeigt.
    private func toggle(_ groupTitle: String?) {
        guard case let .content(groups) = listState, !isPersistingList else { return }
        // B-876 PR 7b: Der Tipp wirkt auf die kanonische gespeicherte Liste, nicht auf die sichtbare
        // Projektion; unsichtbare gespeicherte Kategorien bleiben erhalten. Ist die Höchstzahl nur durch
        // sie erreicht, bleibt der Tipp folgenlos (neutral, ohne Namen).
        let selection = DiscoverGroupSelectionCanonical.titles(
            groups: groups, stored: storedList, preservesHidden: listBound.wasReadUnderEnforcingLock
        )
        guard let updated = DiscoverGroupSelectionToggle.toggled(groupTitle, in: selection) else {
            return  // Höchstzahl erreicht; die Zelle ist ohnehin deaktiviert.
        }
        pendingBaseline = queryStoredList
        pendingGroupTitles = updated
        isPersistingList = true
        let repository = DiscoverGroupSelectionRepository.make(
            modelContainer: modelContext.container
        )
        Task {
            defer { isPersistingList = false }
            do {
                try await repository.setList(
                    updated, sourceID: target.sourceID, kind: target.kind
                )
                clearPendingIfQueryMatches()
            } catch {
                pendingGroupTitles = nil
                logQuietFailure(error, "TVCategorySelectionScreen.toggle")
            }
        }
    }

    private func clearPendingIfQueryMatches() {
        guard let pendingGroupTitles else { return }
        guard DiscoverGroupSelectionPending.shouldYield(
            pending: pendingGroupTitles,
            query: queryStoredList,
            baseline: pendingBaseline
        ) else { return }
        self.pendingGroupTitles = nil
    }

    private var emptyState: some View {
        VStack(alignment: .leading, spacing: Spacing.s12) {
            Text("Keine Kategorien")
                .font(TextRole.rowTitle.font)
                .foregroundStyle(DesignTokens.primaryText(for: colorScheme))
            Text("Für diese Quelle sind keine sichtbaren Kategorien verfügbar.")
                .font(TextRole.body.font)
                .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
        }
    }

    private var failedState: some View {
        VStack(alignment: .leading, spacing: Spacing.s16) {
            // Fehler: rotes Zeichen, der Text bleibt neutral (Statusregel, E8 V5).
            TVStatusLabel(
                text: Text("Kategorien konnten nicht geladen werden"),
                symbol: "exclamationmark.triangle", isError: true
            )
            .font(TextRole.rowTitle.font)
            .foregroundStyle(DesignTokens.primaryText(for: colorScheme))
            Text("Bitte versuche es erneut.")
                .font(TextRole.body.font)
                .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
            Button { retryRevision += 1 } label: {
                TVActionRowLabel(title: "Erneut versuchen", symbol: "arrow.clockwise")
            }
            .tvActionRowButtonStyle()
        }
    }

    /// 2-spaltiges Grid (Handoff). Die Standard-Zeile „Wie ‚Filme entdecken'" erscheint NUR beim
    /// Hero-Ziel (nur dort existiert ein „Folgt Filme entdecken"-Default, B-512) und steht zuerst.
    /// Ihr Häkchen und das der Gruppen-Zellen sind exklusiv: `selected` (Loader-Ergebnis) zeigt bei
    /// `.unset` bereits die AUFGELÖSTE Gruppe (Resolver-Fallback) — ohne den Ausschluss bekämen
    /// sonst zwei Zellen gleichzeitig ein Häkchen.
    private func grid(groups: [ChannelGroupSummary], selected: ChannelGroupSummary) -> some View {
        let favoritesActive = target.surface == .heroStage && HeroStageSourceDecision.effective(
            favoritesChosen: HeroGroupSelectionStore.favoritesChosen(sourceID: target.sourceID),
            favoriteCount: favoriteCount
        ) == .favorites
        let isFollowingDefault = target.surface == .heroStage && !favoritesActive
            && HeroGroupSelectionStore.stored(sourceID: target.sourceID) == .unset

        return LazyVGrid(columns: gridColumns, spacing: Self.gridSpacing) {
            // B-979 (E1): „Favoriten" steht über der Standard-Zeile und nur, solange die Quelle
            // mindestens einen (sperrgerecht gezählten) Favoriten hat.
            if target.surface == .heroStage,
                HeroStageSourceDecision.offersFavorites(favoriteCount: favoriteCount) {
                categoryCell(
                    title: String(localized: "Favoriten"),
                    counterText: favoriteCount.formatted(),
                    isSelected: favoritesActive,
                    action: chooseFavorites
                )
            }
            if target.surface == .heroStage {
                categoryCell(
                    title: String(localized: "Wie ‚Filme entdecken‘"),
                    counterText: nil,
                    isSelected: isFollowingDefault,
                    action: chooseFollowDefault
                )
            }
            ForEach(groups) { group in
                categoryCell(
                    title: group.groupTitle ?? String(localized: "Ohne Gruppe"),
                    counterText: group.channelCount.formatted(),
                    isSelected: !isFollowingDefault && !favoritesActive && selected.groupTitle == group.groupTitle,
                    action: { choose(group.groupTitle) }
                )
            }
        }
    }

    private func categoryCell(
        title: String, counterText: String?, isSelected: Bool, action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            TVSelectionRowLabel(title: Text(title), isSelected: isSelected, singleLine: true) {
                if let counterText {
                    TVCategoryCounterChip(text: counterText)
                }
            }
        }
        .tvActionRowButtonStyle()
        .accessibilityLabel(Text(title))
        .accessibilityValue(isSelected ? Text("Ausgewählt") : Text(""))
        .accessibilityHint(Text("Wählt diese Kategorie sofort aus."))
    }

    // MARK: - Auswahl

    /// Identische Persistenz-Aufrufe zu `DiscoverGroupSelectionScreen.choose`.
}

/// Das Auswahlraster der Mehrfachauswahl (B-786 PR 3).
///
/// Eigene View statt weiterer Methoden auf `TVCategorySelectionScreen`: Der Struct-Body dort
/// reißt sonst den SwiftLint-`type_body_length`-Cap. Eine zweite Datei wäre der übliche Weg
/// (T-007-Muster), hätte hier aber einen Eintrag im Xcode-Projekt gebraucht — und der entsteht
/// nur über `xcodegen`, das die eingecheckte CocoaPods-Einbindung entfernt.
/// Eine eigene View ist ohnehin die passendere SwiftUI-Zerlegung.
private struct TVCategoryMultiSelectGrid: View {
    let groups: [ChannelGroupSummary]
    /// Gewählte Kategorien in Anzeigereihenfolge; `nil` ist der „Ohne Gruppe"-Eintrag.
    let selection: [String?]
    let columns: [GridItem]
    let spacing: CGFloat
    let onToggle: (String?) -> Void

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        LazyVGrid(columns: columns, spacing: spacing) {
            ForEach(groups) { group in
                cell(for: group)
            }
        }
    }

    private func cell(for group: ChannelGroupSummary) -> some View {
        let isSelected = selection.contains { $0 == group.groupTitle }
        // Bereits Gewähltes bleibt IMMER bedienbar — sonst wäre eine volle Auswahl eine Sackgasse.
        let isEnabled = DiscoverGroupSelectionToggle.canToggle(group.groupTitle, in: selection)
        let title = group.groupTitle ?? String(localized: "Ohne Gruppe")

        return Button {
            onToggle(group.groupTitle)
        } label: {
            TVSelectionRowLabel(title: Text(title), isSelected: isSelected, singleLine: true) {
                TVCategoryCounterChip(text: group.channelCount.formatted())
            }
        }
        // Abgeblendet statt versteckt: Die Kategorie bleibt sichtbar und der Fokus läuft weiter
        // durch das Raster, nur auswählen geht nicht (Nutzerentscheid 2026-09-05).
        .opacity(isEnabled ? 1 : 0.4)
        .tvActionRowButtonStyle()
        .disabled(!isEnabled)
        .accessibilityLabel(Text(title))
        .accessibilityAddTraits(.isToggle)
        .accessibilityValue(isSelected ? Text("Ausgewählt") : Text("Nicht ausgewählt"))
        .accessibilityHint(
            isEnabled
                ? Text("Schaltet diese Kategorie ein oder aus.")
                : Text("Höchstzahl erreicht. Wähle zuerst eine andere Kategorie ab.")
        )
    }
}

/// Zähler-Chip der Kategoriezeilen (Begleitinhalt vor dem Haken).
private struct TVCategoryCounterChip: View {
    let text: String

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Text(text)
            .font(TextRole.meta.font)
            .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
            .padding(.horizontal, Spacing.s16)
            .padding(.vertical, Spacing.s8)
            .background(DesignTokens.chipFill(for: colorScheme), in: Capsule())
    }
}
