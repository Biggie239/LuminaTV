import IPTVDesignSystem
import IPTVModels
import IPTVSync
import SwiftUI
import IPTVDownloads
/// Die Download-Aktionen der Xtream-Serienansicht (B-624, PR 5).
///
/// **Ohne Plattform-Weiche, obwohl es Downloads nur auf iOS gibt:** Der Typ rechnet nur Werte aus
/// und ruft den Controller, der auf tvOS ein No-op ist. Eine `#if`-Klammer hier zwang die
/// Aufrufstellen, dieselbe Weiche noch einmal zu treffen — und genau daran ist der tvOS-Build
/// zerbrochen. Sichtbar wird der Knopf ohnehin nur dort, wo er hingehört: in `SeriesEpisodeRow`.
///
/// Ausgelagert, weil `SeriesDetailScreen` bereits an der Dateilängen-Grenze steht — und weil die
/// Zuordnung „Folge → Download-Zeile" eine eigene, prüfbare Sache ist.
extension SeriesDetailScreen {

    var downloadSupport: SeriesDownloadSupport {
        SeriesDownloadSupport(
            rows: downloadRows, sourceID: source.id, networkClass: downloadNetworkClass
        )
    }

    /// **Trägt fehlende Vorschaubilder nach, solange diese Seite sichtbar ist** (B-696).
    ///
    /// Die Kennung umfasst die Zeilenmenge dieser Serie, ihre geladenen Folgen, die
    /// Verbindungslage und die TMDB-Bildregel: Kommt eine Folge dazu, fällt eine weg, kehrt das
    /// Netz zurück oder wird der Schalter umgelegt, läuft der Durchlauf erneut — sonst nicht.
    /// Siehe `SeriesDownloadSupport.backfillArtwork`.
    ///
    /// Die Folgen dieser geladenen Xtream-Seite. Vor dem Laden leer — die Auswahl tut dann
    /// nichts, statt den Titel allein als Rückfall zu nehmen. Xtream hat keinen tokenstabilen
    /// Schlüssel; die genaue Kennung reicht.
    var artworkBackfillScope: DownloadArtworkBackfillSelection.Scope {
        let folgen: Set<String>
        if case .loaded(let info) = phase {
            folgen = Set(episodeEntries(for: info).map(\.resolverEpisode.streamID))
        } else {
            folgen = []
        }
        return downloadSupport.artworkBackfillScope(
            seriesTitle: seriesTitle, episodeStreamIDs: folgen
        )
    }

    var artworkBackfillTaskID: String {
        downloadSupport.artworkBackfillKey(
            scope: artworkBackfillScope,
            // Werk, Güte, Freigabe und der gewählte Kandidat selbst: Kommt das verbindliche Ergebnis erst nach
            // dem Start oder ändert sich nur das Plakat, läuft der Nachtrag erneut.
            artworkPolicy: SeriesDownloadPoster.backfillPolicy(
                fingerprint: enrichmentFingerprint, state: tmdbState, isBinding: tmdbIsBinding,
                candidate: downloadSeriesPosterURL
            )
        )
    }

    /// **Das Serienplakat neuer Downloads — aus dem Stand der Detailseite** (B-902 PR 5c): dieselben
    /// Plakat-Kandidaten in Gütereihenfolge und mit derselben Verfügbarkeitsprüfung wie die Seite. Vertrauenswürdig
    /// (auch über die Kennung ohne Jahr im Titel) ist das TMDB-Plakat vorn, schwach das Anbieter-Cover. Eine zweite
    /// Auflösung im Kartenspeicher kennt die Kennung nicht und urteilte anders als die Seite. **`nil` vor dem
    /// verbindlichen Detailergebnis** (`SeriesDownloadPoster`): Dann wird nur eingereiht, kein Bild gespeichert.
    var downloadSeriesPosterURL: String? {
        let store = artworkLoaderProvider.sharedArtworkStore
        return SeriesDownloadPoster.candidate(
            display: seriesDisplay, isBinding: tmdbIsBinding, isUnavailable: { store.isPosterUnavailable($0) }
        )
    }

