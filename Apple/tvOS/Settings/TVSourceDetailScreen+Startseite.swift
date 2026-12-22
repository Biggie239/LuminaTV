import SwiftUI
import IPTVDesignSystem
import IPTVModels
import IPTVSync

/// Linke Spalte (Aktiv-Toggle + STARTSEITE) für `TVSourceDetailScreen` (5a) — ausgelagert aus
/// `TVSourceDetailScreen.swift` (file_length-Aufteilung, Muster `SourceEditView`/
/// `SourceEditView+Actions.swift`), damit weder Datei noch Struct-Body den SwiftLint-
/// `type_body_length`/`file_length`-Cap sprengen. Reine strukturelle Aufteilung, keine
/// Verhaltensänderung. `leftColumn`, `startseiteLoadID` und `loadSelections` sind non-`private`
/// (SE-0169), weil `TVSourceDetailScreen.swift` sie in `detail(for:)`s Layout/`.task`-Verdrahtung
/// aufruft — alle übrigen Helfer bleiben `private` (nur innerhalb DIESER Datei genutzt).
extension TVSourceDetailScreen {
    // MARK: - Linke Spalte: Aktiv-Toggle + STARTSEITE

    func leftColumn(for source: Source) -> some View {
        VStack(alignment: .leading, spacing: Self.columnSpacing) {
            activeToggleCard(for: source)

            startseiteCaption
            startseiteRow(
                title: "Start-Bühne", state: heroState,
                action: {
                    navigate(.categorySelection(
                        DiscoverGroupSelectionTarget(sourceID: source.id, kind: .vod, surface: .heroStage)
                    ))
                }
            )
            startseiteListRow(
                title: "Filme entdecken", state: filmState, kind: .vod,
                action: {
                    navigate(.categorySelection(
                        DiscoverGroupSelectionTarget(sourceID: source.id, kind: .vod, surface: .discover)
                    ))
                }
            )
            startseiteListRow(
                title: "Serien entdecken", state: seriesState, kind: .series,
                action: {
                    navigate(.categorySelection(
                        DiscoverGroupSelectionTarget(sourceID: source.id, kind: .series, surface: .discover)
                    ))
                }
            )

            if filmState == .failed || seriesState == .failed || heroState == .failed {
                Label {
                    Text("Kategorien konnten nicht geladen werden.")
                        .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
                } icon: {
                    Image(systemName: "exclamationmark.triangle")
                        .foregroundStyle(DesignTokens.statusRed(for: colorScheme))
                }
                .font(TextRole.meta.font)
                Button { retryRevision += 1 } label: {
                    TVActionRowLabel(title: "Erneut versuchen", symbol: "arrow.clockwise")
                }
                .tvActionRowButtonStyle()
            }

            startseiteFootnote
        }
    }

    /// Handoff: „Aktive Quelle" als vollflächige Aktion. Aktivieren = geräte-lokale Wahl direkt
    /// setzen (Muster `TVSettingsSourceCard.onActivate`). Deaktivieren der BEREITS aktiven Quelle
    /// existiert produktseitig NICHT ohne Ersatzquelle (Brief) — dieselbe Selbstheilung wie
    /// `TVSettingsSourcesPane.task(id:)`/`ActiveSourceStore.resolveAndPersist`: die gespeicherte
    /// Wahl wird geleert, danach übernimmt der Resolver die älteste verbleibende Quelle. Ist DIESE
    /// Quelle selbst die älteste, bleibt sie aktiv — das ist die dokumentierte `ActiveSourceResolver`-
    /// Regel, kein UI-Bug (der Schalter „springt" dann sichtbar zurück auf Ein).
    private func activeToggleCard(for source: Source) -> some View {
        let binding = activeBinding(for: source)
        let isActive = binding.wrappedValue
        return Button {
            binding.wrappedValue.toggle()
        } label: {
            HStack(spacing: Spacing.s16) {
                Text("Aktive Quelle")
                    .font(TextRole.lineTitle.font)
                    .foregroundStyle(DesignTokens.primaryText(for: colorScheme))
                Spacer(minLength: 12)
                Image(systemName: isActive ? "checkmark.circle.fill" : "circle")
                    .font(TextRole.lineTitle.font)
                    .foregroundStyle(isActive ? DesignTokens.primaryText(for: colorScheme) : DesignTokens.secondaryText(for: colorScheme))
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, Spacing.s40)
            .padding(.vertical, Spacing.s24)
            .frame(maxWidth: .infinity)
            .background(DesignTokens.elevatedBackground(for: colorScheme), in: RoundedRectangle(cornerRadius: Radius.tv.surface))
        }
        .tvActionRowButtonStyle()
        .accessibilityLabel(Text("Aktive Quelle"))
        .accessibilityValue(Text(isActive ? "Aktiv" : "Inaktiv"))
        .accessibilityHint(Text(
            "Aktiviert oder deaktiviert diese Quelle für Start, Filme, Serien und Live. Ohne weitere Quelle bleibt sie aktiv."
        ))
    }

