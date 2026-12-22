import SwiftUI
import SwiftData
import IPTVDesignSystem
import IPTVModels
import IPTVSync

struct SettingsDiscoverSection: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.modelContext) private var modelContext
    @Environment(ImportFlowController.self) private var importController
    @Environment(ParentalControlModel.self) private var parentalControl
    @AppStorage(HeroGroupSelectionStore.revisionKey) private var heroSelectionRevision = 0
    /// B-979: Die Favoriten der aktiven Quelle — Grundlage der Zeilenanzeige „Favoriten".
    @Query private var favorites: [FavoriteChannel]

    let source: SourceSnapshot?
    let onSelect: (DiscoverGroupSelectionTarget) -> Void

    /// B-786 PR 3: Entdecken ist eine Mehrfachauswahl, die Start-Bühne bleibt Einzelwahl.
    /// B-876 PR 7b: Die Zustände tragen die Lese-Epoche, unter der sie gelesen wurden (`LockBound`);
    /// gezeigt wird nur, was unter der jetzigen Epoche zulässig ist, sonst synchron „lädt".
    @State private var filmBound = LockBound(DiscoverGroupSelectionListLoadState.idle)
    @State private var seriesBound = LockBound(DiscoverGroupSelectionListLoadState.idle)
    @State private var heroBound = LockBound(DiscoverGroupSelectionLoadState.idle)
    @State private var favoriteCountBound = LockBound(HeroStageFavoriteCountState.loading)
    @State private var retryRevision = 0

    private var filmState: DiscoverGroupSelectionListLoadState {
        filmBound.shown(under: parentalControl.lockEpoch, neutral: .loading)
    }

    private var seriesState: DiscoverGroupSelectionListLoadState {
        seriesBound.shown(under: parentalControl.lockEpoch, neutral: .loading)
    }

    private var heroState: DiscoverGroupSelectionLoadState {
        heroBound.shown(under: parentalControl.lockEpoch, neutral: .loading)
    }

    private var favoriteCountState: HeroStageFavoriteCountState {
        favoriteCountBound.shown(under: parentalControl.lockEpoch, neutral: .loading)
    }

    var body: some View {
        Section("Startseite") {
            if let source {
                Button(action: { selectHero(source: source) }, label: {
                    SettingsSelectionRow(
                        title: "Start-Bühne",
                        selection: heroSelectionLabel(source: source),
                        isAvailable: heroState.hasContent
                    )
                })
                .disabled(!heroState.hasContent)
                .accessibilityHint(Text("Wählt die Film-Kategorie für die Start-Bühne."))

                Button(action: { select(.vod, source: source) }, label: {
                    SettingsSelectionRow(
                        title: "Filme entdecken",
                        selection: listSelectionLabel(filmState, kind: .vod),
                        isAvailable: filmState.hasContent
                    )
                })
                .disabled(!filmState.hasContent)

                Button(action: { select(.series, source: source) }, label: {
                    SettingsSelectionRow(
                        title: "Serien entdecken",
                        selection: listSelectionLabel(seriesState, kind: .series),
                        isAvailable: seriesState.hasContent
                    )
                })
                .disabled(!seriesState.hasContent)

                if filmState == .failed || seriesState == .failed || heroState == .failed {
                    Label("Kategorien konnten nicht geladen werden.", systemImage: "exclamationmark.triangle")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    Button(action: retry) {
                        SettingsActionRowLabel(title: "Erneut versuchen", leadingSymbol: "arrow.clockwise")
                    }
                    .leinwandFocusableButtonStyle()
                    .settingsActionRowInsets()
                }
            } else {
                ContentUnavailableView {
                    Label("Keine aktive Quelle", systemImage: "tray")
                } description: {
                    Text("Wähle zuerst eine Quelle aus, um Start-Bühne und Entdecken festzulegen.")
                }
            }
        }
        .listRowBackground(DesignTokens.elevatedBackground(for: colorScheme))
        .restartingTask(id: loadID) { await loadSelections() }
        .task(id: source?.id) {
            for await _ in ModelSaveTicks.stream(touching: ["HiddenGroup", "CachedChannelGroup"]) {
                await loadSelections()
            }
        }
    }

    /// Gespeicherter Auswahlstand je Art. Das Source-Snapshot wird aus der reaktiven SwiftData-
    /// Abfrage des Eltern-Screens neu erzeugt; nur bei noch fehlendem Sync-Feld gilt der alte
    /// UserDefaults-Wert als reiner Lesefallback.
    private func storedList(for kind: ChannelKind) -> DiscoverGroupSelectionListState {
        guard let source else { return .unset }
        return DiscoverGroupSelectionStore.storedList(source: source, kind: kind)
    }

    private var loadID: String {
        let sourceKey = source?.id.uuidString ?? "none"
        let filmKey = source?.discoverVODSelectionData?.hashValue ?? 0
        let seriesKey = source?.discoverSeriesSelectionData?.hashValue ?? 0
        let importKey = importController.isPresented ? "1" : "0"
        // B-979: Ein neuer oder entfernter Stern zählt die Favoriten der Start-Bühne neu.
        let favoritesKey = source.map { HeroStageFavorites.fingerprint(of: favorites, sourceID: $0.id) } ?? 0
        return "\(sourceKey)|\(filmKey)|\(seriesKey)|\(heroSelectionRevision)|\(retryRevision)|\(importKey)|\(parentalControl.lockEpochToken)|\(favoritesKey)"
    }

    private func select(_ kind: ChannelKind, source: SourceSnapshot) {
        onSelect(DiscoverGroupSelectionTarget(
            sourceID: source.id,
            kind: kind,
            surface: .discover
        ))
    }

    private func selectHero(source: SourceSnapshot) {
        onSelect(DiscoverGroupSelectionTarget(
            sourceID: source.id,
            kind: .vod,
            surface: .heroStage
        ))
    }

    private func loadSelections() async {
        guard let source, !importController.isPresented else {
            filmBound = LockBound(.idle)
            seriesBound = LockBound(.idle)
            heroBound = LockBound(.idle)
            favoriteCountBound = LockBound(.loading)
            return
        }
        // B-876 PR 7b: Die Epoche dieses Laufs. Ein Ergebnis, das unter einer älteren gelesen wurde
        // (auch der unabhängige `ModelSaveTicks`-Lauf), wird verworfen.
        let epoch = parentalControl.lockEpoch

        // Entdecken-Zeilen behalten ihren Wert über den Abgleich hinweg:
        // Jede Auswahl stößt diesen Lauf an, ein bedingungsloses `.loading` ließe den Zeilenwert
        // nach jedem Häkchen kurz auf „Wird geladen …" springen.
        // Der Komfort gilt nur innerhalb derselben erlaubten Epoche (`LockBound.start`).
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
            modelContainer: modelContext.container,
            surface: .heroStage,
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

    private func retry() {
        retryRevision += 1
    }

    /// Zeilenwert der Entdecken-Reihen: **die Anzahl, nicht die Namen** (Nutzerentscheid
    /// 2026-09-05). Die Zeile bleibt dadurch kurz und ruhig, egal wie lang die Kategorienamen des
    /// Anbieters sind; welche es sind, zeigt die Auswahlseite.
    ///
    /// „Keine" ist ein gültiger Zustand, kein Fehler: Wer alle Kategorien abwählt, will dort keine
    /// Reihe — anders als „Nicht verfügbar", wo es gar nichts zu wählen gibt.
    private func listSelectionLabel(
        _ state: DiscoverGroupSelectionListLoadState, kind: ChannelKind
    ) -> String? {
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
    private func heroSelectionLabel(source: SourceSnapshot) -> String? {
        let chosen = HeroGroupSelectionStore.favoritesChosen(sourceID: source.id)
        if chosen, case .loading = favoriteCountState, heroState.hasContent {
            return String(localized: "Wird geladen …")
        }
        if HeroStageSourceDecision.settingsLabel(
            favoritesChosen: chosen, favoriteCount: favoriteCountState.count
        ) == .favorites, heroState.hasContent {
            return String(localized: "Favoriten")
        }
        return selectionLabel(heroState)
    }

    private func selectionLabel(_ state: DiscoverGroupSelectionLoadState) -> String? {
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
