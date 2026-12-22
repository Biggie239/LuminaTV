import SwiftUI
import SwiftData
import IPTVDesignSystem
import IPTVModels
import IPTVSync

struct DiscoverGroupSelectionScreen: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(ImportFlowController.self) private var importController
    @Environment(ParentalControlModel.self) private var parentalControl
    @AppStorage(HeroGroupSelectionStore.revisionKey) private var heroSelectionRevision = 0
    @Query private var sources: [Source]
    /// B-979: Die Favoriten, aus denen die Zeile „Favoriten" (nur Start-Bühne) ihre Zahl bezieht.
    @Query private var favorites: [FavoriteChannel]

    let target: DiscoverGroupSelectionTarget

    /// B-876 PR 7b: Die Ladezustände tragen die Lese-Epoche (`LockBound`); gezeigt wird nur, was unter
    /// der jetzigen Epoche zulässig ist, sonst synchron „lädt" — nie ein alter gesperrter Name.
    @State private var stateBound = LockBound(DiscoverGroupSelectionLoadState.idle)
    /// B-786 PR 3: Entdecken ist eine Mehrfachauswahl, die Start-Bühne bleibt eine Einzelwahl —
    /// deshalb zwei Zustände statt eines gemeinsamen mit einem Fall, den die Bühne nie hat.
    @State private var listBound = LockBound(DiscoverGroupSelectionListLoadState.idle)
    /// B-979: Die sperrgerechte Favoritenzahl der Start-Bühne, gebunden an die Lese-Epoche wie die Gruppen.
    @State private var favoriteCountBound = LockBound(HeroStageFavoriteCountState.loading)
    @State private var retryRevision = 0
    @State private var isPersistingList = false
    /// Letzter Tipp, bis `@Query` denselben Stand zeigt. Sonst läse der nächste Tipp die alte Liste.
    @State private var pendingGroupTitles: [String?]?
    @State private var pendingBaseline: DiscoverGroupSelectionListState = .unset
    @State private var windowWidth: CGFloat = 0

    private var isMultiSelect: Bool { target.surface == .discover }

    private var state: DiscoverGroupSelectionLoadState {
        stateBound.shown(under: parentalControl.lockEpoch, neutral: .loading)
    }

    private var listState: DiscoverGroupSelectionListLoadState {
        listBound.shown(under: parentalControl.lockEpoch, neutral: .loading)
    }

    /// Die kanonische gespeicherte Liste: Unter greifender Sperre bleiben gespeicherte, unsichtbare
    /// Kategorien erhalten (ohne Namen); die sichtbare Auswahl ist nur die Projektion davon.
    private func canonicalTitles(_ groups: [ChannelGroupSummary]) -> [String?] {
        DiscoverGroupSelectionCanonical.titles(
            groups: groups, stored: storedList, preservesHidden: listBound.wasReadUnderEnforcingLock
        )
    }

    init(target: DiscoverGroupSelectionTarget) {
        self.target = target
        let sourceID = target.sourceID
        _sources = Query(filter: #Predicate<Source> { $0.id == sourceID })
    }

    var body: some View {
        List {
            titleRow
            if isMultiSelect {
                multiSelectContent
            } else {
                singleSelectContent
            }
        }
        .leinwandScrollContentMargins(GridMetrics(windowWidth: effectiveWindowWidth).margin)
        .leinwandFormBackground(colorScheme)
        .settingsContentWidth()
        .background(DesignTokens.background(for: colorScheme))
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { windowWidth = $0 }
        .leinwandPageBar(titleKey, showsTitle: true)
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

    // MARK: - Mehrfachauswahl (Entdecken)

    @ViewBuilder
    private var multiSelectContent: some View {
        switch listState {
        case .idle, .loading:
            ProgressView("Kategorien werden geladen …")
        case .empty:
            ContentUnavailableView {
                Label("Keine Kategorien", systemImage: "rectangle.stack")
            } description: {
                Text("Für diese Quelle sind keine sichtbaren Kategorien verfügbar.")
            }
        case .failed:
            failedContent
        case let .content(groups):
            // Die Auswahl wird HIER abgeleitet, nicht mitgeführt: Der Speicher ist synchron
            // lesbar, also kann diese Ableitung nie veralten. Genau das war die Ursache der vier
            // Nebenläufigkeits-Runden an PR #484.
            let titles = DiscoverGroupSelectionPresentation.selected(
                groups: groups, stored: storedList
            ).map(\.groupTitle)
            let canonical = canonicalTitles(groups)
            Section {
                ForEach(groups) { group in
                    multiSelectRow(group: group, selection: titles, canonical: canonical)
                }
                .listRowBackground(DesignTokens.elevatedBackground(for: colorScheme))
            } footer: {
                Text(footerText(selectedCount: canonical.count))
            }
        }
    }

    /// Eine Kategorie-Zeile der Mehrfachauswahl.
    ///
    /// Bereits gewählte Zeilen bleiben **immer** bedienbar — sonst wäre eine volle Auswahl eine
    /// Sackgasse. Nicht gewählte werden bei erreichter Höchstzahl abgeblendet und deaktiviert
    /// (Nutzerentscheid 2026-09-05), die Begründung steht in der Fußnote unter der Liste.
    private func multiSelectRow(
        group: ChannelGroupSummary, selection: [String?], canonical: [String?]
    ) -> some View {
        let isSelected = selection.contains { $0 == group.groupTitle }
        let canToggle = DiscoverGroupSelectionToggle.canToggle(group.groupTitle, in: canonical)
        return Button(action: { toggle(group.groupTitle) }, label: {
            HStack {
                Text(group.groupTitle ?? String(localized: "Ohne Gruppe"))
                Spacer()
                Text(group.channelCount.formatted())
                    .font(.caption)
                    .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
                if isSelected {
                    // Zustand nie nur über Farbe (A11y): das Häkchen ist das Signal, in Text primär (E8, N6).
                    Image(systemName: "checkmark")
                        .bold()
                        .foregroundStyle(DesignTokens.primaryText(for: colorScheme))
                        .accessibilityHidden(true)
                }
            }
            .contentShape(Rectangle())
        })
        .disabled(!canToggle || isPersistingList)
        .accessibilityAddTraits(.isToggle)
        .accessibilityValue(isSelected ? Text("Ausgewählt") : Text("Nicht ausgewählt"))
        .accessibilityHint(canToggle ? Text("") : Text("Höchstzahl erreicht. Wähle zuerst eine andere Kategorie ab."))
    }

    // MARK: - Einzelwahl (Start-Bühne)

    @ViewBuilder
    private var singleSelectContent: some View {
        switch state {
        case .idle, .loading:
            ProgressView("Kategorien werden geladen …")
        case .empty:
            ContentUnavailableView {
                Label("Keine Kategorien", systemImage: "rectangle.stack")
            } description: {
                Text("Für diese Quelle sind keine sichtbaren Kategorien verfügbar.")
            }
        case .failed:
            failedContent
        case let .content(groups, selected):
            let favoritesActive = HeroStageSourceDecision.effective(
                favoritesChosen: HeroGroupSelectionStore.favoritesChosen(sourceID: target.sourceID),
                favoriteCount: favoriteCount
            ) == .favorites
            favoritesSection(isSelected: favoritesActive)
            ForEach(groups) { group in
                let isSelected = !favoritesActive && selected.groupTitle == group.groupTitle
                Button(action: { choose(group.groupTitle) }, label: {
                    HStack {
                        Text(group.groupTitle ?? String(localized: "Ohne Gruppe"))
                        Spacer()
                        Text(group.channelCount.formatted())
                            .font(.caption)
                            .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
                        if isSelected {
                            Image(systemName: "checkmark")
                                .bold()
                                .foregroundStyle(DesignTokens.primaryText(for: colorScheme))
                                .accessibilityHidden(true)
                        }
                    }
                    .contentShape(Rectangle())
                })
                .accessibilityValue(isSelected ? Text("Ausgewählt") : Text(""))
            }
            .listRowBackground(DesignTokens.elevatedBackground(for: colorScheme))
        }
    }

    private var failedContent: some View {
        ContentUnavailableView {
            Label("Kategorien konnten nicht geladen werden", systemImage: "exclamationmark.triangle")
        } description: {
            Text("Bitte versuche es erneut.")
        } actions: {
            Button("Erneut versuchen", action: retry)
                .dialogButtonStyle()
        }
    }

    /// Der gespeicherte Auswahlstand, synchron gelesen.
    ///
    /// Ein noch nicht in `@Query` angekommener Tipp gilt zuerst; weicht die Quelle vom Stand vor
    /// dem Tipp ab, hat Cloud gewonnen. Bewusst der ROHE Zustand: `.unset` muss unterscheidbar
    /// bleiben, sonst verlöre die Anzeige den Fallback auf die größte Gruppe.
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

    private var selectionRevision: Int {
        switch target.surface {
        case .heroStage: heroSelectionRevision
        case .discover: 0
        }
    }

    /// **Ohne die Auswahlrevision.** Der Ladelauf holt nur noch das Gruppenverzeichnis, und das
    /// ändert sich durch ein Häkchen nicht. Die Auswahl kommt über `@Query` und den ausstehenden
    /// Tipp, nicht über einen neuen Verzeichnis-Lauf.
    private var loadID: String {
        let revision = isMultiSelect ? 0 : selectionRevision
        // B-979: Ein neuer oder entfernter Stern zählt die Favoriten der Start-Bühne neu.
        let favoritesKey = target.surface == .heroStage ? HeroStageFavorites.fingerprint(of: favorites, sourceID: target.sourceID) : 0
        return "\(target.id)|\(revision)|\(retryRevision)|\(importController.isPresented)|\(parentalControl.lockEpochToken)|\(favoritesKey)"
    }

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
                modelContainer: modelContext.container, lockScope: parentalControl.discoverLockScopeProvider)
            let loaded = await loader.load(sourceID: target.sourceID, kind: target.kind)
            guard !Task.isCancelled, RestartingTaskRun.isCurrentRun else { return }
            // Kein Epochen-Riegel mehr nötig: Dieser Lauf schreibt nur noch GRUPPEN. Selbst ein
            // überholtes Ergebnis kann die Auswahl nicht mehr beschädigen — sie steht im
            // Speicher, nicht in diesem Zustand.
            // B-876 PR 7b: Ein Ergebnis unter älterer Epoche (später Tick-Lauf) wird verworfen.
            listBound.finish(loaded: loaded, captured: epoch, under: parentalControl.lockEpoch, neutral: .loading) {
                DiscoverGroupSelectionListRefresh.stateWhenFinishing(loaded: $0, current: $1)
            }
        } else {
            await loadHeroStageGroups()
        }
    }

    /// Mehrfachauswahl: Tippen schaltet um und **bleibt auf der Seite** — anders als die
    /// Einzelwahl, die sofort zurückspringt.
    ///
    /// Gelesen wird die aktuell angezeigte Auswahl, geschrieben der Cloud-Speicher. Der Tipp gilt
    /// sofort als Anzeige, damit der nächste Tipp denselben Stand liest — auch bevor `@Query`
    /// den neuen Blob zeigt.
    private func toggle(_ groupTitle: String?) {
        guard case let .content(groups) = listState, !isPersistingList else { return }
        // B-876 PR 7b: Der Tipp wirkt auf die kanonische gespeicherte Liste, nicht auf die sichtbare Projektion.
        let titles = canonicalTitles(groups)
        guard let updated = DiscoverGroupSelectionToggle.toggled(groupTitle, in: titles) else {
            return  // Höchstzahl erreicht; die Zeile ist ohnehin deaktiviert.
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
                logQuietFailure(error, "DiscoverGroupSelectionScreen.toggle")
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

    /// Einzelwahl (Start-Bühne): gilt sofort und springt zurück — unverändertes Verhalten. Alle Wahlen
    /// laufen über die Fassade des Stores (B-979).
    private func choose(_ groupTitle: String?) {
        HeroGroupSelectionStore.chooseCategory(groupTitle, sourceID: target.sourceID)
        dismiss()
    }

    private func retry() {
        retryRevision += 1
    }
}

private extension DiscoverGroupSelectionScreen {
    private var favoriteCount: Int {
        favoriteCountBound.shown(under: parentalControl.lockEpoch, neutral: .loading).count
    }

    /// Start-Bühne: Gruppen und sperrgerechte Favoritenzahl unter derselben Lese-Epoche laden.
    func loadHeroStageGroups() async {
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

    /// Die Sektion „Favoriten" — nur sichtbar, solange die Quelle Favoriten hat (E1).
    @ViewBuilder
    func favoritesSection(isSelected: Bool) -> some View {
        if HeroStageSourceDecision.offersFavorites(favoriteCount: favoriteCount) {
            Section { favoritesRow(isSelected: isSelected) }
                .listRowBackground(DesignTokens.elevatedBackground(for: colorScheme))
        }
    }

    /// B-979 (E1): Die Zeile „Favoriten" — nur sichtbar, solange die Quelle mindestens einen (sperrgerecht
    /// gezählten) Favoriten hat. Häkchen und Zustandsansage wie bei den Kategorie-Zeilen.
    private func favoritesRow(isSelected: Bool) -> some View {
        Button(action: chooseFavorites, label: {
            HStack {
                Label("Favoriten", systemImage: "star")
                Spacer()
                Text(favoriteCount.formatted())
                    .font(.caption)
                    .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
                if isSelected {
                    Image(systemName: "checkmark")
                        .bold()
                        .foregroundStyle(DesignTokens.primaryText(for: colorScheme))
                        .accessibilityHidden(true)
                }
            }
            .contentShape(Rectangle())
        })
        .accessibilityValue(isSelected ? Text("Ausgewählt") : Text(""))
    }

    private func chooseFavorites() {
        HeroGroupSelectionStore.chooseFavorites(sourceID: target.sourceID)
        dismiss()
    }

    private func footerText(selectedCount: Int) -> String {
        let limit = DiscoverRailLimit.perKind
        if selectedCount >= limit {
            return String(
                localized: "Höchstens \(limit.formatted()) Kategorien. Wähle zuerst eine ab, um eine andere hinzuzufügen."
            )
        }
        return String(localized: "Jede gewählte Kategorie wird eine eigene Reihe auf der Startseite. Höchstens \(limit.formatted()).")
    }

    /// B-898 R10a-2: gemessene Fensterbreite; Rand und Titel rechnen nach ihr, nie nach der Size Class.
    private var effectiveWindowWidth: CGFloat {
        GridMetrics.resolvedWindowWidth(measured: windowWidth, isRegularSizeClass: horizontalSizeClass == .regular)
    }

    /// Titel als erste Zeile der Liste (Bauart B): feste Texte, nie ein Name aus der Quelle.
    private var titleRow: some View {
        LeinwandPageTitle(
            Text(titleKey), metrics: PageTitleMetrics(windowWidth: effectiveWindowWidth, kind: .pushed),
            appliesHorizontalMargin: false
        )
        .leinwandTitleRow()
    }

    /// Dieselben drei Schlüssel wie zuvor; der Titel ist ein fester Text und trägt nie Quellennamen.
    private var titleKey: LocalizedStringKey {
        switch (target.surface, target.kind) {
        case (.heroStage, _):
            return "Start-Bühne"
        case (.discover, .vod):
            return "Filme entdecken"
        case (.discover, _):
            return "Serien entdecken"
        }
    }
}
