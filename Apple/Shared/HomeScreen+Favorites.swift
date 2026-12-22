import SwiftUI
import SwiftData
import IPTVModels
import IPTVSync
import IPTVDesignSystem

// Favoriten des Start-Tabs (quellenübergreifender Join + Karten) — aus
// `HomeScreen+ContinueWatching.swift` ausgelagert (B-463, 400-Zeilen-Grenze): kanal-basierte
// Favoriten (Live/Film/Xtream-Serie) und M3U-Serienfavoriten in EINER Reihe.
extension HomeContent {
    /// Anzeige-Deckel der Favoriten-REIHE auf dem Start-Tab (B-472 Phase 2, User-Entscheid) —
    /// analog `continueWatchingLimit`. Greift bewusst NUR beim Rail-Aufbau (`homeRails`), NICHT
    /// in `favoriteEntries` selbst: die antippbare „Favoriten"-Übersicht
    /// (`HomeOverviewTarget.favorites`) zeigt weiterhin ALLE Favoriten — der Deckel begrenzt nur
    /// die horizontale Start-Reihe und die daran hängende Poster-Ladelast.
    static let favoritesRailLimit = 40

    /// B-463: Ein Favoriten-Eintrag der Start-Reihe — kanal-basiert (Live/Film/Xtream-Serie)
    /// ODER M3U-Serienfavorit (übers `CachedSeries`-Verzeichnis aufgelöst).
    enum HomeFavoriteEntry {
        case channel(CachedChannel)
        case series(CachedSeriesSnapshot)
    }

    /// Alle sichtbaren, aufgelösten Favoriten (UNGEDECKELT) — Wahrheitsliste für die „alle
    /// anzeigen"-Übersicht. Die Start-Reihe rendert davon nur `favoritesRailLimit` (siehe
    /// `homeRails`).
    var favoriteEntries: [HomeFavoriteEntry] {
        favoriteEntries(locks: currentLockEpoch.snapshot)
    }

    /// Die Plätze des Pass 1 samt der Zeile je Platz (gleicher Index) — die Faltung braucht ihr Datum und ihre Kennung.
    private struct FavoriteSlots {
        let slots: [FavoriteSlot]
        let channelKeys: [ChannelLookupKey]
        let rows: [FavoriteChannel]
    }

    /// Ein vorläufiger Favoriten-Eintrag vor der Auflösung gegen den Katalog.
    private enum FavoriteSlot {
        case channel(ChannelLookupKey)
        case series(CachedSeriesSnapshot)
        case lockedSeries(sourceID: UUID, key: CachedSeriesLookup.Key)
    }

    /// B-876 PR 7b: **mit Sperr-Urteil.** Kanal-Favoriten laufen durch den Nachschlag mit `locks`
    /// (Urteil in der Klammer der Zeilen); M3U-Serienfavoriten unter greifender Sperre gebündelt über
    /// `CachedSeriesLookup` (eine Klammer je Quelle). Ohne greifende Sperre exakt der bisherige Weg.
    ///
    /// **B-908 P6-3c:** Mit `mode` (Betriebsart der Titel-Listen, einmal je Reihenbau gelesen) faltet `HomeFavoriteTitles`
    /// die Fassungen desselben Titels **synchron nach dem Join** zu einer Karte. Ohne `mode` wörtlich der heutige Weg.
    func favoriteEntries(locks: ContentLockSnapshot, mode: TitleListMode? = nil) -> [HomeFavoriteEntry] {
        favoriteFold(locks: locks, mode: mode, gone: .none).entries
    }

    /// Die Faltung samt der Karten „nur entfernt“. `gone` sind die übernommenen Gruppenlesungen (`readFavoriteGone`): Eine Gruppe mit
    /// Lesung folgt der Ordnung der Lesung, alle anderen der Faltung von P6-3c (kein Abruf bei `.none`).
    func favoriteFold(locks: ContentLockSnapshot, mode: TitleListMode?, gone: HomeFavoriteGone) -> HomeFavoriteTitles.Folded {
        // Zwei Pässe wie `continueWatchingEntries` (B-472): erst sichtbar + dedupliziert
        // sammeln, dann EIN gebündelter Kanal-Join statt einer Punktabfrage pro Favorit.
        let found = favoriteSlots(locks: locks)
        let (slots, channelKeys, rows) = (found.slots, found.channelKeys, found.rows)
        let channels = channelIndex(keys: channelKeys, locks: locks)
        let lockedSeries = lockedSeriesSnapshots(in: slots.compactMap { slot -> (UUID, CachedSeriesLookup.Key)? in
            if case .lockedSeries(let sourceID, let key) = slot { return (sourceID, key) }
            return nil
        }, locks: locks)
        let joined = zip(slots, rows).compactMap { slot, row -> (HomeFavoriteEntry, FavoriteChannel)? in
            switch slot {
            case .channel(let key): channels[key].map { (HomeFavoriteEntry.channel($0), row) }
            case .series(let series): (.series(series), row)
            case .lockedSeries(let sourceID, let key): lockedSeries[sourceID]?[key].map { (HomeFavoriteEntry.series($0), row) }
            }
        }
        guard let mode else { return HomeFavoriteTitles.Folded(entries: joined.map(\.0)) }
        return HomeFavoriteTitles.folded(
            joined.map { entry, row in
                HomeFavoriteTitles.Candidate(
                    entry: entry, favoriteID: row.id, addedAt: row.addedAt, storedTitleKey: row.titleKey,
                    isDirectoryForm: !(row.seriesKey ?? "").isEmpty && row.channelStreamID.isEmpty
                )
            },
            mode: mode, hands: favoriteTitleHands(locks: locks, mode: mode), gone: gone.readings
        )
    }

