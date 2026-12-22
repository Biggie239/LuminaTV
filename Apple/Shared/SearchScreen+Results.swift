import SwiftUI
import SwiftData
import IPTVModels
import IPTVSync
import IPTVDesignSystem

// Karten, Routing und Ergebnis-Darstellung des Suchen-Tabs — aus `SearchScreen.swift` ausgelagert
// (B-585), das mit den Serien-Verzeichnis-Treffern die SwiftLint-Grenzen für Dateilänge und
// Struct-Body gerissen hätte. Reine Verschiebung, kein Verhaltensunterschied; das Muster stammt
// von `HomeScreen+ContinueWatching.swift`.
//
// `SearchContent` und die hier gebrauchten Member sind deshalb (nur modul-intern) nicht mehr
// `private` — `private` bindet in Swift an die Datei, nicht an den Typ, eine `extension` in einer
// anderen Datei sähe sie sonst nicht (SE-0169, gleicher Hinweis wie in `HomeScreen.swift`).

/// B-585: Eine Karte trägt entweder einen Kanal (Film, Xtream-Serie) oder einen
/// Serien-Verzeichnis-Eintrag (M3U). Beide teilen sich die „Serien"-Reihe, damit die Darstellung
/// nicht davon abhängt, welche Quellenart gerade aktiv ist — der `enum` zwingt den Tap-Handler
/// außerdem, beide Fälle zu bedienen. Top-Level statt verschachtelt (SwiftLint `nesting`).
struct SearchResultCard: Identifiable {
    enum Target {
        case channel(CachedChannel)
        case series(CachedSeriesSnapshot)

        /// B-602: Das Datum, an dem das „NEU"-Abzeichen hängt. Kein zusätzlicher Zugriff: Der
        /// Datensatz steckt bereits im Treffer. Die Regel (Anbieterdatum, sonst eigener
        /// Erst-Sichtungs-Zeitpunkt, B-708) liegt am Modell.
        ///
        /// **Serien-Treffer tragen seit B-726 ein eigenes Datum** — Begründung wie bei
        /// `HomeCardTarget.newBadgeDate`, und derselbe Fund: Ohne diesen Zweig blieb die Kapsel in
        /// der Serien-Reihe der Suche aus, obwohl der Stempel im Schnappschuss lag.
        var newBadgeDate: Date? {
            switch self {
            case .channel(let channel): channel.newBadgeDate
            case .series(let series): series.newBadgeDate
            }
        }
    }

    let id: String
    let target: Target
    let item: CatalogItem
    /// Sortierschlüssel der gemeinsamen „Serien"-Reihe: Der Katalog
    /// liefert Kanal- und Verzeichnis-Treffer getrennt, gedeckelt sind sie aber gemeinsam. Ohne
    /// diesen Schlüssel stünden hier alle Kanal-Karten vor allen Verzeichnis-Karten statt in der
    /// Namensreihenfolge, die der Katalog bereits hergestellt hat.
    let sortTitle: String
    /// B-833: Favoriten-Markierung der Karte — aus den Mengen des Katalogs, nicht aus dem
    /// Snapshot-ID-Format nachgebaut.
    var isFavorite: Bool = false
}

extension SearchResultCard: CardFaceDescribing {
    var cardSubject: CardSubject {
        switch target {
        case .channel(let channel): .channel(channel, id: id)
        case .series(let series): .series(series, id: id)
        }
    }
}

/// **Ein aufgelöster Serien-Kanaltreffer samt dem Schlüssel, nach dem der Katalog ihn geordnet
/// hat** (B-724).
///
/// Der Lesepfad im Paket entscheidet, ob nach dem Kurztitel oder noch nach dem Rohnamen geordnet
/// wird; die Auflösung gegen den lokalen Cache verwandelt den Snapshot aber in eine Modellzeile
/// und verlöre den Schlüssel dabei. Aus der Spalte abzuleiten wäre eine Heuristik: `sortTitle` ist
/// zwar genau dann leer, wenn das Gate zu ist — aber nicht mehr, sobald `displayTitleVersion`
/// einmal erhöht wurde und die Zeilen noch die alte Fassung tragen.
struct ResolvedSeriesHit {
    let channel: CachedChannel
    let sortKey: String
    /// B-833: Ob der Katalog diesen Treffer als Favorit gemeldet hat.
    var isFavorite: Bool = false
}

