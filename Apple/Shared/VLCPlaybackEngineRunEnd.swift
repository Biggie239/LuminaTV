import Foundation
import IPTVModels
import IPTVPlayback
import VLCKit

// B-930 D2-3: Das Ende eines Wiedergabelaufs (V1). Unter VLCKit 4 ist ein unaufgefordertes `Stopping`
// nur das Ende des *Laufs* — ob der Titel fertig war, urteilt `PlaybackEndDecision.decideRunEnd`.
// D2-3b: Das Gate führt Lauf, Urteil und Budget; ein einziger Neuansatz-Weg (`restartRun`) bedient Lauf-Ende
// und Stillstand (Plan Abschnitt 6).

extension VLCPlaybackEngine {
    // MARK: - Abbild und Fakten

    /// Die Fakten des beendeten Laufs — aus dem **bestätigten Stand**, nie aus der Uhr direkt.
    private func runEndFacts(for media: MediaItem) -> RunEndFacts {
        let ownLength = ownLengthSeconds()
        var openSeek: RunLocation?
        if gate.seek.stand == .pending, let task = seekTask {
            switch task.kind {
            case .seconds(let target): openSeek = .seconds(target)
            case .fraction(let fraction): openSeek = .fraction(fraction)
            }
        }
        return RunEndFacts(
            kind: media.kind,
            isArchive: media.archiveSegmentDuration != nil,
            // Reihenfolge der Quellen (V1.2): die eigene Länge von VLC, sonst die Fremdlaufzeit.
            expectedDuration: ownLength ?? media.expectedDuration,
            ownLength: ownLength,
            lastCredibleTime: run.confirmedSeconds,
            lastPosition: run.confirmedFraction,
            retriesWithoutProgress: gate.budget.used,
            followUp: run.followUp,
            seekUnconfirmed: gate.seek.stand == .unconfirmed,
            openSeek: openSeek,
            currentSeekID: gate.seek.id
        )
    }

    /// Das unveränderliche Abbild des alten Laufs für die Ansatzstelle (G8): vor dem Verwerfen von Sprung und Uhr.
    func currentSnapshot() -> RestartPoint.Snapshot {
        var openSeek: RestartPoint.OpenSeek?
        if gate.seek.stand == .pending, let task = seekTask {
            switch task.kind {
            case .seconds(let target): openSeek = .init(location: .seconds(target))
            case .fraction(let fraction): openSeek = .init(location: .fraction(fraction))
            }
        }
        let ownLength = ownLengthSeconds()
        return RestartPoint.Snapshot(
            confirmedSeconds: run.confirmedSeconds, confirmedFraction: run.confirmedFraction, openSeek: openSeek,
            ownLength: ownLength, expectedDuration: ownLength ?? currentMedia?.expectedDuration
        )
    }

    func ownLengthSeconds() -> TimeInterval? {
        let milliseconds = Int(player?.media?.length.intValue ?? 0)
        return milliseconds > 0 ? TimeInterval(milliseconds) / 1_000 : nil
    }

    // MARK: - Lauf-Ende (V1)

    /// `.evaluateRunEnd`: Der Übersetzer hat den Lauf der aktuellen Epoche als unaufgefordert beendet gemeldet —
    /// **einmal je Epoche**. **Sofort**, vor jedem weiteren Takt, nimmt die Engine das Abbild auf (Fakten und
    /// Ansatzstelle samt `currentSeekID` und `landingSeekID`); danach urteilt `decideRunEnd` und das Gate
    /// schließt ab (`concludeRunEnd`) oder setzt neu an (`requestRetry(.runEnded)`).
    func evaluateRunEnd() {
        guard let runID = gate.current else { return }
        guard let media = currentMedia, !media.url.isFileURL else {
            // Eine geladene Datei kann nicht versiegen und nicht abreißen: Ihr Ende ist das Ende.
            execute(gate.concludeRunEnd(.ended, for: runID))
            return
        }
        let facts = runEndFacts(for: media)
        let snapshot = currentSnapshot()
        let verdict = PlaybackEndDecision.decideRunEnd(facts)
        Self.stateLogger.info(
            """
            vlc-run-end gen=\(self.loadGeneration, privacy: .public) verdict=\(String(describing: verdict), privacy: .public) \
            retries=\(facts.retriesWithoutProgress, privacy: .public) followUp=\(facts.followUp != nil, privacy: .public)
            """
        )
        switch verdict {
        case .ended:
            execute(gate.concludeRunEnd(.ended, for: runID))
        case .failed:
            execute(gate.concludeRunEnd(.failed, for: runID), VLCOrderContext(failure: .providerSilent))
        case .retry:
            restartRun(cause: .runEnded, snapshot: snapshot, for: runID)
        }
    }

    // MARK: - Stillstand (V3.5, Plan Abschnitt 5)

    /// Einmal je Sekunde. **Urteil allein `StallEvidenceTracker == .stalled`**; `.undecided` und `.progressing`
    /// tun nichts und verbrauchen nichts. Eignung („dieses Medium lief je bestätigt", kein Pausenwunsch, kein
    /// offener Sprung) fragt das Gate (`stallJudgement`) — nicht der veröffentlichte Zustand.
    func checkForStall(for runID: PlaybackRunGate.RunID) {
        guard gate.current == runID, player != nil else { return }
        let eligible = gate.permits(.stallJudgement, for: runID)
        let statistics = currentStatistics()
        let verdict = run.stallEvidence.observe(
            readBytes: statistics.readBytes, displayedPictures: statistics.displayedPictures,
            nowUptime: ProcessInfo.processInfo.systemUptime, wantsPlayback: eligible
        )
        guard eligible, verdict == .stalled else { return }
        restartRun(cause: .stalled(verdict), snapshot: currentSnapshot(), for: runID)
    }