    func artworkBackfillTask() async {
        // Vor dem verbindlichen Ergebnis wird kein Bild nachgetragen (auch nicht das Anbieter-Cover): Eine Zeile mit
        // Bild würde später übersprungen. Der Schlüssel ändert sich mit der Freigabe und läuft dann erneut.
        // Zeilen, die schon ein Bild haben, bleiben unangetastet (siehe `SeriesDownloadSupport.backfillArtwork`).
        guard tmdbIsBinding else { return }
        let poster = downloadSeriesPosterURL
        await downloadSupport.backfillArtwork(
            scope: artworkBackfillScope,
            controller: downloadController,
            providerSeriesArtworkURL: seriesLogoURL
        ) { _ in
            // B-902 PR 5c: das Plakat des Detailstands — keine zweite Auflösung im Kartenspeicher.
            poster
        }
    }

    private var isCurrentDownloadVisit: Bool {
        isCurrentVisit && (versionSwitch?.entryLives() ?? true)
    }

    func handleEpisodeDownload(
        _ action: DownloadAction, for item: SeriesEpisodePresentation, entries: [LoadedEpisode]
    ) {
        let existing = downloadSupport.snapshot(forStreamID: item.episode.streamID)
        Task {
            switch action {
            case .start:
                await startEpisodeDownload(item, entries: entries)
            case .cancel:
                guard let id = existing?.id else { return }
                _ = await downloadController.cancelDownload(id)
            case .retry:
                guard let existing else { return }
                await prepareEpisodeRetry(existing)
            case .remove:
                guard let id = existing?.id else { return }
                if await downloadController.removeDownload(id) == .rejectedPlaybackActive {
                    guard isCurrentDownloadVisit else { return }
                    downloadPrompt.showRemovalRejected()
                }
            }
        }
    }

    /// Bereitet den Retry einer Folge vor und zeigt den Dialog. Nach den Wartepunkten gilt nur noch der Besuch der
    /// Entstehung (D2-Serie, B-908 P4c-1): Ein vorbereiteter Dialog und seine Bestätigung verfallen mit dem Wechsel.
    private func prepareEpisodeRetry(_ existing: DownloadSnapshot) async {
        guard let preparation = await downloadController.prepareRetry(for: existing) else { return }
        guard isCurrentDownloadVisit else { return }
        downloadPrompt.handle(
            preparation.prompt,
            visit: DownloadPromptVisit { isCurrentDownloadVisit },
            start: { allowsCellular in
                guard isCurrentDownloadVisit else { return }
                Task {
                    await downloadController.confirmRetry(preparation, allowsCellular: allowsCellular)
                }
            },
            onDismiss: {
                Task { await downloadController.dismissRetry(preparation) }
            }
        )
    }

    private func startEpisodeDownload(
        _ item: SeriesEpisodePresentation, entries: [LoadedEpisode]
    ) async {
        // Der Titel trägt den Serienbezug: „Folge 3" allein sagt in der Downloads-Liste nichts.
        guard let seed = episodeDownloadSeed(for: item, entries: entries) else { return }
        let prompt = await downloadController.startPrompt(
            allowsCellular: false, expectedByteCount: nil
        )
        // D2-Serie (B-908 P4c-1): Eine verspätete Antwort nach dem Wechsel öffnet keinen Dialog und reiht nichts ein.
        guard isCurrentDownloadVisit else { return }
        downloadPrompt.handle(
            prompt,
            connectionNotice: ConnectionNoticeCheck {
                await downloadController.prepareConnectionNotice(forSource: seed.sourceID)
            },
            visit: DownloadPromptVisit { isCurrentDownloadVisit }
        ) { allowsCellular in
            guard isCurrentDownloadVisit else { return }
            // B-907 PR 6 (E1): IMDb-Nummer synchron nach der Bestätigung (solange dieser Besuch gilt) lesen.
            let imdbID = segmentContext.imdbID
            Task {
                // Der Kandidat wird erst **jetzt** (nach der Bestätigung) bestimmt, nicht vor dem
                // Dialog. Ist das Detailergebnis noch nicht verbindlich, wird nur eingereiht; das Bild trägt der
                // Nachtrag nach, sobald es verbindlich ist.
                if tmdbIsBinding {
                    let poster = downloadSeriesPosterURL
                    await downloadController.start(
                        seed, allowsCellular: allowsCellular, seriesIMDbID: imdbID
                    ) { _ in poster }
                } else {
                    await downloadController.enqueueForSeason(
                        seed, allowsCellular: allowsCellular, seriesIMDbID: imdbID
                    )
                }
            }
        }
    }