extension SearchContent {
    // MARK: - Karten (Filme/Serien-Rails, Muster `HomeScreen.HomeCard`)

    func cardIdentity(_ channel: CachedChannel) -> String {
        "\(channel.sourceID?.uuidString ?? "-")|\(channel.kindRawValue)|\(channel.streamID)"
    }

    /// Die Kennung der Karte eines M3U-Verzeichnis-Treffers (eine Stelle für Karte und Listen-Tipp).
    func seriesDirectoryCardID(_ series: CachedSeriesSnapshot) -> String { "series-dir|\(series.id)" }

    func catalogItem(for channel: CachedChannel) -> CatalogItem {
        let sourceName = channel.sourceID.flatMap { sourceNamesByID[$0] } ?? ""
        return CatalogItemMapping.catalogItem(
            for: channel, sourceName: sourceName, posterURL: nil
        )
    }

    var movieCards: [SearchResultCard] {
        movieHits.map {
            SearchResultCard(
                id: cardIdentity($0), target: .channel($0), item: cardFaces.item(catalogItem(for: $0), id: cardIdentity($0)),
                sortTitle: $0.name, isFavorite: favoriteCardIDs.contains(cardIdentity($0))
            )
        }
    }

    /// Xtream-Serien (Kanal je Serie) und M3U-Verzeichnis-Serien in EINER Reihe. Bei genau einer
    /// aktiven Quelle (B-440) ist immer nur eine der beiden Listen gefüllt; die Reihe kommt
    /// trotzdem ohne diese Annahme aus.
    var seriesCards: [SearchResultCard] {
        let cards = seriesHits.map {
            SearchResultCard(
                id: cardIdentity($0.channel), target: .channel($0.channel),
                item: cardFaces.item(catalogItem(for: $0.channel), id: cardIdentity($0.channel)),
                // B-724: der Schlüssel des Katalogs, nicht der Rohname der Zeile.
                sortTitle: $0.sortKey, isFavorite: $0.isFavorite
            )
        } + seriesDirectoryHits.map {
            SearchResultCard(
                id: seriesDirectoryCardID($0), target: .series($0),
                item: cardFaces.item(catalogItem(for: $0), id: seriesDirectoryCardID($0)),
                sortTitle: $0.sortKey, isFavorite: favoriteDirectoryIDs.contains($0.id)
            )
        }
        // Der Katalog deckelt beide Ströme gemeinsam und hat sie bereits ausgewählt — die Reihe
        // stellt dieselbe Ordnung her, statt erst alle Kanäle und dann alle Serien zu zeigen.
        // DIESELBE Vergleichsregel wie im Katalog und in der Datenbank (natürliche Sortierung,
        // gemessen): Eine abweichende Regel hier würde eine andere Auswahl suggerieren als die,
        // die der Deckel tatsächlich getroffen hat.
        //
        // B-833: Favoriten stehen vorn (der Katalog hat sie garantiert ins Ergebnis genommen),
        // untereinander und im Rest gilt dieselbe Namensordnung.
        return cards.sorted { lhs, rhs in
            if lhs.isFavorite != rhs.isFavorite { return lhs.isFavorite }
            return lhs.sortTitle.localizedStandardCompare(rhs.sortTitle) == .orderedAscending
        }
    }

    /// Das Plakat trägt `cardFaces` nach (B-972).
    func catalogItem(for series: CachedSeriesSnapshot) -> CatalogItem {
        CatalogItemMapping.catalogItem(
            series: series,
            sourceName: series.sourceID.flatMap { sourceNamesByID[$0] } ?? "",
            posterURL: nil
        )
    }

