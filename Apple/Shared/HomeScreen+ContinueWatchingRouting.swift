import Foundation
import SwiftData
import IPTVModels
import IPTVSync

/// Auswahl und Routing für die Weiterschauen-Karten. Ausgelagert aus
/// `HomeScreen+ContinueWatching.swift` nach dem T-007-Muster; keine Verhaltensänderung.
extension HomeContent {
    // MARK: - Auswahl/Routing

    func select(_ card: HomeCard) {
        // B-908 P6-3c: Quittung der Prüfnaht mit den danach gesetzten Zielen (nur Debug, sonst leer).
        defer { notifyProbeSelected(card.id) }
        switch card.target {
        case .channel(let channel):
            select(channel)
        case .episode(let row):
            openSeriesDetailFromContinueWatching(row)
        case .series(let series):
            openSeriesDetail(series)
        case .trending(let ref):
            // B-780 PR 3: asynchron (wartet ggf. auf den laufenden Abgleich) — eigene Funktion
            // in `HomeScreen+Trending.swift`, damit diese Datei bei der reinen Weiterleitung bleibt.
            selectTrending(ref)
        }
    }

    /// Kanal-Fassung (auch für den Hero-„Mehr Infos"-Tap, der keine `HomeCard` hat).
    func select(_ channel: CachedChannel) {
        routedCardSelection(
            channel: channel, source: sourceForChannel(channel),
            seriesTarget: $seriesTarget, movieTarget: $movieTarget, selectedChannel: $selectedChannel
        )
    }

    /// Weiterschauen-Episoden (B-495): Seriendetail mit vorausgewählter Staffel/Episode und Fortsetzen-CTA.
    func openSeriesDetailFromContinueWatching(_ row: WatchProgress) {
        // B-908 P6-4b (E23, R8): Der Tipp ist eine Wirkstelle. Betriebsart und Sperrstand werden als **erste Anweisung** und
        // synchron frisch gelesen, nie aus dem Reihenbau; ohne Elternserie (oder ohne Betriebsart) gilt der heutige Weg.
        let parent = continueTipParentSeries(of: row)
        guard let sourceID = row.sourceID, let source = sourcesByID[sourceID] else { return }
        let sourceSnapshot = SourceSnapshot(copying: source)
        if source.kind == .xtream {
            if let parent {
                seriesTarget = ChannelDetailTarget(
                    channel: CachedChannelSnapshot(copying: parent), source: sourceSnapshot, preferredEpisodeStreamID: row.streamID
                )
                return
            }
            guard let seriesTitle = row.episodeSeriesTitle else {
                playEpisode(row)
                return
            }
            switch fetchUniqueSeriesChannel(sourceID: sourceID, title: seriesTitle) {
            case .unique(let channel):
                seriesTarget = ChannelDetailTarget(
                    channel: CachedChannelSnapshot(copying: channel),
                    source: sourceSnapshot,
                    preferredEpisodeStreamID: row.streamID
                )
            case .ambiguous, .missing:
                playEpisode(row)
            }
        } else if source.kind == .m3uURL {
            if let series = fetchSeriesForEpisode(sourceID: sourceID, episodeStreamID: row.streamID)
                ?? fetchSeriesByTitle(sourceID: sourceID, title: row.episodeSeriesTitle) {
                m3uSeriesTarget = M3USeriesDetailTarget(
                    series: series,
                    source: sourceSnapshot,
                    preferredEpisodeStreamID: row.streamID
                )
            } else {
                playEpisode(row)
            }
        }
    }

    /// Die Elternserie einer gestempelten Xtream-Folge für den Tipp (E23): nur in Betriebsart und **nach derselben Regel wie der
    /// Blocklauf** (`HomeContinueTitles.parentReading`: Stempel, K1 „gespeicherte Kennung passt zur Serie“, `.requireListedRow`,
    /// Sperrstand von **jetzt**). Eine gesperrte oder ausgeblendete Elternserie, eine wiederverwendete Kennung, ein Lesefehler
    /// und ein nicht aktueller Stempel heißen „nur eigener Stand“: `nil`, also der heutige Weg über den Serientitel. Es gibt
    /// keine zweite Zurechnungsregel; die Zeile selbst wird erst nach einer Identität geholt.
    private func continueTipParentSeries(of row: WatchProgress) -> CachedChannel? {
        let mode = TitleListMode.current
        let locks = currentLockEpoch.snapshot
        guard mode.isGrouping, let parentID = row.parentSeriesStreamID, let sourceID = row.sourceID,
              sourcesByID[sourceID]?.kind == .xtream else { return nil }
        let reading = try? HomeContinueTitles.parentReading(
            in: modelContext, rows: [TitleListAnchors.Row(streamID: parentID, storedTitleKey: row.titleKey)],
            sourceID: sourceID, locks: locks, mode: mode
        )
        guard reading?.identities[parentID] != nil else { return nil }
        let key = ChannelLookupKey(streamID: parentID, sourceID: sourceID, kindRawValue: ChannelKind.series.rawValue)
        return channelLookupResult(keys: [key], locks: locks).visible[key]
    }

