import SwiftUI
import IPTVModels
import IPTVSync
import IPTVDesignSystem

// Modul-intern, weil auch das tvOS-Layout diese gemeinsam vorbereitete Kopfzeile verwendet.
extension CatalogGroupContent {
    #if os(tvOS)
    var catalogHeader: some View { tvCatalogHeader }
    #endif

    /// „Inhalt verwalten“: schiebt die Seite „Inhalt“ auf, vorgewählt mit dem Bereich dieses Tabs (B-906).
    func openContentOverviewAction() -> () -> Void {
        { showsContentOverview = true }
    }

    /// Breite, nach der Rand und Titel rechnen: die gemessene Fensterbreite (B-898 R7a). Vor der ersten Messung
    /// trägt die Size Class nur als Anfangswert (regulär ab Klasse M, sonst S), danach gilt allein die Breite.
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

    // MARK: - Kategorie ausblenden / als Favorit markieren

    func hideGroupButton(for row: CatalogGroupRow) -> some View {
        Button("Kategorie ausblenden", systemImage: "eye.slash") {
            hideGroup(row)
        }
    }

    /// B-834: steht im Kontextmenü VOR „Kategorie ausblenden" (nicht destruktiv zuerst).
    func favoriteGroupButton(for row: CatalogGroupRow) -> some View {
        Button(
            row.isFavorite ? LocalizedStringKey("Favorit entfernen") : LocalizedStringKey("Als Favorit markieren"),
            systemImage: row.isFavorite ? "star.slash" : "star"
        ) {
            setGroupFavorite(row, isFavorite: !row.isFavorite)
        }
    }

    /// Schreiben ist selten (Nutzer-Interaktion) — frischer Repository-Aktor pro Aufruf
    /// (Muster `toggleFavorite`); danach Liste neu laden, damit die Zeile sofort verschwindet.
    func hideGroup(_ row: CatalogGroupRow) {
        let container = modelContext.container
        let kind = kind
        Task {
            do {
                try await HiddenGroupRepository.make(modelContainer: container).hide(
                    sourceID: row.sourceID, kind: kind, groupTitle: row.groupTitle
                )
            } catch {
                logQuietFailure(error, "CatalogGridScreen.hideGroup")
            }
            await loadGroups()
        }
    }

    /// B-834: schreibt den Zielzustand explizit (kein Toggle — zwei Geräte mit altem Stand
    /// kippten sonst in den falschen Zustand); Muster `hideGroup`.
    func setGroupFavorite(_ row: CatalogGroupRow, isFavorite: Bool) {
        let container = modelContext.container
        let kind = kind
        Task {
            do {
                let repository = FavoriteGroupRepository.make(modelContainer: container)
                if isFavorite {
                    try await repository.favorite(
                        sourceID: row.sourceID, kind: kind, groupTitle: row.groupTitle
                    )
                } else {
                    try await repository.unfavorite(
                        sourceID: row.sourceID, kind: kind, groupTitle: row.groupTitle
                    )
                }
            } catch {
                logQuietFailure(error, "CatalogGridScreen.setGroupFavorite")
            }
            await loadGroups()
        }
    }
}