    /// Hält die Plakate der Trefferkarten fest, bevor der Nachschlag beginnt, und füllt danach nur leere (B-972). Eine
    /// Karte, die auch die nächste Suche trifft, behält ihr Bild. Ein von neuen Treffern abgelöster Lauf hört auf.
    func loadCardArtwork(store: RailArtworkStore) async {
        let generation = hitsGeneration
        let cards = movieCards + seriesCards
        // Ohne Abbruchprüfung: Gezeigt wird diese Trefferliste, bis eine neue sie ersetzt. Bräche das Vormerken mit dem
        // nächsten Tastendruck ab und verwürfe dessen Suche ihr Ergebnis, blieben ihre Karten ohne Bild.
        await cardFaces.hold(cards, store: store) { generation == hitsGeneration }
        guard generation == hitsGeneration else { return }
        cardFaces.forget(allExcept: Set(cards.map(\.id)))
        for card in cards {
            let isCurrent = { generation == hitsGeneration && !Task.isCancelled && RestartingTaskRun.isCurrentRun }
            guard isCurrent() else { return }
            await cardFaces.load(card, store: store, isCurrent: isCurrent)
        }
    }

    func markPosterUnavailable(_ urlString: String, kind: PosterFailureKind, for card: SearchResultCard) {
        guard let artworkStore else { return }
        cardFaces.posterFailed(urlString, kind: kind, for: card, store: artworkStore)
    }

    // MARK: - Auswahl/Routing

    /// B-908 P6-2: Tipp auf eine Karte. In Betriebsart öffnet eine Film- oder Serien-Karte mit Detailweg über den
    /// Listen-Tipp (`GroupedEntryListTap`) die vorausgewählte Fassung des Titels; Karten mit Direktwiedergabe gehen
    /// wörtlich den heutigen Weg, ohne Leser. Betriebsart aus: der heutige Weg ohne jede zusätzliche Abfrage.
    func select(_ card: SearchResultCard) {
        guard TitleListMode.current.isGrouping, let plan = listPlan(for: card) else {
            selectPlain(card)
            return
        }
        GroupedEntryListTap.tap(
            cardID: card.id, candidates: plan.candidates, isGrouping: true, surface: listSurface(for: card, plan: plan)
        )
    }

    /// Der heutige Weg: das Ziel der angetippten Karte.
    func selectPlain(_ card: SearchResultCard) {
        switch card.target {
        case .channel(let channel): select(channel)
        case .series(let series): openSeriesDetail(series)
        }
    }

    func select(_ channel: CachedChannel) {
        routedCardSelection(
            channel: channel, source: sourceForChannel(channel),
            seriesTarget: $seriesTarget, movieTarget: $movieTarget, selectedChannel: $selectedChannel
        )
    }

    /// B-585: M3U-Serienkarte → Seriendetail (identisch zu `HomeScreen+Favorites.openSeriesDetail`).
    /// Ohne auflösbare Quelle passiert nichts — dieselbe stille Sackgasse wie bei einem verwaisten
    /// Favoriten; die Treffer verschwinden ohnehin, sobald die Quelle weg ist.
    func openSeriesDetail(_ series: CachedSeriesSnapshot) {
        guard let sourceID = series.sourceID, let source = sourcesByID[sourceID] else { return }
        m3uSeriesTarget = SeriesDetailTarget(
            series: series, source: SourceSnapshot(copying: source)
        )
    }

    // MARK: - Inhalt

    /// Drei Zustände: Query unter der Mindestlänge (Leerzustand — mit Verlauf, falls vorhanden),
    /// Query lang genug aber ohne Treffer, und der eigentliche Ergebnis-Bildschirm.
    @ViewBuilder
    var resultList: some View {
        let trimmedLength = queryText.trimmingCharacters(in: .whitespacesAndNewlines).count
        if trimmedLength < CatalogSearcher.minimumQueryLength {
            emptyState
        } else if !hitsArePermitted
                    || (liveHits.isEmpty && movieHits.isEmpty && seriesHits.isEmpty && seriesDirectoryHits.isEmpty) {
            // B-876: Treffer einer anderen Epoche (Wieder-Sperren, Import unter Sperre) erscheinen nie.
            ContentUnavailableView.search(text: queryText)
        } else {
            resultsContent
        }
    }