    private enum SeriesChannelLookup {
        case unique(CachedChannel)
        case ambiguous
        case missing
    }

    /// Xtream-Serien-Container per Titel — eindeutig oder Fallback (B-495: Sprach-/Qualitätsduplikate).
    private func fetchUniqueSeriesChannel(sourceID: UUID, title: String) -> SeriesChannelLookup {
        let found = try? ChannelFetch.readConsistently(
            sourceID: sourceID, kind: .series, in: modelContext
        ) { activeGeneration in
            try modelContext.fetch(ChannelFetch.seriesByExactTitle(
                scope: ChannelFetch.Scope(
                    sourceID: sourceID, kind: .series, activeGeneration: activeGeneration
                ),
                title: title, limit: 2
            ))
        }
        guard let matches = found else { return .missing }
        if matches.count == 1 { return .unique(matches[0]) }
        if matches.count > 1 { return .ambiguous }
        return .missing
    }

    private func fetchSeriesForEpisode(sourceID: UUID, episodeStreamID: String) -> CachedSeriesSnapshot? {
        let matches = (try? ChannelFetch.readConsistently(
            sourceID: sourceID, kind: .series, in: modelContext
        ) { activeGeneration in
            try modelContext.fetch(ChannelFetch.seriesEpisodeByStreamID(
                scope: ChannelFetch.Scope(
                    sourceID: sourceID, kind: .series, activeGeneration: activeGeneration
                ),
                streamID: episodeStreamID
            ))
        }) ?? []
        guard let episode = matches.first, let seriesKey = episode.seriesKey else { return nil }
        return fetchSeriesSnapshot(
            sourceID: sourceID, seriesKey: seriesKey, groupTitle: episode.groupTitle
        )
    }

    private func fetchSeriesByTitle(sourceID: UUID, title: String?) -> CachedSeriesSnapshot? {
        guard let title, !title.isEmpty else { return nil }
        let rows = seriesRows(sourceID: sourceID) { scope in
            SeriesFetch.byDisplayTitle(scope: scope, title: title)
        }
        guard let model = rows.first,
              ChannelGroupVisibility.isVisibleGroupTitle(model.groupTitle) else { return nil }
        return seriesSnapshot(from: model)
    }

    func fetchSeriesSnapshot(sourceID: UUID, seriesKey: String, groupTitle: String?) -> CachedSeriesSnapshot? {
        let foldedGroup = foldedGroupTitle(groupTitle)
        let rows = seriesRows(sourceID: sourceID) { scope in
            SeriesFetch.byIdentity(scope: scope, seriesKey: seriesKey, groupTitle: foldedGroup)
        }
        guard let model = rows.first,
              ChannelGroupVisibility.isVisibleGroupTitle(model.groupTitle) else { return nil }
        return seriesSnapshot(from: model)
    }

    private func seriesRows(
        sourceID: UUID, build: (SeriesFetch.Scope) -> FetchDescriptor<CachedSeries>
    ) -> [CachedSeries] {
        (try? ChannelFetch.readConsistently(
            sourceID: sourceID, kind: .series, in: modelContext
        ) { activeGeneration in
            try modelContext.fetch(build(
                SeriesFetch.Scope(sourceID: sourceID, activeGeneration: activeGeneration)
            ))
        }) ?? []
    }

    private func seriesSnapshot(from model: CachedSeries) -> CachedSeriesSnapshot {
        CachedSeriesSnapshot(
            sourceID: model.sourceID,
            groupTitle: model.groupTitle,
            seriesKey: model.seriesKey,
            displayTitle: model.displayTitle,
            logoURL: model.logoURL,
            episodeCount: model.episodeCount,
            // B-726: vollständig kopieren, auch wenn die Weiterschauen-Karte selbst nie ein
            // Abzeichen trägt — der Schnappschuss reist weiter, und ein hier fehlender Wert wäre
            // an der nächsten Lesestelle nicht mehr als Auslassung erkennbar.
            firstSeenAt: model.firstSeenAt
        )
    }

    func playEpisode(_ row: WatchProgress) {
        guard let sourceID = row.sourceID, let source = sourcesByID[sourceID] else { return }
        let target = EpisodeResumeTarget(
            item: PlayableItem(
                streamID: row.streamID,
                title: EpisodeDisplayTitle.display(
                    storedDisplayTitle: row.displayTitle ?? row.streamID,
                    seriesTitle: row.episodeSeriesTitle
                ),
                kind: .series, containerExtension: row.containerExtension, sourceID: sourceID,
                seriesTitle: row.episodeSeriesTitle
            ),
            source: SourceSnapshot(copying: source),
            resumePolicy: .automatic
        )
        presentEpisodeStart(target, progress: row)
    }

    func heroHasDetailRoute(_ channel: CachedChannel) -> Bool {
        ChannelRouting.route(for: channel, source: sourceForChannel(channel)) != .directPlay
    }
}