    func episodeDownloadSeed(
        for item: SeriesEpisodePresentation, entries: [LoadedEpisode]
    ) -> DownloadRequestSeed? {
        guard let episode = entries.first(where: {
            $0.resolverEpisode.id == item.id
        })?.providerEpisode else { return nil }
        guard let playable = PlayableItem(
            downloadEpisode: episode,
            seriesTitle: seriesTitle,
            displayTitle: SeriesDownloadSupport.downloadTitle(
                seriesTitle: seriesTitle, episodeTitle: item.title
            ),
            sourceID: source.id
        ) else { return nil }
        return DownloadRequestSeed(item: playable, providerArtworkURL: seriesLogoURL, groupTitle: groupTitle,
            parentSeriesStreamID: seriesStreamID)
    }

    func seasonDownloadMenu(
        for visible: [SeriesEpisodePresentation], entries: [LoadedEpisode],
        snapshots: SeriesDownloadSupport.Snapshots
    ) -> SeriesSeasonSegmentRow.DownloadMenuModel? {
        #if os(iOS)
        guard let plan = downloadSupport.seasonPlan(
            visible: visible, canStartNewAttempt: true, snapshots: snapshots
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
            action: { handleSeasonDownloadAction($0, visible: visible, entries: entries, plan: plan) }
        )
        #else
        return nil
        #endif
    }

    private func handleSeasonDownloadAction(
        _ action: SeriesSeasonDownloadAction,
        visible: [SeriesEpisodePresentation],
        entries: [LoadedEpisode],
        plan: SeriesSeasonDownloadPlan
    ) {
        switch action {
        case .start:
            prepareSeasonStart(visible: visible, entries: entries, plan: plan)
        case .stop:
            runSeasonStop(ids: plan.stoppableIDs)
        case .remove:
            prepareSeasonRemoval(ids: plan.removableIdleIDs, numbered: visible.first?.episode.seasonNumber != nil)
        }
    }