    /// Die Hände der Faltung: die Ankerfunktionen auf dem Kontext der Ansicht, jeder Aufruf an die Prüfnaht gemeldet.
    private func favoriteTitleHands(locks: ContentLockSnapshot, mode: TitleListMode) -> HomeFavoriteTitles.Hands {
        var hands = HomeFavoriteTitles.Hands.live(in: modelContext, locks: locks, mode: mode) { notifyProbeAnchorCall(isChannels: $0) }
        hands.cards = { keys in channelIndex(keys: keys, locks: locks) }
        return hands
    }

    /// Pass 1: sichtbare Favoriten in Reihenfolge, dedupliziert. M3U-Serienfavoriten (B-463)
    /// lösen ohne greifende Sperre direkt als Punkt-Lookup auf — Favoriten sind
    /// Nutzer-Auswahl, die Menge bleibt klein.
    private func favoriteSlots(locks: ContentLockSnapshot) -> FavoriteSlots {
        // Struct statt Trenner-String: Gruppennamen können `|`
        // enthalten — zusammengesetzte Strings könnten unterschiedliche Identitäten verschmelzen.
        struct SeriesIdentity: Hashable {
            let sourceID: UUID
            let groupTitle: String?
            let seriesKey: String
        }
        var seenChannels = Set<ChannelLookupKey>()
        var seenSeries = Set<SeriesIdentity>()
        var slots: [FavoriteSlot] = []
        var channelKeys: [ChannelLookupKey] = []
        // Die Zeile je Platz (gleicher Index wie `slots`): Die Faltung braucht ihr Datum und ihre gespeicherte Kennung.
        var rows: [FavoriteChannel] = []
        for favorite in favorites {
            guard let sourceID = favorite.sourceID, visibleSourceIDs.contains(sourceID) else { continue }
            if let seriesKey = favorite.seriesKey {
                let group = FavoriteRepository.foldedSeriesGroup(favorite.seriesGroupTitle)
                guard seenSeries.insert(
                    SeriesIdentity(sourceID: sourceID, groupTitle: group, seriesKey: seriesKey)
                ).inserted else { continue }
                if locks.isEnforcing {
                    slots.append(.lockedSeries(
                        sourceID: sourceID, key: CachedSeriesLookup.Key(seriesKey: seriesKey, groupTitle: group)
                    ))
                    rows.append(favorite)
                } else if let series = fetchSeriesSnapshot(
                    sourceID: sourceID, seriesKey: seriesKey, groupTitle: group
                ) {
                    slots.append(.series(series))
                    rows.append(favorite)
                }
            } else {
                let key = ChannelLookupKey(
                    streamID: favorite.channelStreamID, sourceID: sourceID,
                    kindRawValue: favorite.kindRawValue
                )
                guard seenChannels.insert(key).inserted else { continue }
                slots.append(.channel(key))
                rows.append(favorite)
                channelKeys.append(key)
            }
        }
        return FavoriteSlots(slots: slots, channelKeys: channelKeys, rows: rows)
    }

    /// Die erlaubten M3U-Serien unter greifender Sperre, je Quelle in **einer** Klammer. Ein Lesefehler
    /// lässt die Quelle aus (fail-closed).
    func lockedSeriesSnapshots(
        in identities: [(UUID, CachedSeriesLookup.Key)], locks: ContentLockSnapshot
    ) -> [UUID: [CachedSeriesLookup.Key: CachedSeriesSnapshot]] {
        var keysBySource: [UUID: [CachedSeriesLookup.Key]] = [:]
        for (sourceID, key) in identities { keysBySource[sourceID, default: []].append(key) }
        var result: [UUID: [CachedSeriesLookup.Key: CachedSeriesSnapshot]] = [:]
        for (sourceID, keys) in keysBySource {
            result[sourceID] = (try? CachedSeriesLookup.snapshots(
                in: modelContext, sourceID: sourceID, keys: keys, locks: locks
            )) ?? [:]
        }
        return result
    }

