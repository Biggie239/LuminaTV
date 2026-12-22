import Foundation
import IPTVDownloads
import IPTVModels
import IPTVPlayback
import IPTVSync

/// Die Wiedergabe-Sperre der Quelle im Player (B-859 PR 2): Solange dieser Player eine Quelle über
/// das Netz spielt, pausieren deren eigene Downloads. Der Besitz ist ein `DownloadLeaseHandle` und
/// wandert damit über denselben Freigabepunkt und dieselbe Bild-in-Bild-Übergabe wie ein Datei-Lease.
extension PlayerSessionModel {

    /// **Eigene Downloads dieses Kontos pausieren, BEVOR die Engine lädt:** Sonst öffnet der Player
    /// die zweite Verbindung, solange der Download noch läuft. Nur Netz-Wiedergabe mit Quelle; eine
    /// lokale Datei hält ihren Lease (`current`), und eine übernommene Sperre bleibt, wie sie ist —
    /// beides fragt nie.
    ///
    /// **Fragen:** Läuft ein eigener Download desselben Kontos und gilt die Grenze 1, entscheidet
    /// `PlaybackStartGate`. Nach „Abspielen" wird pausiert und sofort geladen; „Abbrechen" lädt
    /// nichts (`proceed == false`).
    ///
    /// `start` (B-907, B-931): Die Marke des Starts gilt an jeder Prüfstelle mit — ein verworfener Start setzt
    /// weder Merker noch Dialog. Nach einer Entwertung ruft die Sitzung keinen weiteren Port mehr, und jeder
    /// Port-Aufruf trägt die widerrufbare Startfreigabe des Versuchs (`start.permit`): Auskunft, Bitte um Vorfahrt
    /// und Sperrzähler wirken nur atomar unter ihr — für Serienfolgen ebenso wie für Filme und Live.
    func holdSourceIfPlayingOverTheNetwork(
        keeping current: DownloadLeaseHandle?, start: PlaybackStartMark
    ) async -> (lease: DownloadLeaseHandle?, proceed: Bool) {
        guard current == nil, let sourceID = source?.id else { return (current, true) }
        let holding = sourceHolding
        // Die Auskunft kann länger dauern als der Versuch: Wird er ersetzt oder abgebrochen, bevor sie
        // zurückkehrt, darf sie weder Merker noch Dialog eines neueren Versuchs berühren.
        let assessment = await holding.playbackStartAssessment(sourceID: sourceID, permit: start.permit)
        guard isStillCurrent(start) else { return (nil, false) }
        attemptConnectionLimit = assessment.limit
        // „Hier weiterschauen" hat den Hinweis schon beantwortet (der Verdrängungsdialog sagt, dass der
        // Film dort anhält): genau dieser Versuch fragt nicht noch einmal. Verbraucht wird der Merker
        // hier, an der einzigen Stelle, die ihn liest.
        let hintAnswered = suppressForeignHintForAttempt == resolveAttempt
        suppressForeignHintForAttempt = nil
        let decision = PlaybackStartGate.decide(
            limit: assessment.limit, ownHoldCount: assessment.ownHoldCount,
            ownTransfer: assessment.transfer, foreign: hintAnswered ? nil : assessment.foreign
        )
        guard await askIfNeeded(decision, holding: holding, sourceID: sourceID, mark: start) else {
            return (nil, false)
        }
        // Ein Abbruch oder Ersatz während der Rückfrage lädt nichts und sperrt nichts.
        guard isStillCurrent(start) else { return (nil, false) }
        guard await holding.beginPlaybackHold(sourceID: sourceID, permit: start.permit) else {
            // Ein Start, der während des Erwerbs entwertet wurde, läuft nie ohne Sperre weiter (B-907/B-931).
            if !isStillCurrent(start) { return (nil, false) }
            // Die Pause war nicht sicher ausführbar (Bestand nicht lesbar, Absicht nicht gespeichert).
            // Wiedergabe geht vor: Sie startet ohne Sperre, der Port hat nichts zurückbehalten.
            watchdogLogger.error("playback-hold-unavailable: Wiedergabe startet ohne Sperre")
            return (nil, true)
        }
        return (DownloadLeaseHandle(playbackHoldSourceID: sourceID) {
            await holding.endPlaybackHold(sourceID: sourceID)
        }, true)
    }

