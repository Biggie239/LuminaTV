import SwiftUI
import IPTVModels
import IPTVSync
import IPTVDesignSystem

// B-533 ② Task 3 (T-007 type_body_length, Struktur-Zwilling zu
// `CatalogGroupGridScreen+CardActions.swift`): reine STRUKTURELLE Verschiebung der
// Karten-Hilfsfunktionen aus `SeriesGroupGridScreen.swift` — Logik/Verhalten unverändert. Gilt
// für iOS UND tvOS gleichermaßen (kein `#if os(...)`) — `SeriesGroupGridScreen+TVLayout.swift`
// (tvOS-only) ruft dieselben Member für die Fokus-Karte.
extension SeriesGroupGridScreen {
    /// Menüeintrag einer Karte: Text, Symbol **und** Aktion aus derselben Entscheidung (`GridCardFavorite.menu`, B-908 P6-8b).
    @ViewBuilder
    func favoriteToggleButton(for series: CachedSeriesSnapshot, favorite: GridCardFavorite) -> some View {
        Button(
            favorite.menu.removes ? "Aus Favoriten entfernen" : "Zu Favoriten hinzufügen",
            systemImage: favorite.menu.removes ? "star.slash" : "star"
        ) {
            toggleFavorite(series, menu: favorite.menu)
        }
    }

    /// Die Aktion des Menüeintrags. Titelweg (B-908 P6-8b): der Titel der Karte über `menuTap`, Absicht = gezeigter Zustand, Entscheidung von
    /// jetzt aus frischen Favoriten. Basisweg: dieselbe eigene Zeile wie heute, aber **gesetzt** auf das Beschriftete und nur im Besuch des Menüs (`baseTap`).
    func toggleFavorite(_ series: CachedSeriesSnapshot, menu: GridMenu) {
        let model = gridFavorites
        guard case .title(let shown) = menu else {
            guard case .base(let removes, let visit) = menu else { return }
            let hands = baseHands(series)
            model.launch { await model.baseTap(sourceID: sourceID, removes: removes, visit: visit, hands: hands) }
            return
        }
        let hands = model.menuHands(
            input: gridFavoritesInput, context: modelContext, parental: parentalControl, decide: { gridFreshMenu(series) }
        )
        model.launch { await model.menuTap(shown, hands: hands) }
    }

    /// Die Entscheidung der Karte von jetzt: Favoriten **frisch** aus dem Speicher (nur Zeilen mit Serienschlüssel, Gruppen-Fold wie
    /// `favoriteSeriesKeys`), der Lauf von jetzt, dieselbe Funktion wie der Menütext. `nil`, wenn die Karte nicht mehr im Raster steht,
    /// keine Verzeichnisidentität hat oder die Favoriten nicht lesbar sind.
    func gridFreshMenu(_ series: CachedSeriesSnapshot) -> GridMenu? {
        let input = gridFavoritesInput
        guard let ref = SeriesDirectoryRef(series), seriesRows.contains(where: { $0.seriesKey == series.seriesKey }),
              let rows = GridTitleFavoritesModel.freshFavorites(input, in: modelContext) else { return nil }
        let group = FavoriteRepository.foldedSeriesGroup(groupTitle)
        let own = rows.contains {
            $0.seriesKey == series.seriesKey && FavoriteRepository.foldedSeriesGroup($0.seriesGroupTitle) == group
        }
        let now = gridFavorites.run(input, favorites: rows, parental: parentalControl)
        return gridFavorites.resolver(now: now).favorite(.directory(ref), ownRow: own).menu
    }

    /// Schreiben ist selten (Nutzer-Interaktion) — frischer `FavoriteRepository` pro Aufruf
    /// (Muster `CatalogGroupGridScreen.toggleFavorite`).
    private func baseHands(_ series: CachedSeriesSnapshot) -> GridBaseHands {
        let container = modelContext.container
        let sourceID = sourceID
        let groupTitle = groupTitle
        let seriesKey = series.seriesKey
        let model = gridFavorites
        let lockBox = parentalControl.snapshotBox
        return GridBaseHands(
            visit: { model.visit }, token: model.visitToken,
            set: { favorite, accept in
                try await FavoriteRepository.make(modelContainer: container).setSeriesFavorite(
                    sourceID: sourceID, groupTitle: groupTitle, seriesKey: seriesKey, favorite: favorite,
                    lockBox: lockBox, accept: accept
                )
            }
        )
    }