    private func activeBinding(for source: Source) -> Binding<Bool> {
        Binding(
            // Anzeige-Zustand über die AUFGELÖSTE aktive Quelle (Muster
            // `TVSettingsSourcesPane.activeSourceID`), nicht über den Rohwert — bei leerem/ungültigem
            // `activeSourceIDRaw` heilt der Resolver auf die älteste Quelle, und der Toggle spiegelt
            // dann korrekt, welche Quelle die App tatsächlich aktiv zeigt (B-525).
            get: {
                let committed = UUID(uuidString: activeSourceIDRaw)
                return sourceSwitchCoordinator.effectiveSourceID(committedSourceID: committed) == source.id
            },
            set: { setActive($0, for: source) }
        )
    }

    private func setActive(_ isOn: Bool, for source: Source) {
        // B-906 PR A: Berechtigung unmittelbar vor dem Wechsel (Tor am Ziel „Quellen-Detail").
        guard let authorization = parentalControl.authorization(for: .sourceManagement) else { return }
        guard !isOn else {
            let committed = UUID(uuidString: activeSourceIDRaw)
            sourceSwitchCoordinator.request(
                authorization: authorization,
                target: SourceSnapshot(copying: source),
                committedSourceID: committed,
                container: modelContext.container
            )
            return
        }
        guard let replacement = sources
            .filter({ $0.id != source.id })
            .min(by: { ($0.createdAt, $0.id.uuidString) < ($1.createdAt, $1.id.uuidString) })
        else { return }
        sourceSwitchCoordinator.request(
            authorization: authorization,
            target: SourceSnapshot(copying: replacement),
            committedSourceID: source.id,
            container: modelContext.container
        )
    }

    private var startseiteCaption: some View {
        Text("Startseite")
            .font(TextRole.small.font)
            .tracking(TextRole.smallTracking)
            .textCase(.uppercase)
            .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
            .padding(.top, Spacing.s8)
    }

    /// Zeilen-Werte + „›" im `SettingsSelectionRow`-Muster (Brief), als tvOS-Karte statt List-Zeile —
    /// identischer Stil zu den übrigen Bereichs-Panes (`TVSettingsSourcesPane`/`TVSettingsTMDBPane`).
    /// B-786 PR 3: Entdecken-Zeilen tragen einen Listenzustand, die Bühne einen Einzelzustand.
    /// Beide landen im selben Zeilen-Bauer — der kennt nur „verfügbar" und „Wert".
    private func startseiteListRow(
        title: LocalizedStringKey,
        state: DiscoverGroupSelectionListLoadState,
        kind: ChannelKind,
        action: @escaping () -> Void
    ) -> some View {
        startseiteRow(
            title: title, isAvailable: state.hasContent,
            selection: listSelectionLabel(state, kind: kind), action: action
        )
    }