    @ViewBuilder
    var emptyState: some View {
        if recentSearches.isEmpty {
            ContentUnavailableView {
                Label("Suchen", systemImage: "magnifyingglass")
            } description: {
                Text("Mindestens 2 Zeichen eingeben.")
            }
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    // Ausgelagert nach `RecentSearchesView.swift` (SwiftLint `file_length`,
                    // 400-Zeilen-Schwelle) — reine Darstellung, Datenhaltung bleibt hier.
                    RecentSearchesSection(
                        terms: recentSearches,
                        metrics: layoutMetrics,
                        onSelect: selectRecentSearch, onRemove: removeRecentSearch
                    )
                    .padding(.bottom, layoutMetrics.bottomSpacing)
                }
            }
        }
    }

    /// Abstand der ersten Ergebnisreihe unter dem Suchfeld (B-898 R7d, Suche ohne sichtbaren Titel): derselbe Abstand
    /// wie über „Zuletzt gesucht“ (`sectionSpacing`, 16), aus der Skala. Auf Apple TV bleibt der bisherige Reihenabstand.
    var firstSectionTopSpacing: CGFloat? {
        #if os(tvOS)
        nil
        #else
        layoutMetrics.sectionSpacing
        #endif
    }

    var resultsContent: some View {
        // B-898 R2: Die Plakat-Reihen folgen dem Raster der Fensterbreite (n + ½ Karten, Plan 4.3),
        // einmal je Fensterbreite gerechnet. Die Breite kommt aus einer Messung am ScrollView (nicht
        // aus einem umschließenden `GeometryReader`, der die Suchleisten-Kopplung stören könnte);
        // vor der ersten Messung gilt die Breite eines Standardgeräts. Apple TV hat feste 1 920 pt.
        #if os(tvOS)
        let grid = GridMetrics(windowWidth: 1_920, isTV: true)
        #else
        let grid = GridMetrics(windowWidth: effectiveWindowWidth)
        #endif
        return ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                if !movieCards.isEmpty {
                    ContentRailStrip(
                        label: String(localized: "Filme"), entries: movieCards,
                        grid: grid,
                        topSpacing: firstSectionTopSpacing,
                        hidesCardTitle: true,
                        showsNewBadge: { HeroNewBadgeDecision.isNew(addedAt: $0.target.newBadgeDate) },
                        showsFavoriteBadge: { $0.isFavorite },
                        item: { $0.item },
                        onSelect: { select($0) },
                        onPosterUnavailable: { markPosterUnavailable($1, kind: $2, for: $0) }
                    )
                }
                if !seriesCards.isEmpty {
                    ContentRailStrip(
                        label: String(localized: "Serien"), entries: seriesCards,
                        grid: grid,
                        topSpacing: movieCards.isEmpty ? firstSectionTopSpacing : nil,
                        hidesCardTitle: true,
                        showsNewBadge: { HeroNewBadgeDecision.isNew(addedAt: $0.target.newBadgeDate) },
                        showsFavoriteBadge: { $0.isFavorite },
                        item: { $0.item },
                        onSelect: { select($0) },
                        onPosterUnavailable: { markPosterUnavailable($1, kind: $2, for: $0) }
                    )
                }
                if !liveHits.isEmpty {
                    liveSection
                }
            }
            .padding(.bottom, layoutMetrics.bottomSpacing)
        }
        // R8a-3: Rand 80 ab Fensterkante (Begründung am Modifier) — Live-Treffer, Filme- und Serien-Reihen auf einer Linie.
        .tvCanvasEdges()
    }

    var liveSection: some View {
        VStack(alignment: .leading, spacing: Spacing.s12) {
            Text("Live-TV")
                .font(TextRole.rowTitle.font)
                .foregroundStyle(DesignTokens.primaryText(for: colorScheme))
                .accessibilityAddTraits(.isHeader)
                .padding(.horizontal, layoutMetrics.horizontalInset)
            VStack(spacing: 0) {
                ForEach(liveHits) { channel in
                    SearchLiveRow(
                        channel: channel,
                        sourceName: channel.sourceID.flatMap { sourceNamesByID[$0] } ?? "",
                        metrics: layoutMetrics,
                        isFavorite: favoriteCardIDs.contains(cardIdentity(channel))
                    ) {
                        // Live ist immer Direct-Play (Design-Doc) — kein Routing über
                        // `ChannelRouting` nötig, das würde hier nichts entscheiden.
                        selectedChannel = channel
                    }
                }
            }
        }
        .padding(.top, layoutMetrics.sectionSpacing)
    }
}