    /// **B-908 P6-3c:** In Betriebsart kommen die Einträge **gefaltet aus dem Reihenbau** (`railData.favoriteOverview`), nicht
    /// aus einer Faltung im `body`: Diese Eigenschaft läuft bei jeder Auswertung der Übersicht, und ein Blocklauf je
    /// Auswertung kostete jedes Mal Ankerabrufe. Der gespeicherte Stand gilt **nur bei gleicher Erfassung** (synchron frisch
    /// gelesen: Betriebsart, Zähler, Favoriten, Ausblendung, Quelle); sonst, ohne Betriebsart und vor dem ersten Aufbau
    /// gilt wörtlich der heutige Weg.
    var favoriteOverviewCards: [HomeCard] {
        let stamp = currentFavoriteOverviewStamp
        let interval = stamp.map { _ in HomeFavoriteTitles.Signpost.begin() }
        defer { if let interval { HomeFavoriteTitles.Signpost.end(interval) } }
        let entries: [HomeFavoriteEntry]
        if let snapshot = shownRailData.favoriteOverview, snapshot.stamp == stamp {
            entries = snapshot.entries
        } else {
            entries = filteredByVisibleKinds(favoriteEntries)
        }
        let cards = entries.map { favoriteCard(for: $0, store: artworkStore) }
        notifyProbeOverview(cards)
        return cards
    }

    /// B-463: Favoriten-Karte je Eintrags-Art — Kanal wie bisher, M3U-Serie als Serien-Karte
    /// (Verzeichnis-Snapshot, Poster über den Serientitel wie im `SeriesGroupGridScreen`).
    func favoriteCard(for entry: HomeFavoriteEntry, store: RailArtworkStore?) -> HomeCard {
        switch entry {
        case .channel(let channel):
            return HomeCard(
                id: favoriteCardID(for: entry), target: .channel(channel),
                item: catalogItem(for: channel, store: store).withShortTitle(from: channel.name),
                ratingText: store?.ratingText(for: channel) ?? channel.providerRatingText
            )
        case .series(let series):
            return HomeCard(
                id: favoriteCardID(for: entry), target: .series(series),
                item: seriesCatalogItem(
                    for: series, store: store, hidesEpisodeStill: hidesEpisodeStill(of: series, store: store)
                ).withShortTitle(from: series.displayTitle),
                ratingText: store?.ratingText(seriesTitle: series.displayTitle)
            )
        }
    }

    /// Die Kennung der Karte eines Favoriten-Eintrags (Reihe, Übersicht und die Karten „nur entfernt“ der Startseite).
    func favoriteCardID(for entry: HomeFavoriteEntry) -> String {
        switch entry {
        case .channel(let channel): cardIdentity(channel)
        case .series(let series): "series-fav|\(series.id)"
        }
    }

    /// Intern statt private (B-528 Fall A): auch die Serien-Entdecken-Rail
    /// (`HomeScreen+Discover.swift`, `discoverCards`) baut Serien-Karten über diesen Helfer —
    /// dasselbe `.series`-Karten-/Poster-Muster wie die Serien-Favoriten (SE-0169-Hinweis wie
    /// bei `fetchSeriesSnapshot`).
    func seriesCatalogItem(
        for series: CachedSeriesSnapshot, store: RailArtworkStore?, hidesEpisodeStill: Bool = false
    ) -> CatalogItem {
        CatalogItemMapping.catalogItem(
            series: series,
            sourceName: series.sourceID.flatMap { sourcesByID[$0]?.displayName } ?? "",
            posterURL: store?.posterURL(seriesTitle: series.displayTitle),
            providerPosterIsUnavailable: hidesEpisodeStill || store?.isPosterUnavailable(series.logoURL) ?? false
        )
    }

    /// B-463: Favoriten-Karte einer M3U-Serie → Seriendetail (dasselbe Wert-Ziel wie die
    /// Weiterschauen-Episoden, nur ohne vorausgewählte Folge).
    func openSeriesDetail(_ series: CachedSeriesSnapshot) {
        guard let sourceID = series.sourceID, let source = sourcesByID[sourceID] else { return }
        m3uSeriesTarget = M3USeriesDetailTarget(
            series: series, source: SourceSnapshot(copying: source), preferredEpisodeStreamID: nil
        )
    }

}
