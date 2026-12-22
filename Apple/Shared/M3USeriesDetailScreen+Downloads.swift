import IPTVModels
import IPTVSync
import SwiftUI
import IPTVDownloads

/// Die Download-Aktionen der M3U-Serienansicht (B-624, PR 5).
///
/// Ohne Plattform-Weiche, aus demselben Grund wie bei der Xtream-Fassung: Sie zwänge jede
/// Aufrufstelle, die Weiche erneut zu treffen.
///
/// Dieselbe Substanz wie bei Xtream, aber mit einem eigenen Weg zur Quellen-Kennung: Bei M3U
/// steht sie an der Serie, nicht am Screen — und ohne sie ist ein Download nicht zuzuordnen.
extension M3USeriesDetailScreen {

    var downloadSupport: SeriesDownloadSupport {
        SeriesDownloadSupport(
            rows: downloadRows, sourceID: series.sourceID, networkClass: downloadNetworkClass
        )
    }

    /// **Trägt fehlende Vorschaubilder nach, solange diese Seite sichtbar ist** (B-696).
    ///
    /// Die Kennung umfasst die Zeilenmenge dieser Serie, ihre geladenen Folgen, die
    /// Verbindungslage und die TMDB-Bildregel: Kommt eine Folge dazu, fällt eine weg, kehrt das
    /// Netz zurück oder wird der Schalter umgelegt, läuft der Durchlauf erneut — sonst nicht.
    /// Siehe `SeriesDownloadSupport.backfillArtwork`.
    ///
    /// Die Folgen dieser M3U-Karte. Die Gruppe steckt in den Stream-Kennungen; nach einer
    /// Token-Rotation trägt zusätzlich der tokenstabile Schlüssel. Gleichnamige Varianten in
    /// einer anderen Gruppe haben andere Folgen und andere Schlüssel.
    var artworkBackfillScope: DownloadArtworkBackfillSelection.Scope {
        downloadSupport.artworkBackfillScope(
            seriesTitle: series.displayTitle,
            episodeStreamIDs: Set(episodes.map(\.streamID)),
            episodeNormalizedKeys: Set(episodes.compactMap(\.normalizedStreamKey))
        )
    }

    var artworkBackfillTaskID: String {
        downloadSupport.artworkBackfillKey(
            scope: artworkBackfillScope, artworkPolicy: enrichmentFingerprint
        )
    }

    func artworkBackfillTask() async {
        defer { versionSwitch?.probe?.ack(.coverRun) }
        await downloadSupport.backfillArtwork(
            scope: artworkBackfillScope,
            controller: downloadController,
            providerSeriesArtworkURL: series.logoURL
        ) { titel in
            let store = artworkLoaderProvider.sharedArtworkStore
            await store.loadIfNeeded(seriesTitle: titel)
            return store.posterURL(seriesTitle: titel)
        }
    }

    var allowsNewEpisodeDownloadAttempt: Bool {
        DownloadControlAvailabilityPlan.canStart(
            expectedSourceID: series.sourceID, availableSourceID: source?.id
        )
    }

    func episodeDownloadAction(
        for item: SeriesEpisodePresentation,
        existing: DownloadSnapshot?
    ) -> ((DownloadAction) -> Void)? {
        guard DownloadControlAvailabilityPlan.showsControl(
            hasExistingDownload: existing != nil,
            canStart: allowsNewEpisodeDownloadAttempt
        ) else { return nil }
        return { action in
            handleEpisodeDownload(action, for: item)
        }
    }

    private var isCurrentDownloadVisit: Bool {
        isCurrentVisit && (versionSwitch?.entryLives() ?? true)
    }

