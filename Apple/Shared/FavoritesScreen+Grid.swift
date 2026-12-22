import SwiftUI
import SwiftData
import IPTVModels
import IPTVSync
import IPTVDesignSystem

// Poster-Grid des Favoriten-Einstiegs (Filme/Serien) — aus `FavoritesScreen.swift` ausgelagert
// (B-463, 250-Zeilen-Grenze; Muster `M3USeriesDetailScreen+Episodes`): kanal-basierte Favoriten
// (Xtream-Serien, Filme) und M3U-Serienfavoriten in EINEM Strom.
extension FavoritesContent {
    /// B-463: Die Reihenfolge „zuletzt favorisiert zuerst" liefert der ohnehin sortierte
    /// `favorites`-Query; die Zuordnung läuft über die bereits aufgelösten Snapshots.
    enum FavoriteGridEntry: Identifiable {
        case channel(CachedChannelSnapshot)
        case series(CachedSeriesSnapshot)

        var id: String {
            switch self {
            case .channel(let channel): "c|\(channel.id)"
            case .series(let series): "s|\(series.id)"
            }
        }
    }

    /// Serien-Identität als `Hashable`-Struct statt Trenner-String:
    /// Playlist-Gruppennamen können `|` enthalten — ein zusammengesetzter String könnte
    /// „a|b"+„c" mit „a"+„b|c" verschmelzen. Leergruppen-Fold wie überall (nil-Bucket).
    private struct SeriesIdentity: Hashable {
        let groupTitle: String?
        let seriesKey: String

        init(groupTitle: String?, seriesKey: String) {
            self.groupTitle = FavoriteRepository.foldedSeriesGroup(groupTitle)
            self.seriesKey = seriesKey
        }
    }

    /// Die Kennungen der gezeigten Karten (der Listen-Tipp prüft, ob seine Karte noch dasteht).
    var cardIDs: [String] { gridEntries.map(\.id) }

    /// Die Karten, deren Plakate festgehalten werden (B-972); die Live-Liste hat keine.
    var heldEntries: [FavoriteGridEntry] { kind == .live || !isDataPermitted ? [] : gridEntries }

    /// B-908 P6-3b: In Betriebsart zeigt die Liste die Einträge der Lesung (ein Eintrag je Titel, Vertreter ist die Karte);
    /// sonst wörtlich der heutige Weg über die Favoriten-Zeilen.
    var gridEntries: [FavoriteGridEntry] {
        if let entries = titleList.entries { return titleGridEntries(entries) }
        return baseGridEntries
    }

    /// Die Karten der Einträge: Der Vertreter ist ein Stream-Anker (Kanal) oder eine Verzeichniszeile (M3U-Serie).
    private func titleGridEntries(_ entries: [TitleFavoriteListing.Entry]) -> [FavoriteGridEntry] {
        titleCards(entries).map(\.card)
    }

    /// Die Karten der Einträge samt dem Eintrag, den sie vertreten (das Entfernen braucht ihn).
    func titleCards(_ entries: [TitleFavoriteListing.Entry]? = nil) -> [(card: FavoriteGridEntry, entry: TitleFavoriteListing.Entry)] {
        let entries = entries ?? titleList.entries ?? []
        let channelsByID = Dictionary(
            channels.map { ($0.streamID, $0) }, uniquingKeysWith: { first, _ in first }
        )
        let seriesByIdentity = Dictionary(
            favoriteSeries.map { (SeriesIdentity(groupTitle: $0.groupTitle, seriesKey: $0.seriesKey), $0) },
            uniquingKeysWith: { first, _ in first }
        )
        return entries.compactMap { entry in
            let card: FavoriteGridEntry? = switch entry.representative {
            case .stream(let streamID):
                channelsByID[streamID].map { .channel($0) }
            case .series(let seriesKey, let groupTitle):
                seriesByIdentity[SeriesIdentity(groupTitle: groupTitle, seriesKey: seriesKey)].map { .series($0) }
            }
            return card.map { ($0, entry) }
        }
    }