    // MARK: - Ein Neuansatz-Weg (Plan Abschnitt 6)

    /// `retryRun` und `recoverFromStall` sind eine Funktion: Das Gate verbraucht synchron das Budget, beginnt eine
    /// neue Epoche und ersetzt den alten Lauf — oder gibt auf. Die Ansatzstelle kommt aus der reinen Funktion
    /// `RestartPoint.plan` über das Abbild.
    ///
    /// Async-Pflicht: Der Aufruf kommt synchron aus dem Empfang eines Ereignisses oder dem Stillstandstakt des
    /// **aktuellen** Laufs; `requestRetry` gibt für einen ersetzten Lauf `.refused` zurück, bevor etwas geschrieben wird.
    #if DEBUG
    /// Benannter Testzugang (K7): Die App löst den Neuansatz einer Übernahme regulär nicht aus (`decideRunEnd` liefert für
    /// das Archiv `.ended`, die Stillstandswache läuft nur für `.onDemand`). Er geht denselben Weg wie die Wache:
    /// Das Gate urteilt, nur der Anlass kommt von außen.
    func forceRetryForTesting(_ cause: PlaybackRunGate.RetryCause = .stalled(.stalled)) {
        guard let current = gate.current else { return }
        restartRun(cause: cause, snapshot: currentSnapshot(), for: current)
    }
    #endif

    /// - Returns: `true`, wenn ein neuer Lauf begann. `false` bei Ablehnung oder Aufgabe (der Aufrufer des Neuöffnens braucht die Antwort
    ///   für den Ausweg des Gates).
    @discardableResult
    func restartRun(cause: PlaybackRunGate.RetryCause, snapshot: RestartPoint.Snapshot, for runID: PlaybackRunGate.RunID) -> Bool {
        guard currentMedia != nil else { return false }
        let restore = pendingStallRestore ?? run.rememberedChoice ?? StallRestore(
            rate: playbackRate, audio: currentAudioSelection, subtitle: currentSubtitleSelection
        )
        switch gate.requestRetry(cause: cause, snapshot: snapshot, for: runID) {
        case .refused:
            // Nicht still: Ein abgelehnter Neuansatz (Halt, Sprung, ersetzter Lauf) bleibt im Protokoll sichtbar.
            Self.stateLogger.info("vlc-run-retry refused gen=\(self.loadGeneration, privacy: .public)")
            return false
        case .giveUp(let orders):
            execute(orders, VLCOrderContext(failure: .providerSilent))
            return false
        case .go(let started, let plan):
            Self.stateLogger.info(
                "vlc-run-retry gen=\(self.loadGeneration, privacy: .public) jump=\(String(describing: plan.jump), privacy: .public)"
            )
            // Das Wiederherstellungsabbild steht ab jetzt: Eine Bedienung im Warten auf den Abbau führt es nach.
            pendingStallRestore = restore
            let begin: @MainActor () -> Void = { [self] in
                beginRestartedRun(started, plan: plan, cause: cause, snapshot: snapshot)
            }
            // Das Neuöffnen von Live (D2-4b) beginnt erst, wenn der alte Player belegt geschlossen ist.
            if cause == .heldResume, let old = player {
                awaitClosed(old, thenOpen: started.runID, begin)
            } else {
                begin()
            }
            return true
        }
    }

    /// Der neue Lauf eines Neuansatzes: Uhr, Sprachvorgabe, Ansatzstelle, dann die Aufträge des Gates.
    private func beginRestartedRun(
        _ started: PlaybackRunGate.Started, plan: RestartPoint.Plan, cause: PlaybackRunGate.RetryCause,
        snapshot: RestartPoint.Snapshot
    ) {
        guard let media = currentMedia else { return }
        // Die rohe Zeit, die VLC jetzt noch zeigt, gilt für die erste Probe des neuen Laufs als alter Endstand.
        run.clock.rebase(expectedStart: plan.displaySeconds ?? 0, vlcTimeAtRebase: rawVLCClockSeconds())
        // Das Neuöffnen eines frühen Halts (D2-4b, K4c) ist kein Fehlversuch: keine Folge-Epoche, und die Sprachvorgabe bleibt, wie sie war.
        let isHeldResume = cause == .heldResume
        if !isHeldResume { run.followUp = RunEndFacts.FollowUp(anchorTime: snapshot.confirmedSeconds) }
        followUpSeekID = plan.jump == .none ? nil : gate.seek.id
        // Die Sprachvorgabe darf eine gewählte Tonspur nicht überschreiben.
        if !isHeldResume { didApplyPreferredAudio = true }
        var startTime: TimeInterval?
        if case .seconds(let seconds) = plan.jump {
            startTime = seconds
            plannedSeek = PlannedSeek(kind: .seconds(seconds), clockAtIssue: 0, positionAtIssue: 0)
        }
        execute(started, reason: .retry, open: .fresh(media, startTime: startTime), snapshot: snapshot)
        // Anzeige und gespeicherter Fortschritt bleiben am Ziel, bis VLC dort wieder Bild liefert.
        wallClockBase = plan.displaySeconds ?? 0
    }
}