    func handleEpisodeDownload(_ action: DownloadAction, for item: SeriesEpisodePresentation) {
        let existing = downloadSupport.snapshot(forStreamID: item.episode.streamID)
        let probe = versionSwitch?.probe
        Task {
            defer { probe?.ack(.download) }
            switch action {
            case .start:
                await startEpisodeDownload(item)
            case .cancel:
                guard let id = existing?.id else { return }
                _ = await downloadController.cancelDownload(id)
            case .retry:
                await retryEpisodeDownload(existing)
            case .remove:
                guard let id = existing?.id else { return }
                if await downloadController.removeDownload(id) == .rejectedPlaybackActive {
                    guard isCurrentDownloadVisit else { return }
                    downloadPrompt.showRemovalRejected()
                }
            }
        }
    }

    private func retryEpisodeDownload(_ existing: DownloadSnapshot?) async {
        guard allowsNewEpisodeDownloadAttempt,
              let existing,
              let preparation = await downloadController.prepareRetry(for: existing)
        else { return }
        // D2-Serie (B-908 P4c-2): Ein vorbereiteter Dialog und seine Bestätigung verfallen mit dem Wechsel.
        guard isCurrentDownloadVisit else { return }
        downloadPrompt.handle(
            preparation.prompt,
            visit: DownloadPromptVisit { isCurrentDownloadVisit },
            start: { allowsCellular in
                guard isCurrentDownloadVisit else { return }
                Task {
                    await downloadController.confirmRetry(
                        preparation, allowsCellular: allowsCellular
                    )
                }
            },
            onDismiss: {
                Task { await downloadController.dismissRetry(preparation) }
            }
        )
    }

    private func startEpisodeDownload(_ item: SeriesEpisodePresentation) async {
        guard let seed = episodeDownloadSeed(for: item) else { return }
        let prompt = await downloadController.startPrompt(
            allowsCellular: false, expectedByteCount: nil
        )
        // D2-Serie (B-908 P4c-2): Eine verspätete Antwort nach dem Wechsel öffnet keinen Dialog und reiht nichts ein.
        guard isCurrentDownloadVisit else { return }
        downloadPrompt.handle(
            prompt,
            connectionNotice: ConnectionNoticeCheck {
                await downloadController.prepareConnectionNotice(forSource: seed.sourceID)
            },
            visit: DownloadPromptVisit { isCurrentDownloadVisit }
        ) { allowsCellular in
            guard isCurrentDownloadVisit else { return }
            // B-907 PR 6 (E1): IMDb-Nummer erst nach der Bestätigung lesen (Muster Xtream).
            let imdbID = segmentContext.imdbID
            Task {
                // B-695: Derselbe Nachschlag, den die Downloads-Liste macht — geteilter Loader,
                // gleiches Opt-in-Gate. Die Entscheidung selbst trifft `DownloadArtworkPlan`
                // im Controller; hier wird nur der Kandidat beschafft.
                await downloadController.start(
                    seed, allowsCellular: allowsCellular, seriesIMDbID: imdbID
                ) { seriesTitle in
                    let store = artworkLoaderProvider.sharedArtworkStore
                    await store.loadIfNeeded(seriesTitle: seriesTitle)
                    return store.posterURL(seriesTitle: seriesTitle)
                }
            }
        }
    }

    func episodeDownloadSeed(for item: SeriesEpisodePresentation) -> DownloadRequestSeed? {
        guard allowsNewEpisodeDownloadAttempt, let sourceID = series.sourceID else { return nil }
        guard let episode = episodeEntries.first(where: {
            $0.resolverEpisode.id == item.id
        })?.snapshot, episode.sourceID == sourceID else { return nil }
        let playable = PlayableItem(
            downloadEpisode: episode,
            seriesTitle: series.displayTitle,
            displayTitle: SeriesDownloadSupport.downloadTitle(
                seriesTitle: series.displayTitle, episodeTitle: item.title
            )
        )
        return DownloadRequestSeed(item: playable, providerArtworkURL: episode.logoURL, groupTitle: series.groupTitle)
    }