    /// Stellt die Frage, die das Gate verlangt; `false` heißt „Abbrechen“ (oder Abbruch des Versuchs).
    ///
    /// **Lokales Netz (B-860 PR 3b):** Bei einem fremden *Download* (F1) wird zuerst um Vorfahrt gebeten; sagt
    /// das andere Gerät zu, startet die Wiedergabe ohne Hinweis. Bei einer fremden *Wiedergabe* (F3) fragt
    /// zuerst die Nutzerin; nach „Abspielen“ bittet der Start das andere Gerät, zu weichen — und startet
    /// unabhängig vom Ergebnis (der iCloud-Weg verdrängt dort ohnehin).
    private func askIfNeeded(
        _ decision: PlaybackStartGate.Decision, holding: any PlaybackSourceHolding, sourceID: UUID,
        mark: PlaybackStartMark
    ) async -> Bool {
        switch decision {
        case .start:
            return true
        case let .askPauseDownload(percent, resumable):
            return await askToPauseDownload(percent: percent, resumable: resumable)
        case let .askForeignPlayback(deviceName):
            guard await askAboutForeignStart(.init(kind: .playback, deviceName: deviceName)),
                  isStillCurrent(mark) else { return false }
            _ = await holding.requestYield(sourceID: sourceID, permit: mark.permit)
            return true
        case let .askForeignDownload(deviceName):
            if await holding.requestYield(sourceID: sourceID, permit: mark.permit) == .granted {
                return isStillCurrent(mark)
            }
            guard isStillCurrent(mark) else { return false }
            return await askAboutForeignStart(.init(kind: .download, deviceName: deviceName))
        }
    }

    /// Gehört der Aufrufer noch zum laufenden Versuch? (Nicht abgebrochen, nicht durch einen neueren ersetzt,
    /// seine Bindung nicht entwertet.)
    private func isStillCurrent(_ mark: PlaybackStartMark) -> Bool {
        !Task.isCancelled && isCurrent(mark)
    }