    private var baseGridEntries: [FavoriteGridEntry] {
        let channelsByID = Dictionary(
            channels.map { ($0.streamID, $0) }, uniquingKeysWith: { first, _ in first }
        )
        let seriesByIdentity = Dictionary(
            favoriteSeries.map { (SeriesIdentity(groupTitle: $0.groupTitle, seriesKey: $0.seriesKey), $0) },
            uniquingKeysWith: { first, _ in first }
        )
        var seenChannels = Set<String>()
        var seenSeries = Set<SeriesIdentity>()
        var entries: [FavoriteGridEntry] = []
        for favorite in favorites {
            if let seriesKey = favorite.seriesKey {
                let identity = SeriesIdentity(groupTitle: favorite.seriesGroupTitle, seriesKey: seriesKey)
                guard seenSeries.insert(identity).inserted,
                      let series = seriesByIdentity[identity] else { continue }
                entries.append(.series(series))
            } else {
                guard seenChannels.insert(favorite.channelStreamID).inserted,
                      let channel = channelsByID[favorite.channelStreamID] else { continue }
                entries.append(.channel(channel))
            }
        }
        return entries
    }

    #if os(tvOS)
    /// **tvOS: dasselbe Raster wie die Kategorien** (Gerätebeobachtung 2026-10-09). Bis dahin
    /// stand hier die iOS-Kachel in fünf Spalten unter dem System-Titel — der einzige
    /// Poster-Bildschirm der Apple TV, der nicht `TVFocusPosterCard` und `TVPosterGridChrome`
    /// nutzte. Spaltenzahl, Abstände und Kartenmaß kommen aus `CatalogGroupGridScreen`, statt
    /// sie zu duplizieren (Muster B-588).
    var grid: some View {
        GeometryReader { proxy in
            let size = CatalogGroupGridScreen.cardSize(for: proxy.size.width)
            ScrollView {
                tvHeader
                let entries = gridEntries
                let columns = CatalogGroupGridScreen.gridColumnsCount
                let rowCount = (entries.count + columns - 1) / columns
                let spacing = CatalogGroupGridScreen.gridSpacing
                // B-959: LazyVGrid verwirft den Fokuswechsel beim Nachrücken der Poster.
                // Zeilen bleiben lazy, innerhalb der Zeile sind die Nachbarn gemeinsam im Fokusbaum.
                TVRemovalFocus(ids: entries.map(\.id)) { focused, willRemove in
                    LazyVStack(alignment: .leading, spacing: spacing) {
                        ForEach(0..<rowCount, id: \.self) { row in
                            HStack(spacing: spacing) {
                                ForEach(entries.dropFirst(row * columns).prefix(columns)) { entry in
                                    tvPoster(entry, size: size, willRemove: willRemove)
                                        .focused(focused, equals: entry.id)
                                }
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .id(activeSourceID)
                .focusSection()
                .padding(.horizontal, CatalogGroupGridScreen.gridEdgePadding)
                .padding(.top, Spacing.s12)
                .padding(.bottom, Spacing.s24)
            }
        }
    }

    private func tvPoster(_ entry: FavoriteGridEntry, size: CGSize, willRemove: @escaping (String) -> (@MainActor () -> Void)) -> some View {
        Group {
            switch entry {
            case .channel(let channel): card(for: channel, size: size)
            case .series(let series): seriesCard(for: series, size: size)
            }
        }
        .contextMenu {
            Button("Aus Favoriten entfernen", systemImage: "star.slash") {
                let failed = willRemove(entry.id)
                if titleList.held != nil {
                    removeCard(entry, onFailure: failed)
                } else {
                    switch entry {
                    case .channel(let channel): remove(channel, onFailure: failed)
                    case .series(let series): removeSeries(series, onFailure: failed)
                    }
                }
            }
        }
    }

    /// Kopfzeile wie in den Kategorie-Rastern, ohne Sortier-Knopf: Favoriten haben genau eine
    /// Reihenfolge („zuletzt favorisiert zuerst").
    var tvHeader: some View {
        TVPosterGridChrome(
            context: kind == .series ? "Serien" : "Filme",
            title: String(localized: "Favoriten"),
            countText: nil,
            sortMenu: { EmptyView() }
        )
    }

    @ViewBuilder
    private func card(for channel: CachedChannelSnapshot, size: CGSize) -> some View {
        TVFocusPosterCard(
            item: catalogItem(for: channel), width: size.width, height: size.height,
            isFavorite: true, metaLine: nil,
            showsNewBadge: HeroNewBadgeDecision.isNew(addedAt: channel.newBadgeDate),
            ratingText: cardFaces[FavoriteGridEntry.channel(channel).id]?.rating,
            onSelect: { selectCard(channel) },
            onPosterUnavailable: { markPosterUnavailable($0, kind: $1, for: .channel(channel)) }
        )
        .task(id: cardFaces.loadIdentity(for: FavoriteGridEntry.channel(channel), store: artworkStore)) {
            await loadArtwork(for: .channel(channel))
        }
    }

    @ViewBuilder
    private func seriesCard(for series: CachedSeriesSnapshot, size: CGSize) -> some View {
        TVFocusPosterCard(
            item: seriesCatalogItem(for: series), width: size.width, height: size.height,
            isFavorite: true, metaLine: nil,
            showsNewBadge: HeroNewBadgeDecision.isNew(addedAt: series.newBadgeDate),
            // Wie die Filmkarte desselben Rasters.
            ratingText: cardFaces[FavoriteGridEntry.series(series).id]?.rating,
            onSelect: { selectCard(series) },
            onPosterUnavailable: { markPosterUnavailable($0, kind: $1, for: .series(series)) }
        )
        .task(id: cardFaces.loadIdentity(for: FavoriteGridEntry.series(series), store: artworkStore)) {
            await loadArtwork(for: .series(series))
        }
    }
    #else
    var grid: some View {
        // B-898 R2: Poster-Raster am Raster der Fensterbreite (Rand 20/32, Abstand 12/16, Plan 4.2) —
        // dieselbe Rechnung wie die Kategorie-Raster, einmal je Fensterbreite.
        GeometryReader { proxy in
            let layout = CatalogGroupGridScreen.gridLayout(for: proxy.size.width)
            let size = CatalogGroupGridScreen.cardSize(for: proxy.size.width)
            ScrollView {
                VStack(spacing: 0) {
                    // B-898 R7d: Titel als erste Zeile des scrollenden Inhalts, auf der Randlinie des Rasters.
                    LeinwandPageTitle(Text("Favoriten"), metrics: PageTitleMetrics(windowWidth: proxy.size.width))
                    LazyVGrid(columns: layout.gridItems, spacing: layout.spacing) {
                        ForEach(gridEntries) { entry in
                            switch entry {
                            case .channel(let channel):
                                card(for: channel, size: size)
                            case .series(let series):
                                seriesCard(for: series, size: size)
                            }
                        }
                    }
                    .padding(.horizontal, layout.edgePadding)
                    // Den Abstand zum Raster trägt der Unterabstand der Titelzeile.
                    .padding(.bottom, Spacing.s24)
                }
            }
        }
    }

    @ViewBuilder
    private func card(for channel: CachedChannelSnapshot, size: CGSize) -> some View {
        ContentPosterCard(
            item: catalogItem(for: channel), width: size.width, height: size.height, showMeta: true,
            showsNewBadge: HeroNewBadgeDecision.isNew(addedAt: channel.newBadgeDate),
            onSelect: {
                selectCard(channel)
            },
            onPosterUnavailable: { markPosterUnavailable($0, kind: $1, for: .channel(channel)) }
        )
        .contextMenu {
            if titleList.held == nil { removeButton(for: channel) } else { removeTitleButton(.channel(channel)) }
        }
        // On-Demand-Artwork pro sichtbarer Karte (Muster `CatalogGroupGridScreen.card`).
        .task(id: cardFaces.loadIdentity(for: FavoriteGridEntry.channel(channel), store: artworkStore)) {
            await loadArtwork(for: .channel(channel))
        }
    }
    #endif

    private func catalogItem(for channel: CachedChannelSnapshot) -> CatalogItem {
        cardFaces.item(
            CatalogItemMapping.catalogItem(
                for: channel, sourceName: source(for: channel.sourceID)?.displayName ?? "", posterURL: nil
            ).withShortTitle(from: channel.name),
            id: FavoriteGridEntry.channel(channel).id
        )
    }

    private func loadArtwork(for entry: FavoriteGridEntry) async {
        guard let artworkStore else { return }
        await cardFaces.load(entry, store: artworkStore)
    }

    private func markPosterUnavailable(_ urlString: String, kind: PosterFailureKind, for entry: FavoriteGridEntry) {
        guard let artworkStore else { return }
        cardFaces.posterFailed(urlString, kind: kind, for: entry, store: artworkStore)
    }

    #if !os(tvOS)
    /// B-463: M3U-Serienkarte — Tap öffnet das Seriendetail (kein Direct-Play), Kontextmenü
    /// entfernt über die Serien-Identität.
    @ViewBuilder
    private func seriesCard(for series: CachedSeriesSnapshot, size: CGSize) -> some View {
        ContentPosterCard(
            item: seriesCatalogItem(for: series), width: size.width, height: size.height, showMeta: true,
            // B-726: gleichauf mit der Filmkarte darüber, die ihr Abzeichen seit B-602 trägt.
            showsNewBadge: HeroNewBadgeDecision.isNew(addedAt: series.newBadgeDate),
            onSelect: {
                selectCard(series)
            },
            onPosterUnavailable: { markPosterUnavailable($0, kind: $1, for: .series(series)) }
        )
        .contextMenu {
            if titleList.held == nil {
                Button("Aus Favoriten entfernen", systemImage: "star.slash") {
                    removeSeries(series)
                }
            } else {
                removeTitleButton(.series(series))
            }
        }
        .task(id: cardFaces.loadIdentity(for: FavoriteGridEntry.series(series), store: artworkStore)) {
            await loadArtwork(for: .series(series))
        }
    }
    #endif

    private func seriesCatalogItem(for series: CachedSeriesSnapshot) -> CatalogItem {
        cardFaces.item(
            CatalogItemMapping.catalogItem(
                series: series, sourceName: source(for: series.sourceID)?.displayName ?? "", posterURL: nil
            ).withShortTitle(from: series.displayTitle),
            id: FavoriteGridEntry.series(series).id
        )
    }

    private func removeSeries(_ series: CachedSeriesSnapshot, onFailure: (@MainActor () -> Void)? = nil) {
        guard let sourceID = series.sourceID else { onFailure?(); return }
        let container = modelContext.container
        let groupTitle = series.groupTitle
        let seriesKey = series.seriesKey
        let lockBox = parentalControl.snapshotBox
        Task {
            do {
                let isFavorite = try await FavoriteRepository.make(modelContainer: container).toggleSeries(
                    sourceID: sourceID, groupTitle: groupTitle, seriesKey: seriesKey, lockBox: lockBox
                )
                if isFavorite { onFailure?() }
            } catch {
                onFailure?()
                logQuietFailure(error, "FavoritesScreen+Grid.removeSeries")
            }
        }
    }
}

extension FavoritesContent.FavoriteGridEntry: CardFaceDescribing {
    var cardSubject: CardSubject {
        switch self {
        case .channel(let channel): .channel(channel, id: id)
        case .series(let series): .series(series, id: id)
        }
    }
}