    func seasonDownloadMenu(
        for visible: [SeriesEpisodePresentation],
        snapshots: SeriesDownloadSupport.Snapshots
    ) -> SeriesSeasonSegmentRow.DownloadMenuModel? {
        #if os(iOS)
        guard let plan = downloadSupport.seasonPlan(
            visible: visible, canStartNewAttempt: allowsNewEpisodeDownloadAttempt,
            snapshots: snapshots
        ), plan.total > 0 else { return nil }
        let numbered = visible.first?.episode.seasonNumber != nil
        let title = SeriesDownloadSupport.seasonMenuTitle(
            plan: plan, isNumberedSeason: numbered,
            hasDownloadRows: downloadSupport.hasDownloadRows(for: visible, snapshots: snapshots)
        )
        let actions = SeriesDownloadSupport.seasonActionsAccessibility(plan: plan)
        let seasonLabel = selectedSeasonLabel ?? String(localized: "Folgen")
        return .init(
            title: title,
            accessibilityLabel: "\(seasonLabel), \(title). \(actions)",
            systemImage: plan.permanentlyUnavailableCount > 0
                ? "exclamationmark.triangle" : (plan.offline == plan.total ? "checkmark.circle" : "arrow.down.circle"),
            isBusy: isSeasonDownloadOperationInFlight,
            canStart: plan.canStartNewAttempt
                && (!plan.newStreamIDs.isEmpty || !plan.retryableIDs.isEmpty),
            canStop: !plan.stoppableIDs.isEmpty,
            canRemove: plan.activeCount == 0 && !plan.removableIdleIDs.isEmpty,
            action: { handleSeasonDownloadAction($0, visible: visible, plan: plan) }
        )
        #else
        return nil
        #endif
    }

    private func handleSeasonDownloadAction(
        _ action: SeriesSeasonDownloadAction,
        visible: [SeriesEpisodePresentation], plan: SeriesSeasonDownloadPlan
    ) {
        switch action {
        case .start:
            prepareSeasonStart(visible: visible, plan: plan)
        case .stop:
            runSeasonStop(ids: plan.stoppableIDs)
        case .remove:
            let numbered = visible.first?.episode.seasonNumber != nil
            let titlesByID = Dictionary(uniqueKeysWithValues: plan.removableIdleIDs.compactMap { id in
                downloadRows.first(where: { $0.id == id }).map { (id, $0.displayTitle) }
            })
            seasonDownloadPrompt.presentRemoval(
                count: plan.removableIdleIDs.count,
                isNumberedSeason: numbered,
                visit: DownloadPromptVisit { isCurrentDownloadVisit }
            ) {
                runSeasonRemoval(ids: plan.removableIdleIDs, titlesByID: titlesByID)
            }
        }
    }

    private func prepareSeasonStart(
        visible: [SeriesEpisodePresentation], plan: SeriesSeasonDownloadPlan
    ) {
        let newIDs = Set(plan.newStreamIDs)
        let retryIDs = Set(plan.retryableIDs)
        var seenStreamIDs = Set<String>()
        let targets = visible.compactMap { item -> SeriesSeasonDownloadTarget? in
            guard seenStreamIDs.insert(item.episode.streamID).inserted else { return nil }
            if newIDs.contains(item.episode.streamID), let seed = episodeDownloadSeed(for: item) {
                return .init(seed: seed, downloadID: nil, existingAllowsCellular: false)
            }
            guard let snapshot = downloadSupport.snapshot(forStreamID: item.episode.streamID),
                  retryIDs.contains(snapshot.id), let seed = DownloadRequestSeed(snapshot: snapshot)
            else { return nil }
            return .init(
                seed: seed, downloadID: snapshot.id,
                existingAllowsCellular: snapshot.allowsCellular
            )
        }
        guard !targets.isEmpty else { return }
        let probe = versionSwitch?.probe
        Task {
            defer { probe?.ack(.download) }
            let context = await downloadController.seasonStartPrompt(
                allowsCellular: targets.allSatisfy(\.existingAllowsCellular)
            )
            guard isCurrentDownloadVisit else { return }
            let decision = SeriesDownloadSupport.seasonStartDecision(
                prompt: context.prompt, networkClass: context.networkClass
            )
            let split = SeriesDownloadSupport.seasonStartTargets(
                targets,
                decidedAllowsCellular: decision.allowsCellular,
                networkClass: context.networkClass
            )
            seasonDownloadPrompt.presentStart(
                count: split.started.count,
                isNumberedSeason: visible.first?.episode.seasonNumber != nil,
                mode: decision.mode,
                deferredCellular: split.deferredCellular,
                connectionNotice: noticeCheck(for: split.started),
                visit: DownloadPromptVisit { isCurrentDownloadVisit }
            ) { runSeasonStart(targets: split.started, allowsCellular: decision.allowsCellular) }
        }
    }

