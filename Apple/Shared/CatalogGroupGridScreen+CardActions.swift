import SwiftUI
import IPTVModels
import IPTVSync
import IPTVDesignSystem

// B-533 ② Task 3 (T-007 file_length/type_body_length: `CatalogGroupGridScreen.swift` lag nahe am
// Limit, Task-Brief-Vorgabe): reine STRUKTURELLE Verschiebung der Karten-Hilfsfunktionen aus
// `CatalogGroupGridScreen.swift` — Logik/Verhalten sind BYTE-IDENTISCH zum bisherigen Code, nur
// der Dateiort ändert sich (Muster `SourceEditView`/`SourceEditView+Actions.swift`). Gilt für iOS
// UND tvOS gleichermaßen (kein `#if os(...)`) — `CatalogGroupGridScreen+TVLayout.swift` (tvOS-only)
// ruft dieselben Member für die Fokus-Karte.
extension CatalogGroupGridScreen {
    /// Menüeintrag einer Karte: Text, Symbol **und** Aktion aus derselben Entscheidung (`GridCardFavorite.menu`, B-908 P6-8b).
    @ViewBuilder
    func favoriteToggleButton(for channel: CachedChannelSnapshot, favorite: GridCardFavorite) -> some View {
        Button(
            favorite.menu.removes ? "Aus Favoriten entfernen" : "Zu Favoriten hinzufügen",
            systemImage: favorite.menu.removes ? "star.slash" : "star"
        ) {
            toggleFavorite(channel, menu: favorite.menu)
        }
    }

    /// Die Aktion des Menüeintrags. Titelweg (B-908 P6-8b): der Titel der Karte über `menuTap`, Absicht = gezeigter Zustand, Entscheidung von
    /// jetzt aus frischen Favoriten. Basisweg: dieselbe eigene Zeile wie heute, aber **gesetzt** auf das Beschriftete und nur im Besuch des Menüs (`baseTap`).
    func toggleFavorite(_ channel: CachedChannelSnapshot, menu: GridMenu) {
        let model = gridFavorites
        guard case .title(let shown) = menu else {
            guard case .base(let removes, let visit) = menu else { return }
            let hands = baseHands(channel)
            model.launch { await model.baseTap(sourceID: sourceID, removes: removes, visit: visit, hands: hands) }
            return
        }
        let hands = model.menuHands(
            input: gridFavoritesInput, context: modelContext, parental: parentalControl, decide: { gridFreshMenu(channel) }
        )
        model.launch { await model.menuTap(shown, hands: hands) }
    }

    /// Die Entscheidung der Karte von jetzt: Favoriten **frisch** aus dem Speicher, der Lauf von jetzt, dieselbe Funktion wie der Menütext.
    /// `nil`, wenn die Karte nicht mehr im Raster steht oder die Favoriten nicht lesbar sind.
    func gridFreshMenu(_ channel: CachedChannelSnapshot) -> GridMenu? {
        let input = gridFavoritesInput
        guard channels.contains(where: { $0.streamID == channel.streamID }),
              let rows = GridTitleFavoritesModel.freshFavorites(input, in: modelContext) else { return nil }
        let own = rows.contains { $0.channelStreamID == channel.streamID }
        let now = gridFavorites.run(input, favorites: rows, parental: parentalControl)
        return gridFavorites.resolver(now: now).favorite(.stream(channel.streamID), ownRow: own).menu
    }

    /// Schreiben ist selten (Nutzer-Interaktion, kein Hot Path) — frischer `FavoriteRepository`
    /// pro Aufruf (Muster `ChannelGroupScreen.toggleFavorite`). B-440: kein `profileID` mehr —
    /// das Profil-Konzept wird abgelöst (`FavoriteRepository.toggle` hat einen `nil`-Default).
    private func baseHands(_ channel: CachedChannelSnapshot) -> GridBaseHands {
        let container = modelContext.container
        let streamID = channel.streamID
        let channelKind = channel.kind
        let sourceID = sourceID
        let model = gridFavorites
        let lockBox = parentalControl.snapshotBox
        return GridBaseHands(
            visit: { model.visit }, token: model.visitToken,
            set: { favorite, accept in
                try await FavoriteRepository.make(modelContainer: container).setFavorite(
                    channelStreamID: streamID, sourceID: sourceID, kind: channelKind, favorite: favorite,
                    lockBox: lockBox, accept: accept
                )
            }
        )
    }