    private func prepareSeasonStart(
        visible: [SeriesEpisodePresentation], entries: [LoadedEpisode], plan: SeriesSeasonDownloadPlan
    ) {
        let newIDs = Set(plan.newStreamIDs)
        let retryIDs = Set(plan.retryableIDs)
        var seenStreamIDs = Set<String>()
        let targets = visible.compactMap { item -> SeriesSeasonDownloadTarget? in
            guard seenStreamIDs.insert(item.episode.streamID).inserted else { return nil }
            if newIDs.contains(item.episode.streamID),
               let seed = episodeDownloadSeed(for: item, entries: entries) {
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
        Task {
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
            ) {
                runSeasonStart(targets: split.started, allowsCellular: decision.allowsCellular)
            }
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
                    seriesIMDbID: isCurrentVisit ? imdbID : nil, prefetchEpoch: prefetchEpoch
                ) {
                    newDownloads.append((snapshot: snapshot, seed: target.seed))
                } else {
                    rejected += 1
                }
            }
            // Vor dem verbindlichen Detailergebnis nur eingereiht; der Nachtrag holt das Bild später nach.
            if !newDownloads.isEmpty, tmdbIsBinding {
                await downloadController.storeArtworkForSeason(
                    newDownloads, resolvedSeriesPosterURL: downloadSeriesPosterURL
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

    private func prepareSeasonRemoval(ids: [UUID], numbered: Bool) {
        let titlesByID = Dictionary(uniqueKeysWithValues: ids.compactMap { id in
            downloadRows.first(where: { $0.id == id }).map { (id, $0.displayTitle) }
        })
        seasonDownloadPrompt.presentRemoval(
            count: ids.count, isNumberedSeason: numbered, visit: DownloadPromptVisit { isCurrentDownloadVisit }
        ) {
            runSeasonRemoval(ids: ids, titlesByID: titlesByID)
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

    /// Die Zeile samt ihrer Download-Anbindung — herausgezogen, damit die Liste lesbar bleibt
    /// und die Datei unter der Längengrenze.
    func episodeRow(
        _ item: SeriesEpisodePresentation, entries: [LoadedEpisode],
        snapshots: SeriesDownloadSupport.Snapshots, artworkSize: CGSize
    ) -> some View {
        SeriesEpisodeRow(
            item: item,
            artworkSize: artworkSize,
            isExpanded: expandedEpisodeID == item.id,
            requiresStartChoice: PlaybackStartDecision.requiresChoice(
                for: progressSnapshots[item.episode.streamID]
            ),
            onPlay: { playEpisode(episodeID: item.id, in: entries, resumePolicy: $0) },
            onToggleDescription: { toggleDescription(item.id) },
            downloadSnapshot: snapshots.snapshot(forStreamID: item.episode.streamID),
            downloadNetworkClass: downloadNetworkClass,
            onDownloadAction: { handleEpisodeDownload($0, for: item, entries: entries) },
            onImageUnavailable: { artworkLoaderProvider.sharedArtworkStore.markPosterUnavailable($0, kind: $1) },
            startChoice: startChoice(forRow: item.id)
        )
    }
}

// MARK: - B-653: ehrliche Offline- und Fehlerzustände

#if os(iOS)
extension SeriesDetailScreen {
    /// Für eine Serie ohne gespeicherte Folgenliste (nie geöffnet oder älter als 30 Tage). Der
    /// bekannte Serienrahmen bleibt sichtbar; der Hinweis nennt die Grenze und den Ort fertiger
    /// Downloads. Das Szenenbild kommt wie online aus Katalog bzw. Bilderspeicher (B-823).
    var offlineSeriesView: some View {
        let store = artworkLoaderProvider.sharedArtworkStore
        let frame = headFrame
        return DetailNeutralPage(
            // Der bekannte Serienrahmen: Titel und Bild, ohne Angaben, Wertung und Knopf.
            title: DetailHeroTitle.display(seriesTitle),
            artwork: .init(
                sceneURL: frame.images.sceneURL,
                posterURL: frame.images.posterURL,
                onImageUnavailable: { store.markPosterUnavailable($0, kind: $1) }
            ),
            presentationRaw: artworkPresentationRaw, reservation: reservation(for: frame),
            ratings: DetailRatingComposer.chips(
                ratingText: nil, origin: nil, external: ratingsState.ratings(for: ratingsRun)
            ).map(DetailRating.init),
            isTitleHeld: frame.isHeld
        ) {
            DetailOfflineNotice(
                title: String(localized: "Folgenliste benötigt Internet"),
                message: String(localized: """
                    Bereits geladene Folgen findest du unter Mehr → Downloads.
                    """),
                onRetry: { loadAttempt += 1 }
            )
        }
    }

    /// Ladezustand (B-898 R5b): der neutrale Kopf mit Titel und reservierten Zeilen — ohne Bild, damit nichts
    /// ersetzt wird, wenn die Serie eintrifft —, die Ladeanzeige im Folgenbereich. Der Ladeablauf selbst
    /// (`load()`, `.task(id:)`) ist unverändert.
    var loadingSeriesView: some View {
        let frame = headFrame
        return DetailNeutralPage(
            title: frame.content.heroTitle, artwork: nil,
            presentationRaw: artworkPresentationRaw, reservation: reservation(for: frame), isTitleHeld: frame.isHeld
        ) {
            DetailLoadingIndicator()
        }
    }
}
#endif

extension SeriesDetailScreen {
    /// Fehler der Serie: Meldung mit „Erneut versuchen" als Sekundärknopf (iPhone und iPad, B-898 R5b);
    /// auf dem Apple TV unverändert.
    @ViewBuilder
    func errorView(message: String) -> some View {
        #if os(tvOS)
        // B-898 R6b: zentrierte Meldung auf dem Boden, „Erneut versuchen“ als Sekundärknopf mit Fokus.
        // Fassungswahl (B-908 P4d-2, TV6): Der Rückwechsel bleibt erreichbar, wenn die gewählte Fassung nicht lädt.
        TVSeriesErrorView(
            message: message, version: versionSwitch == nil ? nil : versionPresentation, onSelectVersion: chooseVersion
        ) { loadAttempt += 1 }
        #else
        DetailRetryPanel(message: message) { loadAttempt += 1 }
        #endif
    }
}