    /// Der einmalige Kontohinweis vor dem Einreihen (B-859, B-933); alle Folgen gehören zu einer Quelle.
    private func noticeCheck(for targets: [SeriesSeasonDownloadTarget]) -> ConnectionNoticeCheck? {
        guard let sourceID = targets.first?.seed.sourceID else { return nil }
        return ConnectionNoticeCheck { await downloadController.prepareConnectionNotice(forSource: sourceID) }
    }

    private func runSeasonStart(
        targets: [SeriesSeasonDownloadTarget], allowsCellular: Bool
    ) {
        guard isCurrentDownloadVisit else { return }
        // B-907 PR 6 (E1): IMDb-Nummer und Widerrufsepoche einmal zum Start der Staffelschleife erfassen.
        let imdbID = segmentContext.imdbID
        let prefetchEpoch = downloadController.currentSegmentPrefetchEpoch()
        isSeasonDownloadOperationInFlight = true
        Task {
            var rejected = 0
            var newDownloads: [(snapshot: DownloadSnapshot, seed: DownloadRequestSeed)] = []
            for target in targets {
                guard !Task.isCancelled else { break }
                if let id = target.downloadID {
                    let outcome = await downloadController.retry(
                        target.seed, id: id, allowsCellular: allowsCellular
                    )
                    if outcome != .done { rejected += 1 }
                } else if let snapshot = await downloadController.enqueueForSeason(
                    target.seed, allowsCellular: allowsCellular,
                    seriesIMDbID: imdbID, prefetchEpoch: prefetchEpoch
                ) {
                    newDownloads.append((snapshot: snapshot, seed: target.seed))
                } else {
                    rejected += 1
                }
            }
            if !newDownloads.isEmpty {
                let store = artworkLoaderProvider.sharedArtworkStore
                await store.loadIfNeeded(seriesTitle: series.displayTitle)
                await downloadController.storeArtworkForSeason(
                    newDownloads,
                    resolvedSeriesPosterURL: store.posterURL(seriesTitle: series.displayTitle)
                )
            }
            isSeasonDownloadOperationInFlight = false
            if rejected > 0, isCurrentDownloadVisit {
                seasonDownloadPrompt.showNotice(
                    CountedText.downloadRejected(rejected)
                )
            }
        }
    }

    private func runSeasonStop(ids: [UUID]) {
        isSeasonDownloadOperationInFlight = true
        Task {
            for id in ids { _ = await downloadController.cancelDownload(id) }
            isSeasonDownloadOperationInFlight = false
        }
    }

    private func runSeasonRemoval(ids: [UUID], titlesByID: [UUID: String]) {
        guard isCurrentDownloadVisit else { return }
        isSeasonDownloadOperationInFlight = true
        Task {
            var protectedTitles: [String] = []
            var notApplicableCount = 0
            for id in ids {
                switch await downloadController.removeIdleDownload(id) {
                case .rejectedPlaybackActive:
                    protectedTitles.append(titlesByID[id] ?? String(localized: "Unbekannte Folge"))
                case .notApplicable:
                    notApplicableCount += 1
                case .done:
                    break
                }
            }
            isSeasonDownloadOperationInFlight = false
            if let notice = SeriesDownloadSupport.seasonRemovalNotice(
                protectedTitles: protectedTitles, notApplicableCount: notApplicableCount
            ), isCurrentDownloadVisit {
                seasonDownloadPrompt.showNotice(notice)
            }
        }
    }
}