    /// Gespeicherter Auswahlstand je Art aus der reaktiven Source-Zeile. Solange das neue
    /// CloudKit-Feld fehlt, liefert der Store die bisherige gerätelokale Wahl nur zum Lesen.
    private func storedList(for kind: ChannelKind) -> DiscoverGroupSelectionListState {
        guard let source else { return .unset }
        return DiscoverGroupSelectionStore.storedList(source: source, kind: kind)
    }

    private func startseiteRow(
        title: LocalizedStringKey, state: DiscoverGroupSelectionLoadState, action: @escaping () -> Void
    ) -> some View {
        startseiteRow(
            title: title, isAvailable: state.hasContent,
            selection: heroSelectionLabel(state), action: action
        )
    }

    private func startseiteRow(
        title: LocalizedStringKey,
        isAvailable: Bool,
        selection: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack {
                Text(title)
                    .font(TextRole.lineTitle.font)
                    .foregroundStyle(DesignTokens.primaryText(for: colorScheme))
                Spacer(minLength: 12)
                Text(selection)
                    .font(TextRole.meta.font)
                    .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
                    .lineLimit(1)
                if isAvailable {
                    Text("›")
                        .font(TextRole.lineTitle.font)
                        .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
                        .accessibilityHidden(true)
                }
            }
            .padding(.horizontal, Spacing.s40)
            .padding(.vertical, Spacing.s24)
            .frame(maxWidth: .infinity)
            .background(DesignTokens.elevatedBackground(for: colorScheme), in: RoundedRectangle(cornerRadius: Radius.tv.surface))
        }
        .tvActionRowButtonStyle()
        // B-605: Diese Abblendung kam bis dahin aus `IPTVTvFocusButtonStyle` und gilt jetzt
        // explizit hier — der Stil kennt die Farben der Zeile nicht und darf den Zustand nicht
        // erfinden. Hier ist das Abblenden sicher: Titel und Wert stehen als helle bzw.
        // sekundäre Schrift auf der erhöhten Karte und bleiben lesbar (im Simulator geprüft);
        // deaktivierte Bedienelemente sind zudem von der WCAG-Kontrastpflicht ausgenommen.
        // Anders als bei den Amber-CTAs, deren dunkelbraune Schrift darin verschwand.
        .opacity(isAvailable ? 1 : DesignTokens.disabledCardOpacity)
        .disabled(!isAvailable)
        .accessibilityLabel(Text(title))
        .accessibilityValue(Text(selection))
        .accessibilityHint(Text("Öffnet die Kategorie-Wahl."))
    }

    /// Identische Texte zu `SettingsDiscoverSection.selectionLabel`.
    /// Zeilenwert der Entdecken-Reihen: **die Anzahl, nicht die Namen** (Nutzerentscheid
    /// 2026-09-05) — wortgleich zu `SettingsDiscoverSection.listSelectionLabel` auf iOS.
    /// „Keine" ist ein gültiger Zustand: Wer alle Kategorien abwählt, will dort keine Reihe.
    private func listSelectionLabel(
        _ state: DiscoverGroupSelectionListLoadState, kind: ChannelKind
    ) -> String {
        switch state {
        case let .content(groups):
            // Anzahl aus dem Speicher ableiten statt aus einem mitgeführten Wert — dieselbe
            // Quelle, die auch der Wähler zeichnet.
            let selected = DiscoverGroupSelectionPresentation.selected(
                groups: groups, stored: storedList(for: kind)
            )
            switch selected.count {
            case 0: return String(localized: "Keine")
            default: return CountedText.categories(selected.count)
            }
        case .idle, .loading:
            return String(localized: "Wird geladen …")
        case .empty:
            return String(localized: "Nicht verfügbar")
        case .failed:
            return String(localized: "Laden fehlgeschlagen")
        }
    }

    /// Zeilenwert der Start-Bühne (B-979, E9): bei wirksamer Favoriten-Wahl „Favoriten" — auch wenn die Bühne
    /// mangels Bild auf die Kategorie zurückfällt; nur bei null Favoriten der Kategoriename.
    private func heroSelectionLabel(_ state: DiscoverGroupSelectionLoadState) -> String {
        guard state.hasContent, let source else { return selectionLabel(state) }
        let chosen = HeroGroupSelectionStore.favoritesChosen(sourceID: source.id)
        if chosen, case .loading = favoriteCountState { return String(localized: "Wird geladen …") }
        if HeroStageSourceDecision.settingsLabel(
            favoritesChosen: chosen, favoriteCount: favoriteCountState.count
        ) == .favorites {
            return String(localized: "Favoriten")
        }
        return selectionLabel(state)
    }

    private func selectionLabel(_ state: DiscoverGroupSelectionLoadState) -> String {
        switch state {
        case let .content(_, selected):
            selected.groupTitle ?? String(localized: "Ohne Gruppe")
        case .idle, .loading:
            String(localized: "Wird geladen …")
        case .empty:
            String(localized: "Nicht verfügbar")
        case .failed:
            String(localized: "Laden fehlgeschlagen")
        }
    }

    /// Verbatim aus dem Handoff („Quellen-Detail (5a)").
    private var startseiteFootnote: some View {
        Text("Bühne zeigt eine Filmgruppe oder deine Favoriten; ohne eigene Wahl folgt sie Filme entdecken.")
            .font(TextRole.meta.font)
            .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
            .padding(.top, Spacing.s8)
    }

    /// Aufgerufen aus `TVSourceDetailScreen.detail(for:)`s `.task(id:)` — deshalb non-`private`.
    func startseiteLoadID(for source: Source) -> String {
        let importKey = importController.isPresented ? "1" : "0"
        let filmKey = source.discoverVODSelectionData?.hashValue ?? 0
        let seriesKey = source.discoverSeriesSelectionData?.hashValue ?? 0
        // B-979: Ein neuer oder entfernter Stern zählt die Favoriten der Start-Bühne neu.
        let favoritesKey = HeroStageFavorites.fingerprint(of: favorites, sourceID: source.id)
        let epochKey = parentalControl.lockEpochToken
        return "\(source.id.uuidString)|\(filmKey)|\(seriesKey)|\(heroSelectionRevision)|\(retryRevision)|\(importKey)|\(epochKey)|\(favoritesKey)"
    }

    /// 1:1-Sequenz zu `SettingsDiscoverSection.loadSelections`. Aufgerufen aus
    /// `TVSourceDetailScreen.detail(for:)`s `.task`s — deshalb non-`private`.
    func loadSelections(for source: Source) async {
        guard !importController.isPresented else {
            filmBound = LockBound(.idle)
            seriesBound = LockBound(.idle)
            heroBound = LockBound(.idle)
            favoriteCountBound = LockBound(.loading)
            return
        }
        // B-876 PR 7b: Die Epoche dieses Laufs; ein Ergebnis unter älterer Epoche wird verworfen.
        let epoch = parentalControl.lockEpoch

        // Entdecken-Zeilen behalten ihren Wert über den Abgleich hinweg:
        // Jede Auswahl stößt diesen Lauf an, ein bedingungsloses `.loading` ließe den Zeilenwert
        // nach jedem Häkchen kurz auf „Wird geladen …" springen.
        filmBound.start(under: epoch, neutral: .loading) { DiscoverGroupSelectionListRefresh.stateWhenStarting(from: $0) }
        seriesBound.start(under: epoch, neutral: .loading) { DiscoverGroupSelectionListRefresh.stateWhenStarting(from: $0) }
        // Der Bühnenwert bleibt ein asynchroner Schnappschuss — anders als die Entdecken-Zeilen,
        // die seit dem Umbau beim Zeichnen aus dem Speicher abgeleitet werden. Deshalb behält er
        // seinen Prüfwert (Regel an `HeroSummaryFreshness`).
        let heroEpoche = heroSelectionRevision
        heroBound.start(under: epoch, neutral: .loading) { _ in .loading }
        let discoverLoader = DiscoverGroupSelectionListLoader.live(
            modelContainer: modelContext.container, lockScope: parentalControl.discoverLockScopeProvider
        )
        let heroLoader = DiscoverGroupSelectionLoader.live(
            modelContainer: modelContext.container, surface: .heroStage,
            lockScope: parentalControl.discoverLockScopeProvider
        )
        let loadedFilmState = await discoverLoader.load(sourceID: source.id, kind: .vod)
        let loadedSeriesState = await discoverLoader.load(sourceID: source.id, kind: .series)
        let loadedHeroState = await heroLoader.load(sourceID: source.id, kind: .vod)
        // B-979: Favoritenzahl unter derselben Epoche; die Zahl bleibt über einen Abgleich stehen.
        favoriteCountBound.start(under: epoch, neutral: .loading) { $0 }
        let countedFavorites = HeroStageFavorites.fingerprint(of: favorites, sourceID: source.id)
        let loadedCount = await HeroStageFavoriteCountLoader.load(
            sourceID: source.id, favorites: favorites, container: modelContext.container, epoch: epoch
        )
        guard !Task.isCancelled, RestartingTaskRun.isCurrentRun, self.source?.id == source.id else { return }
        // Hat die Selbstheilung des Laders selbst die Revision erhöht, verwirft dieser Riegel den
        // eigenen Lauf. Das ist folgenlos: Dieselbe Änderung startet den revisionsgebundenen Task
        // neu, der zweite Durchlauf findet nichts mehr zu heilen und übernimmt.
        // Kein Epochen-Riegel mehr: Die Entdecken-Zeilen leiten ihre Anzahl beim Zeichnen aus
        // dem Speicher ab, dieser Abschluss schreibt nur noch Gruppen und den Bühnenwert.
        // Der Import-Riegel bleibt: Ein Lauf, der kurz vor dem Overlay startete, darf danach
        // nicht doch noch Inhalt setzen und die Zeilen bedienbar machen.
        guard !importController.isPresented else { return }
        let now = parentalControl.lockEpoch
        // Nur übernehmen, wenn die Favoriten seit dem Start unverändert sind — sonst zählt der Folgelauf.
        if countedFavorites == HeroStageFavorites.fingerprint(of: favorites, sourceID: source.id) {
            favoriteCountBound.finish(loaded: loadedCount, captured: epoch, under: now, neutral: .loading) { loaded, _ in loaded }
        }
        filmBound.finish(loaded: loadedFilmState, captured: epoch, under: now, neutral: .loading) {
            DiscoverGroupSelectionListRefresh.stateWhenFinishing(loaded: $0, current: $1)
        }
        seriesBound.finish(loaded: loadedSeriesState, captured: epoch, under: now, neutral: .loading) {
            DiscoverGroupSelectionListRefresh.stateWhenFinishing(loaded: $0, current: $1)
        }
        // Überholter Lauf: Zwischen Start und Rückkehr hat jemand die Bühnen-Wahl geändert. Der
        // `.task(id:)`-Abbruch greift hier nicht — die `ModelSaveTicks`-Schleife hängt an keinem
        // `id` und schriebe sonst die alte Wahl in die Übersicht.
        guard HeroSummaryFreshness.mayPublish(
            capturedRevision: heroEpoche, currentRevision: heroSelectionRevision
        ) else { return }
        heroBound.finish(loaded: loadedHeroState, captured: epoch, under: now, neutral: .loading) { loaded, _ in loaded }
    }
}

private extension DiscoverGroupSelectionLoadState {
    var hasContent: Bool {
        if case .content = self { true } else { false }
    }
}

private extension DiscoverGroupSelectionListLoadState {
    /// `.content` gilt auch mit leerer Auswahl als bedienbar — die Seite muss erreichbar bleiben,
    /// damit man eine abgewählte Kategorie wieder anhaken kann.
    var hasContent: Bool {
        if case .content = self { true } else { false }
    }
}