    private func askToPauseDownload(percent: Int, resumable: Bool) async -> Bool {
        let request = PauseDownloadRequest(percent: percent, resumable: resumable)
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                pauseAnswerContinuation = continuation
                pauseDownloadRequest = request
            }
        } onCancel: {
            // Nur die eigene Frage schließen: Ein später eintreffender Abbruch darf keine neuere treffen.
            Task { @MainActor in
                guard self.pauseDownloadRequest?.id == request.id else { return }
                self.resolvePauseDownloadRequest(confirmed: false)
            }
        }
    }

    /// Antwort der Nutzerin auf die Rückfrage. „Abbrechen" beendet den Player ohne zu laden.
    public func answerPauseDownloadRequest(confirmed: Bool) {
        let wasOpen = pauseDownloadRequest != nil
        resolvePauseDownloadRequest(confirmed: confirmed)
        if wasOpen, !confirmed { attachedDependencies.onDismissRequested() }
    }

    /// Schließt die Rückfrage, ohne den Player zu schließen (Abbau, Abbruch des Ladeversuchs).
    func resolvePauseDownloadRequest(confirmed: Bool) {
        pauseDownloadRequest = nil
        let continuation = pauseAnswerContinuation
        pauseAnswerContinuation = nil
        continuation?.resume(returning: confirmed)
    }

    /// Der Hinweis „Läuft gerade auf …" (B-860 PR 3a): derselbe Mechanismus wie die Download-Rückfrage —
    /// der Ladeversuch hängt an einer Continuation, bis die Nutzerin antwortet. Wird der Versuch
    /// abgebrochen, antwortet der Abbruch mit `false`, ohne den Player zu schließen.
    private func askAboutForeignStart(_ request: ForeignStartRequest) async -> Bool {
        let requestID = request.id
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                foreignAnswerContinuation = continuation
                foreignStartRequest = request
            }
        } onCancel: {
            Task { @MainActor in
                // Nur die eigene Frage schließen: Eine neuere darf ein später eintreffender Abbruch nicht treffen.
                guard self.foreignStartRequest?.id == requestID else { return }
                self.resolveForeignStartRequest(confirmed: false)
            }
        }
    }

    /// Antwort der Nutzerin auf den Hinweis. „Abbrechen" beendet den Player ohne Sperre und ohne zu
    /// laden — wie bei B-859. Eine späte Antwort auf eine alte Frage (`id`) bleibt wirkungslos.
    public func answerForeignStartRequest(id: UUID, confirmed: Bool) {
        guard foreignStartRequest?.id == id else { return }
        resolveForeignStartRequest(confirmed: confirmed)
        if !confirmed { attachedDependencies.onDismissRequested() }
    }

    /// Schließt den Hinweis, ohne den Player zu schließen (Abbau, Abbruch des Ladeversuchs).
    func resolveForeignStartRequest(confirmed: Bool) {
        foreignStartRequest = nil
        let continuation = foreignAnswerContinuation
        foreignAnswerContinuation = nil
        continuation?.resume(returning: confirmed)
    }

    /// Übernimmt die Sperre des laufenden Versuchs, wenn der neue dieselbe Quelle über das Netz
    /// spielt. `transfer()` verbraucht den alten Besitz: Dessen späte Freigabe ist danach
    /// wirkungslos, der Zähler des Coordinators bleibt bei eins.
    ///
    /// **Vor jedem `await` und vor dem Abbau der alten Engine aufrufen:** Die alte Sperre endet erst,
    /// wenn der alte Versuch ausläuft — nach dem Abbau, den `prepareForNewPlaybackAttempt` auslöst.
    /// Ohne Übernahme ließe jedes Umschalten (Live-Zap mit Neuaufbau, nächste Folge) die Quelle kurz
    /// frei, und ein Download liefe an.
    func adoptPlaybackHoldForNewAttempt() -> DownloadLeaseHandle? {
        guard activeResumeSession == nil, currentItem.localDownloadID == nil,
              let held = activePlaybackLease, let heldSource = held.holdSourceID,
              heldSource == source?.id else {
            attemptConnectionLimit = .unknown
            return nil
        }
        return held.transfer()
    }

    /// Ohne Vorgabewert für die Header (B-893): Jede Aufrufstelle muss entscheiden, ob der Sender
    /// Header trägt — ein stilles `nil` ließe einen Wiederaufbau ohne sie laufen.
    func playbackMediaItem(for url: URL, requestHints: StreamRequestHints?) -> MediaItem {
        MediaItem(
            id: currentItem.streamID,
            title: currentItem.title,
            url: url,
            streamType: EngineRouter().streamType(for: url),
            kind: currentItem.kind.mediaKind,
            audioMemoryKey: SeriesAudioTrackMemory.key(
                sourceID: currentItem.sourceID,
                seriesTitle: currentItem.seriesTitle
            ),
            requestHints: requestHints,
            archiveSegmentDuration: archivePlayback?.segment.duration,
            expectedDuration: expectedPlaybackDuration()
        )
    }

    /// **Die Soll-Laufzeit des aktuellen Titels** (B-930 V1.2) — nur für das Ende-Urteil der Engine,
    /// nie für Anzeige oder Fortsetzpunkt (U4). Folgen tragen sie aus `get_series_info` im Item, Filme
    /// stehen im Anbieter-Cache; Live hat keine. Die TMDB-Laufzeit entfällt: Die App spricht kein TMDB
    /// mehr (ADR 0006), und die Laufzeit aus TheTVDB steht nirgends im Modell.
    func expectedPlaybackDuration() -> TimeInterval? {
        guard currentItem.kind != .live else { return nil }
        if let seconds = currentItem.expectedDurationSeconds, seconds > 0 { return TimeInterval(seconds) }
        guard currentItem.kind == .vod, let sourceID = currentItem.sourceID,
              let container = dependencies?.modelContainer else { return nil }
        return ProviderDetailDuration.seconds(in: container, sourceID: sourceID, streamID: currentItem.streamID)
    }

    /// `start`: Ein Fehler setzt die Phase nur, solange die Freigabe (und bei Serien die Bindung) des Starts
    /// gilt (B-907, B-931).
    func resolvePlaybackURL(
        start: PlaybackStartMark
    ) async -> (stream: ResolvedStream?, lease: DownloadLeaseHandle?) {
        let local = await acquireLocalFileURL()
        // Eine lokale Datei trägt nie Anfrage-Header.
        if let localURL = local.url { return (ResolvedStream(url: localURL), local.lease) }
        guard let source else {
            if isCurrentStart(start) { phase = .failed(.localFileMissing) }
            return (nil, local.lease)
        }
        if let archive = archivePlayback { return (await resolveArchiveStream(archive, source: source), local.lease) }
        do {
            let stream = try await attachedDependencies.resolvePlaybackURL(currentItem, source)
            return (stream, local.lease)
        } catch let error as ResolveError {
            if isCurrentStart(start) { phase = .failed(.resolve(error)) }
            return (nil, local.lease)
        } catch {
            if isCurrentStart(start) { phase = .failed(.addressUnavailable) }
            return (nil, local.lease)
        }
    }
    func acquireLocalFileURL() async -> (url: URL?, lease: DownloadLeaseHandle?) {
        guard let downloadID = currentItem.localDownloadID else { return (nil, nil) }
        guard case let .acquired(url) = await downloadFileLeasing.acquirePlaybackLease(downloadID) else {
            return (nil, nil)
        }
        let controller = downloadFileLeasing
        return (url, DownloadLeaseHandle(downloadID: downloadID) {
            await controller.releasePlaybackLease(downloadID)
        })
    }

    func persistFinalProgress(of attemptItem: PlayableItem, engine: any PlaybackEngine, attemptID: Int) async {
        guard attemptItem.kind != .live,
              let sourceID = attemptItem.sourceID,
              canCaptureProgress(of: engine, attemptID: attemptID) else { return }
        await WatchProgressWriter.write(
            time: engine.progressEvidenceTime, container: modelContainer,
            item: attemptItem, sourceID: sourceID, rounds: filmRounds
        )
    }

    public func retryPlayback() {
        guard !isDisplaced else { return }
        endEpisodeAttempt()
        if PlaybackRestoreRetryPolicy.shouldResolveFreshEngine(
            isRestoring: activeResumeSession != nil
        ) {
            activeResumeSession = nil
        }
        Task {
            if let sourceID = source?.id {
                await Self.sharedResolver.invalidateCache(sourceID: sourceID)
            }
            guard !isDisplaced else { return }
            resolveAttempt += 1
        }
    }
}