    func catalogItem(for channel: CachedChannelSnapshot) -> CatalogItem {
        cardFaces.item(for: channel, sourceName: sourceName)
    }

    /// Meldet ein endgueltig gescheitertes Kartenbild an den geteilten Artwork-Speicher (B-753).
    /// Die Fehlerart wandert unveraendert mit — wie lange die Meldung nachwirkt, entscheidet der
    /// Speicher, nicht der Bildschirm.
    func markPosterUnavailable(_ urlString: String, kind: PosterFailureKind, for channel: CachedChannelSnapshot) {
        guard let artworkStore else { return }
        cardFaces.posterFailed(urlString, kind: kind, for: channel, store: artworkStore)
    }

    func select(_ channel: CachedChannelSnapshot) {
        routedCardSelection(
            snapshot: channel, source: source,
            seriesTarget: $seriesTarget, movieTarget: $movieTarget, selectedChannel: $selectedChannel
        )
    }

    // MARK: - Titelweite Abzeichen (B-908 P6-8a-2)

    /// Was das Raster dem Lauf liefert; die Wecker (Schalter, Debug-Lese-Tor) stoßen nur das Neuzeichnen an. Die Karten tragen ihre
    /// gespeicherte Kennung (Anker-Regel K1).
    var gridFavoritesInput: GridTitleFavoritesInput {
        _ = observedGroupingSwitch
        #if DEBUG
        _ = observedDebugGate
        #endif
        return GridTitleFavoritesInput(
            sourceID: sourceID, kind: kind, directoryForm: false,
            loaded: GridLoadedSignature(epoch: loadEpoch, count: channels.count, absoluteOffsets: absoluteOffsets),
            cards: {
                GridCards(streams: channels.map { TitleListAnchors.Row(streamID: $0.streamID, storedTitleKey: $0.titleKey) }, directories: [])
            },
            favorites: favorites
        )
    }

    /// Der Lauf von jetzt (Aufgabenschlüssel und Anzeige); `nil` ohne Betriebsart.
    var gridFavoritesKey: GridTitleFavoritesRun? {
        let input = gridFavoritesInput
        return gridFavorites.run(input, favorites: input.favorites, parental: parentalControl)
    }

    /// Prüfnaht (nur Debug, nur mit gesetztem Haken): die Abzeichen, der Menüzustand und die Menüaktionen dieses Rasteraufbaus.
    func notifyGridBadges(_ badges: GridBadgeResolver, favoriteIDs: Set<String>) {
        #if DEBUG
        guard let hooks = GridTitleFavoritesProbe.hooks[sourceID], hooks.shown != nil || hooks.menu != nil || hooks.taps != nil else { return }
        let cards = channels.map { ($0, gridCardFavorite(badges, $0, favoriteIDs: favoriteIDs)) }
        hooks.built?(gridWidth)
        hooks.shown?(Dictionary(cards.map { ($0.0.streamID, $0.1.star) }, uniquingKeysWith: { first, _ in first }))
        hooks.menu?(Dictionary(cards.map { ($0.0.streamID, $0.1.menu.removes) }, uniquingKeysWith: { first, _ in first }))
        if let taps = hooks.taps {
            var actions: [String: GridMenuTap] = [:]
            for (channel, favorite) in cards where actions[channel.streamID] == nil {
                actions[channel.streamID] = GridMenuTap(
                    isTitleWide: favorite.menu.isTitleWide, visit: favorite.menu.visit, action: { toggleFavorite(channel, menu: favorite.menu) }
                )
            }
            taps(actions)
        }
        #endif
    }

    /// Die eine Entscheidung je Karte: Stern und eigene Zeile (Menü).
    func gridCardFavorite(_ badges: GridBadgeResolver, _ channel: CachedChannelSnapshot, favoriteIDs: Set<String>) -> GridCardFavorite {
        badges.favorite(.stream(channel.streamID), ownRow: favoriteIDs.contains(channel.streamID))
    }
}
