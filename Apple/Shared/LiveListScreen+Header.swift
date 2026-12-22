import SwiftUI
import Foundation
import IPTVModels
import IPTVSync
import IPTVDesignSystem

struct LiveGroupLoadTaskID: Equatable {
    let sourceIDs: [UUID]
    let importPresented: Bool
    let favoriteIDs: [UUID]
    let hiddenGroupIDs: [UUID]
    let favoriteGroupIDs: [UUID]
    /// B-876: eine neue Lese-Epoche (Sperrstand oder Katalog-Zähler) liest die Liste neu.
    let lockEpoch: ContentLockEpoch
}

// Modul-intern, weil auch das tvOS-Layout diese gemeinsam vorbereitete Kopfzeile verwendet.
extension LiveListContent {
    #if os(tvOS)
    var liveHeader: some View { tvLiveHeader }
    #endif

    /// „Inhalt verwalten“: schiebt die Seite „Inhalt“ auf, vorgewählt mit LiveTV (B-906).
    func openContentOverviewAction() -> () -> Void {
        { showsContentOverview = true }
    }

    /// Breite, nach der Rand und Titel rechnen: die gemessene Fensterbreite (B-898 R7b), nicht die Size Class.
    var effectiveWindowWidth: CGFloat {
        GridMetrics.resolvedWindowWidth(measured: windowWidth, isRegularSizeClass: horizontalSizeClass == .regular)
    }

    var categoryHorizontalInset: CGFloat {
        #if os(tvOS)
        GridMetrics(windowWidth: 1_920, isTV: true).margin
        #else
        GridMetrics(windowWidth: effectiveWindowWidth).margin
        #endif
    }

    /// B-876: Die veröffentlichten Daten gelten nur für die Epoche, unter der sie gelesen wurden.
    /// Beim Wieder-Sperren und nach einem Import ist das **synchron** falsch — die Ansicht zeigt dann
    /// nur die neutrale Fläche, ehe irgendein `await` des Neuladens zurückkehrt.
    var isDataPermitted: Bool { parentalControl.lockEpoch.permitsData(builtFor: loadedLockEpoch) }

    func loadGroups() async {
        loadEpoch += 1
        let lockEpoch = parentalControl.lockEpoch
        let scope = lockEpoch.scope
        // Nicht mehr zulässige Daten werden vor dem ersten `await` verworfen, nicht erst überschrieben.
        if !lockEpoch.permitsData(builtFor: loadedLockEpoch) {
            groups = []
            languageIndex = .empty
            favoriteCount = 0
            hasLockedContent = false
            loadedLockEpoch = nil
        }
        let epoch = loadEpoch
        let sourceIDs = sources.map(\.id)
        guard !sourceIDs.isEmpty else {
            groups = []
            languageIndex = .empty
            favoriteCount = 0
            hasLockedContent = false
            loadedLockEpoch = lockEpoch
            isLoading = false
            return
        }
        let cache = await ChannelCacheRepository.makeBackground(modelContainer: modelContext.container)
        await liveGroupPreheater.prepare(sourceIDs: sourceIDs, modelContainer: modelContext.container)
        // B-834: Favoriten-Kategorien stehen direkt unter der „Favoriten"-Zeile.
        // B-876: Der Sperrstand wird auf dem Hauptakteur gelesen, bevor die Abfrage abseits läuft.
        let listing = try? await cache.groupListing(
            sourceIDs: sourceIDs, kind: .live, locks: scope
        )
        let summaries = ChannelCacheRepository.favoritesFirst(listing?.summaries ?? [])
        // Unter greifender Sperre zählt nur, was sichtbar sein darf; sonst der bisherige Weg.
        let resolvedFavorites = (try? await cache.favoriteChannelSnapshots(
            kind: .live, sourceIDs: sourceIDs, locks: scope.snapshot
        ).count) ?? 0
        let loadedGroups = summaries.map {
            LiveGroupRow(summary: $0)
        }
        let loadedLanguageIndex = await Task.detached(priority: .userInitiated) {
            LiveGroupLanguageIndex.make(for: loadedGroups)
        }.value
        // Das Ergebnis gilt nur, wenn die Epoche beim Übernehmen noch dieselbe ist.
        guard !Task.isCancelled, RestartingTaskRun.isCurrentRun, epoch == loadEpoch, lockEpoch == parentalControl.lockEpoch else { return }
        loadedLockEpoch = lockEpoch
        groups = loadedGroups
        languageIndex = loadedLanguageIndex
        favoriteCount = resolvedFavorites
        hasLockedContent = listing?.hasLockedContent ?? false
        isLoading = false
    }

    // MARK: - Kategorie als Favorit markieren (B-834)

    /// Steht im Kontextmenü VOR „Kategorie ausblenden" (nicht destruktiv zuerst).
    func favoriteGroupButton(for row: LiveGroupRow) -> some View {
        Button(
            row.isFavorite ? LocalizedStringKey("Favorit entfernen") : LocalizedStringKey("Als Favorit markieren"),
            systemImage: row.isFavorite ? "star.slash" : "star"
        ) {
            setGroupFavorite(row, isFavorite: !row.isFavorite)
        }
    }

    /// Muster `hideGroup` — Zielzustand explizit (kein Toggle), danach Reload.
    func setGroupFavorite(_ row: LiveGroupRow, isFavorite: Bool) {
        let container = modelContext.container
        Task {
            do {
                let repository = FavoriteGroupRepository.make(modelContainer: container)
                if isFavorite {
                    try await repository.favorite(
                        sourceID: row.sourceID, kind: .live, groupTitle: row.groupTitle
                    )
                } else {
                    try await repository.unfavorite(
                        sourceID: row.sourceID, kind: .live, groupTitle: row.groupTitle
                    )
                }
            } catch {
                logQuietFailure(error, "LiveListScreen.setGroupFavorite")
            }
            await loadGroups()
        }
    }
}

extension LiveListContent {
    /// B-876: „Gesperrte Inhalte anzeigen" / „Wieder sperren" am Listenende (nur wenn nötig).
    var listFooter: ParentalListFooter? {
        ParentalListFooter.resolve(
            hasLockedContent: hasLockedContent, hasMarkedLocked: groups.contains(where: \.isLocked),
            model: parentalControl
        )
    }

    /// Eindeutiger Ladebildschirm ohne irreführenden „0 Sender“-Zwischenwert.
    var loadingState: some View {
        VStack(spacing: Spacing.s16) {
            ProgressView()
                .controlSize(.large)
            Text("Live-TV wird geladen")
                .font(.title3.weight(.semibold))
            Text("Kategorien werden vorbereitet …")
                .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    var emptyState: some View {
        ContentUnavailableView {
            Label("Keine Live-Kanäle", systemImage: "tv.slash")
        } description: {
            Text("Aktualisiere eine Quelle, um Kanäle zu laden.")
        }
    }
}
