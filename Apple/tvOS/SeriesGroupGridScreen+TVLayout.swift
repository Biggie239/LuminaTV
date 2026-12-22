import SwiftUI
import IPTVModels
import IPTVSync
import IPTVDesignSystem

/// tvOS-Aufbau des M3U-Serien-Verzeichnis-Grids (B-533 ②, Task 3, Handoff-Design 7c/8f) —
/// `SeriesGroupGridScreen.card`/`.safeAreaInset` verzweigen per `#if os(tvOS)` hierher. iOS/
/// iPadOS bleiben bei `ContentPosterCard` byte-identisch (Produktentscheid-
/// Dokument, Punkt „reine View-Ebene"). Struktur-Zwilling von
/// `CatalogGroupGridScreen+TVLayout.swift` — bewusst eigene Datei wie das Basis-Dateipaar selbst.
///
/// Lade-/Sortier-/Favoriten-Logik läuft über die BESTEHENDEN Bindings aus
/// `SeriesGroupGridScreen.swift` (`toggleFavorite(_:)`, `catalogItem(for:)`, `sortMenu`, `sort`,
/// `seriesTarget`, `source`) — diese Datei fügt nur die Fokus-Poster-Karte (`TVFocusPosterCard`)
/// und den Header (`TVPosterGridChrome`) hinzu. Der B-524-Ladepfad selbst (`loadInitial`/
/// `loadMore`, `loadedCompletionCount`) bleibt UNVERÄNDERT — Task 4 (A–Z-Sprungleiste, unten)
/// verdrahtet einen ZUSÄTZLICHEN Pfad daneben (`jump(to:)`/`loadPrevious()`), der das bestehende,
/// ebenfalls unveränderte `fetchPage` WIEDERVERWENDET statt es zu duplizieren.
extension SeriesGroupGridScreen {
    // MARK: - Kopfzeile

    var tvHeader: some View {
        TVPosterGridChrome(
            context: "Serien",
            title: navigationTitleText,
            countText: tvCountText,
            reservesJumpRail: true,
            // B-578: eigener Knopf statt des `Menu` — Begründung in `TVSortCircleButton`.
            // B-640: Das Serien-Verzeichnis kennt gar kein Datum, der Hinweis gilt hier immer.
            sortMenu: {
                TVSortCircleButton(current: sort) {
                    sortRaw = $0.rawValue
                }
            }
        )
    }

    /// „<Zähler> Titel · <Sortierung>" — `nil` (ganze Zeile entfällt), wenn der Aufrufer keinen
    /// Gesamtzähler kennt (`channelCount`, s. Typ-Doku `SeriesGroupGridScreen`). String-
    /// Interpolation statt `Text` + `Text` (seit tvOS 26 deprecated).
    private var tvCountText: Text? {
        guard let channelCount else { return nil }
        return Text("\(String(CountedText.titles(channelCount))) · \(Text(Self.sortLabel(sort)))")
    }

    // MARK: - Karte

    @ViewBuilder
    func tvCard(for series: CachedSeriesSnapshot, size: CGSize, favorite: GridCardFavorite) -> some View {
        // B-972: **eine** Wertung für Abzeichen, Fokuszeile und Ansage.
        let rating = cardFaces[series.id]?.rating
        let metadataRequest = TVFocusPosterMetadataStore.Request.series(series)
        let metadata = focusPosterMetadataStore?.metadata(for: metadataRequest)
        TVFocusPosterCard(
            item: catalogItem(for: series), width: size.width, height: size.height,
            isFavorite: favorite.star,
            metaLine: tvMetaLine(seasonCount: metadata?.seasonCount, rating: rating),
            // B-726: gleichauf mit der Filmkarte auf derselben Plattform (Muster
            // `CatalogGroupGridScreen+TVLayout.tvCard`).
            showsNewBadge: HeroNewBadgeDecision.isNew(addedAt: series.newBadgeDate),
            // Wie die Filmkarte desselben Rasters.
            ratingText: rating
        ) {
            // Snapshot EINMALIG im Event-Handler bauen (nie in der Destination, Muster
            // `SeriesGroupGridScreen.card`).
            seriesTarget = SeriesDetailTarget(
                series: series, source: source.map { SourceSnapshot(copying: $0) }
            )
        }
        .contextMenu {
            favoriteToggleButton(for: series, favorite: favorite)
        }
        .task(id: cardFaces.loadIdentity(for: series, store: artworkStore)) {
            guard let artworkStore else { return }
            await cardFaces.load(series, store: artworkStore)
        }
        // B-902 PR 4a: wie `CatalogGroupGridScreen.tvCard`.
        .task(id: TVFocusMetadataTaskID(
            store: focusPosterMetadataStore.map(ObjectIdentifier.init),
            hasCardValue: artworkStore?.hasCardValue(seriesTitle: series.displayTitle) ?? false
        )) {
            guard let focusPosterMetadataStore else { return }
            await focusPosterMetadataStore.loadIfNeeded(metadataRequest)
        }
    }

    private func tvMetaLine(seasonCount: Int?, rating: String?) -> String? {
        var parts: [String] = []
        if let seasonCount {
            parts.append(CountedText.seasons(seasonCount))
        }
        if let rating {
            parts.append("★ \(rating)")
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    // MARK: - A–Z-Sprungleiste (Task 4, Struktur-Zwilling `CatalogGroupGridScreen+TVLayout.swift`)

    @ViewBuilder
    var tvJumpRailOverlay: some View {
        if sort == .nameAsc, !jumpWindow.letters.isEmpty {
            // Rail bekommt den `JumpVisibilityTracker` direkt und
            // berechnet `activeSymbol` selbst (s. `TVAlphabetJumpRail`-Doku, verhindert
            // Body-Mitreißen bei jedem Karten-Appear/Disappear).
            TVAlphabetJumpRail(letters: jumpWindow.letters, visibilityTracker: jumpVisibilityTracker) { letter in
                jump(to: letter)
            }
            // B-898 R7e: am rechten Außenrand (Rand 80), in der reservierten Spur der Karten.
            .padding(.trailing, GridMetrics(windowWidth: 1_920, isTV: true).margin)
        }
    }
}