    func catalogItem(for series: CachedSeriesSnapshot) -> CatalogItem {
        cardFaces.item(for: series, sourceName: sourceName)
    }

    /// Wie im Film-Raster (B-753): Das tote Bild wird gemeldet und auf dieser Karte ersetzt.
    func markPosterUnavailable(_ urlString: String, kind: PosterFailureKind, for series: CachedSeriesSnapshot) {
        guard let artworkStore else { return }
        cardFaces.posterFailed(urlString, kind: kind, for: series, store: artworkStore)
    }

    // MARK: - Titelweite Abzeichen (B-908 P6-8a-2)

    /// Was das Raster dem Lauf liefert; die Wecker (Schalter, Debug-Lese-Tor) stoßen nur das Neuzeichnen an. Die Ränder der geladenen
    /// Karten sind der wahre Katalog-Offset der ersten und der letzten Zeile (`jumpWindow.baseOffset`).
    var gridFavoritesInput: GridTitleFavoritesInput {
        _ = observedGroupingSwitch
        #if DEBUG
        _ = observedDebugGate
        #endif
        let offsets = seriesRows.isEmpty ? [] : [jumpWindow.baseOffset, jumpWindow.baseOffset + seriesRows.count - 1]
        return GridTitleFavoritesInput(
            sourceID: sourceID, kind: .series, directoryForm: true,
            loaded: GridLoadedSignature(epoch: loadEpoch, count: seriesRows.count, absoluteOffsets: offsets),
            cards: { GridCards(streams: [], directories: seriesRows.compactMap { SeriesDirectoryRef($0) }) },
            favorites: seriesFavorites
        )
    }

    /// Der Lauf von jetzt (Aufgabenschlüssel und Anzeige); `nil` ohne Betriebsart.
    var gridFavoritesKey: GridTitleFavoritesRun? {
        let input = gridFavoritesInput
        return gridFavorites.run(input, favorites: input.favorites, parental: parentalControl)
    }

    /// Prüfnaht (nur Debug, nur mit gesetztem Haken): die Abzeichen, der Menüzustand und die Menüaktionen dieses Rasteraufbaus.
    func notifyGridBadges(_ badges: GridBadgeResolver, favoriteKeys: Set<String>) {
        #if DEBUG
        guard let hooks = GridTitleFavoritesProbe.hooks[sourceID], hooks.shown != nil || hooks.menu != nil || hooks.taps != nil else { return }
        let cards = seriesRows.map { ($0, gridCardFavorite(badges, $0, favoriteKeys: favoriteKeys)) }
        hooks.built?(gridWidth)
        hooks.shown?(Dictionary(cards.map { ($0.0.seriesKey, $0.1.star) }, uniquingKeysWith: { first, _ in first }))
        hooks.menu?(Dictionary(cards.map { ($0.0.seriesKey, $0.1.menu.removes) }, uniquingKeysWith: { first, _ in first }))
        if let taps = hooks.taps {
            var actions: [String: GridMenuTap] = [:]
            for (series, favorite) in cards where actions[series.seriesKey] == nil {
                actions[series.seriesKey] = GridMenuTap(
                    isTitleWide: favorite.menu.isTitleWide, visit: favorite.menu.visit, action: { toggleFavorite(series, menu: favorite.menu) }
                )
            }
            taps(actions)
        }
        #endif
    }

    /// Die eine Entscheidung je Karte: Stern und eigene Zeile (Menü).
    func gridCardFavorite(_ badges: GridBadgeResolver, _ series: CachedSeriesSnapshot, favoriteKeys: Set<String>) -> GridCardFavorite {
        let own = favoriteKeys.contains(series.seriesKey)
        return SeriesDirectoryRef(series).map { badges.favorite(.directory($0), ownRow: own) }
            ?? GridCardFavorite(star: own, menu: .base(removes: own, visit: badges.visit))
    }
}
