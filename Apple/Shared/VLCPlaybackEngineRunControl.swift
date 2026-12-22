import Foundation
import IPTVModels
import IPTVPlayback
import VLCKit

// B-930 D2-3: Die Verhaltensdeltas von VLCKit 4 — Lauf-Zustand, Takt und Belege. Seit D2-3b entscheidet das
// Lauf-Gate (`PlaybackRunGate`), ob ein Lauf etwas bewirken darf; hier wird gelesen, gemessen und gemeldet.
// Jede Schreibstelle dieser Datei fragt das Gate (`permits`) oder gibt ihre Messung an das Gate weiter.

/// Alles, was nur dem **laufenden Wiedergabelauf** gehört und das Gate nicht selbst führt. Ein neuer Titel
/// (`load`) beginnt mit einem leeren Wert; Neuansatz, Replay und Medienwechsel setzen nur die Felder zurück,
/// die an einem Lauf hängen (`beginRun`).
struct VLCRunControl {
    var clock = CrediblePlaybackClock()
    var trackRestore = TrackRestorePlan()
    var stallEvidence = StallEvidenceTracker()

    /// `opening` oder `playing` ist in diesem Lauf eingetroffen (V3.4, Frist der verlorenen Ereignisse).
    var sawOpeningOrPlaying = false
    var startUptime: TimeInterval = 0
    /// Zählerstände beim Beginn des Laufs: Ein Wiederholungslauf desselben Mediums (Replay) zählt nur,
    /// was **danach** dazukommt.
    var picturesBaseline = 0
    var playedAudioBaseline = 0
    var readBytesBaseline = 0
    /// B-930 D2-4: Basis der verlorenen und dekodierten Bilder (Bildbeweis der Übernahme).
    var lostPicturesBaseline = 0
    var decodedVideoBaseline = 0
    /// Zählerstände der letzten Ablesung — daran erkennt `makeReading`, ob Bild oder Ton gewachsen sind.
    var lastPictures = 0
    var lastAudio = 0
    /// Zuletzt gelesene Relativposition (bei TS ein Byte-Anteil) — nur ohne offenen Sprung gemerkt.
    var rawPosition: Double?
    /// **Der bestätigte Stand** (Plan Abschnitt 3): nur aus VLC, nur im bestätigten Lauf und nur ohne offenen
    /// oder unbestätigten Sprung. Einzige Quelle für Ende-Urteil, Ansatzstelle und Fortschrittsbeleg.
    var confirmedSeconds: TimeInterval?
    var confirmedFraction: Double?
    /// Letzte bestätigte Positionsproben (Uptime, Anteil) — daraus kommt `oldRate` der TS-Landeregel.
    var confirmedFractionSamples: [(uptime: TimeInterval, fraction: Double)] = []
    /// Folge-Epoche nach einem Neuansatz (V1.3).
    var followUp: RunEndFacts.FollowUp?
    /// Zuletzt beim Spielen gelesene Wahl von Tempo und Spuren — Bezug für einen Neuansatz, wenn der
    /// Player beim Ende die Spuren schon abgebaut hat. Nie aus Ereignissen gespeist (Async-Tabelle).
    var rememberedChoice: StallRestore?

    /// Beginn eines Laufs: alles, was am vorigen Lauf hing, geht weg.
    mutating func beginRun(
        uptime: TimeInterval, readBytes: Int, pictures: Int, playedAudio: Int, lostPictures: Int = 0, decodedVideo: Int = 0
    ) {
        sawOpeningOrPlaying = false
        startUptime = uptime
        lostPicturesBaseline = lostPictures
        decodedVideoBaseline = decodedVideo
        picturesBaseline = pictures
        playedAudioBaseline = playedAudio
        readBytesBaseline = readBytes
        lastPictures = pictures
        lastAudio = playedAudio
        rawPosition = nil
        confirmedSeconds = nil
        confirmedFraction = nil
        confirmedFractionSamples = []
        stallEvidence.reset()
    }

    /// Neues Medium auf derselben Instanz (Archiv-Anschluss, Übernahme): Uhr, Folge-Epoche und der
    /// Spurwunsch gehören dem alten Medium.
    mutating func resetForNewMedium() {
        clock.reset()
        followUp = nil
        trackRestore.disarm()
        rememberedChoice = nil
    }

    /// Tempo des alten Stands (Anteil je Sekunde) aus den letzten bestätigten Proben; `nil`, wenn zu wenig.
    var oldFractionRate: Double? {
        guard let first = confirmedFractionSamples.first, let last = confirmedFractionSamples.last else { return nil }
        let elapsed = last.uptime - first.uptime
        guard elapsed >= 1, last.fraction > first.fraction else { return nil }
        return (last.fraction - first.fraction) / elapsed
    }
}

/// Die Zähler eines Mediums, wie `VLCMedia.statistics` sie meldet (als `Int` gelesen).
struct RunStatistics {
    var readBytes = 0
    var displayedPictures = 0
    var playedAudioBuffers = 0
    var lostPictures = 0
    var decodedVideo = 0
}

extension VLCPlaybackEngine {
    // MARK: - Takt und Frist (an den Lauf des Gates gebunden)

    func stopRunTasks() {
        runTickTask?.cancel()
        runTickTask = nil
        missingEventTask?.cancel()
        missingEventTask = nil
    }

    /// Takt: 100 ms, solange der Lauf unbestätigt ist, sonst 500 ms (Plan Abschnitt 2). **Die Prüfung der
    /// Schreibstelle:** Jeder Durchlauf vergleicht den Lauf mit dem aktuellen des Gates (`RunID`), bevor er etwas
    /// ändert. Ein Abbruch oder ein Fehler des Taktes setzt nie Zustand.
    func startTick(for runID: PlaybackRunGate.RunID) {
        runTickTask?.cancel()
        runTickTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                // 100 ms, solange der Lauf unbestätigt ist oder das Gate auf die Bildfreigabe wartet (Weg 23, N7).
                let relaxed = self?.gate.phase == .confirmed && self?.gate.awaitsPictureRelease == false
                let interval: Duration = relaxed ? .milliseconds(500) : .milliseconds(100)
                try? await Task.sleep(for: interval)
                guard !Task.isCancelled, let self, self.gate.current == runID, self.player != nil else { return }
                self.runTick(for: runID)
            }
        }
    }

    func startMissingEventDeadline(for runID: PlaybackRunGate.RunID) {
        missingEventTask?.cancel()
        missingEventTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(MissingEventRecovery.deadline))
            guard !Task.isCancelled, let self, self.gate.current == runID else { return }
            self.recoverMissingEvents(for: runID)
        }
    }

    /// Der regelmäßige Takt: Uhr festhalten, Beleg melden, Sprung auflösen, Spuren nachsetzen. **Je Wirkung
    /// eine Frage an das Gate** (Weg 17).
    func runTick(for runID: PlaybackRunGate.RunID) {
        guard gate.current == runID, gate.isRunning else { return }
        if gate.permits(.clockSample, for: runID) { sampleCredibleClock() }
        resolveSeek(for: runID)
        reportEvidence(for: runID)
        if gate.permits(.rememberConfirmedState, for: runID) { rememberChoiceWhilePlaying() }
        if gate.permits(.restoreTrackPlan, for: runID) { applyTrackRestoreStep() }
    }

    // MARK: - Messen

    /// Zählerstände des aktiven Mediums. Die Statistik hängt am Medienobjekt dieses Laufs.
    func currentStatistics() -> RunStatistics {
        guard let stats = activeVLCMedia?.statistics else { return RunStatistics() }
        return RunStatistics(
            readBytes: Int(truncatingIfNeeded: stats.readBytes),
            displayedPictures: Int(truncatingIfNeeded: stats.displayedPictures),
            playedAudioBuffers: Int(truncatingIfNeeded: stats.playedAudioBuffers),
            lostPictures: Int(truncatingIfNeeded: stats.lostPictures),
            decodedVideo: Int(truncatingIfNeeded: stats.decodedVideo)
        )
    }

    /// Uhr und Position festhalten, **solange der Player spielt**: Nach dem ersten `Stopping` setzt VLC
    /// Zeit und Position zurück, und ein solcher Wert darf nie als „letzter Stand" gelten. Der Aufrufer hat
    /// `permits(.clockSample)` gefragt. Hier liegen auch die Schreibzugriffe, die früher im Getter standen.
    func sampleCredibleClock(recordsPosition: Bool = true) {
        // Im frühen Halt gibt es keine Probe: Die Uhr läuft dort womöglich schon wieder oder noch weiter, und jede Probe
        // schriebe die vorlaufende Zeit als Stand. Das gilt für Takt, Rohereignis und Veröffentlichung gleichermaßen — die Schreibstelle fragt.
        guard recordsPosition, !gate.holdsPositionWrites, let player, player.state == .playing else { return }
        let uptime = ProcessInfo.processInfo.systemUptime
        _ = run.clock.observe(
            timeMs: Int(player.time.intValue), lengthMs: Int(player.media?.length.intValue ?? 0),
            seekPending: gate.seek.stand == .pending, uptime: uptime, rateFactor: playbackRate.factor
        )
        guard gate.seek.hasConfirmedLocation else { return }
        let fraction = player.position
        if fraction.isFinite, fraction >= 0, fraction <= 1.01 { run.rawPosition = fraction }
        // Die Ersatzuhr folgt der echten, solange sie brauchbar ist (B-509).
        if let probe = peekVLCClock(), probe.usable, gate.rawPlaying, wallClockMayAnchor {
            wallClockBase = probe.time.position
            wallClockAnchor = Date()
        }
    }

    /// Die rohe VLC-Zeit in Sekunden — der Wert, den VLC beim Neuansatz noch zeigt (Endstand des alten
    /// Laufs). `nil`, wenn VLC nichts Brauchbares meldet.
    func rawVLCClockSeconds() -> TimeInterval? {
        guard let player else { return nil }
        let milliseconds = Int(player.time.intValue)
        return milliseconds >= 0 ? TimeInterval(milliseconds) / 1_000 : nil
    }

    // MARK: - Beleg (Plan Abschnitt 2)

    /// Eine Ablesung: Zuwachs seit Laufbeginn, belegte Uhr, bestätigte Stelle. Das Gate urteilt.
    func makeReading(timestamped: Bool = true, withPosition: Bool = true) -> PlaybackRunGate.Reading {
        let statistics = currentStatistics()
        let pictureGain = StallEvidence.gain(previous: run.picturesBaseline, current: statistics.displayedPictures)
        let audioGain = StallEvidence.gain(previous: run.playedAudioBaseline, current: statistics.playedAudioBuffers)
        let bytesGain = StallEvidence.gain(previous: run.readBytesBaseline, current: statistics.readBytes)
        let outputGrew = statistics.displayedPictures != run.lastPictures || statistics.playedAudioBuffers != run.lastAudio
        run.lastPictures = statistics.displayedPictures
        run.lastAudio = statistics.playedAudioBuffers
        let proven = run.clock.provenTime
        var location: RunLocation?
        if withPosition, gate.seek.hasConfirmedLocation {
            if let proven { location = .seconds(proven) } else if let fraction = run.rawPosition { location = .fraction(fraction) }
        }
        let evidence = StartEvidence.Reading(
            displayedPicturesGain: pictureGain, audioGain: audioGain, readBytesGain: bytesGain, clockProven: proven != nil
        )
        // D2-4 (K3): Eine **echte, zeitgestempelte** Statistikprobe — nur sie kann den Bildbeweis der Übernahme speisen.
        return PlaybackRunGate.Reading(
            evidence: evidence, location: location, outputGrew: outputGrew, picture: pictureExpectation,
            uptime: timestamped ? ProcessInfo.processInfo.systemUptime : nil,
            lostPicturesGain: StallEvidence.gain(previous: run.lostPicturesBaseline, current: statistics.lostPictures),
            decodedVideoGain: StallEvidence.gain(previous: run.decodedVideoBaseline, current: statistics.decodedVideo)
        )
    }

    func reportEvidence(for runID: PlaybackRunGate.RunID, timestamped: Bool = true, withPosition: Bool = true) {
        guard gate.permits(.clockSample, for: runID) else { return }
        let reading = makeReading(timestamped: timestamped, withPosition: withPosition)
        execute(gate.noteEvidence(reading, for: runID), VLCOrderContext(recordsPosition: withPosition))
    }

    /// `.rememberConfirmedState`: der bestätigte Stand (Sekunden und Anteil), nur aus VLC.
    func rememberConfirmedState() {
        if let seconds = run.clock.lastCredibleTime { run.confirmedSeconds = seconds }
        if let fraction = run.rawPosition {
            run.confirmedFraction = fraction
            run.confirmedFractionSamples.append((ProcessInfo.processInfo.systemUptime, fraction))
            if run.confirmedFractionSamples.count > 8 { run.confirmedFractionSamples.removeFirst() }
        }
    }

    // MARK: - Verlorene Ereignisse (V3.4, M5b)

    /// Kommt 2 s nach dem eigenen Start weder `opening` noch `playing`, liest die Engine Player-Zustand,
    /// Medienbindung und Zählerzuwachs. Das Gate verarbeitet den Befund als geordneten Übergang (G9) und
    /// erlaubt ihn nur in `opening` und nur für den eigenen Lauf.
    func recoverMissingEvents(for runID: PlaybackRunGate.RunID) {
        guard gate.current == runID, let player else { return }
        guard !run.sawOpeningOrPlaying,
              ProcessInfo.processInfo.systemUptime - run.startUptime >= MissingEventRecovery.deadline else { return }
        let statistics = currentStatistics()
        let finding = PlaybackRunGate.SynthesisFinding(
            playerState: Self.observedState(player.state),
            mediaIsBound: activeVLCMedia != nil && player.media === activeVLCMedia,
            readBytesGain: StallEvidence.gain(previous: run.readBytesBaseline, current: statistics.readBytes),
            displayedPicturesGain: StallEvidence.gain(previous: run.picturesBaseline, current: statistics.displayedPictures),
            audioGain: StallEvidence.gain(previous: run.playedAudioBaseline, current: statistics.playedAudioBuffers)
        )
        let orders = gate.synthesizeOpening(finding, for: runID)
        if orders.isEmpty {
            Self.stateLogger.info("vlc-raw missing=noEvidence gen=\(self.loadGeneration, privacy: .public)")
            return
        }
        Self.stateLogger.info("vlc-raw synthesized=playing gen=\(self.loadGeneration, privacy: .public)")
        run.sawOpeningOrPlaying = true
        execute(orders)
    }

    private static func observedState(_ state: VLCMediaPlayerState) -> MissingEventRecovery.ObservedState {
        switch state {
        case .opening: .opening
        case .playing: .playing
        case .paused: .paused
        case .stopping: .stopping
        case .stopped: .stopped
        case .error: .error
        default: .nothingSpecial
        }
    }

    // MARK: - Sprung (V3.6, Plan Abschnitt 3)

    /// `.beginSeekTask`: legt die Engine-Seite des Sprungs an, den das Gate gerade ausgegeben hat.
    func beginSeekTask() {
        guard let planned = plannedSeek else { return }
        plannedSeek = nil
        let statistics = currentStatistics()
        let task = SeekTask(
            id: gate.seek.id, kind: planned.kind, clockAtIssue: planned.clockAtIssue,
            positionAtIssue: planned.positionAtIssue ?? player?.position ?? 0,
            picturesAtIssue: statistics.displayedPictures, audioAtIssue: statistics.playedAudioBuffers,
            issuedAtUptime: ProcessInfo.processInfo.systemUptime, oldRate: run.oldFractionRate
        )
        seekTask = task
        unconfirmedSeek = nil
        if case .seconds(let target) = planned.kind {
            pendingSeek = PendingSeek(
                target: target, vlcPositionAtIssue: planned.clockAtIssue, issuedAtUptime: task.issuedAtUptime
            )
        } else {
            pendingSeek = nil
        }
    }

    /// `.endSeekTask`: gelandet, unbestätigt oder ersetzt. Bleibt der Ort unbestätigt, hält die Engine, was zur
    /// Wiedergewinnung nötig ist; eine Landung des automatischen Neuansatz-Sprungs belegt den Folgelauf (G2).
    func endSeekTask() {
        if let task = seekTask {
            if gate.seek.stand == .landed, followUpSeekID == task.id, run.followUp != nil {
                run.followUp?.landingProven = true
                run.followUp?.landingSeekID = task.id
            }
            if gate.seek.stand == .unconfirmed {
                unconfirmedSeek = UnconfirmedSeek(
                    id: task.id, picturesAtIssue: task.picturesAtIssue, audioAtIssue: task.audioAtIssue
                )
            }
        }
        seekTask = nil
        pendingSeek = nil
    }

    /// `.rebaseClock`: mit Erwartung nur für einen Sekundensprung (die Landestelle); sonst ohne (U4: bei TS gibt
    /// es kein Sekundenziel, und nach einem unbestätigten Sprung ist unbekannt, wo VLC steht).
    func rebaseClock(withExpectation: Bool) {
        if withExpectation, let task = seekTask, case .seconds(let target) = task.kind {
            run.clock.rebase(expectedStart: target, vlcTimeAtRebase: rawVLCClockSeconds())
        } else {
            run.clock.rebaseWithoutExpectation()
        }
    }

    /// Löst den offenen Sprung auf **rohen** VLC-Werten auf (die glaubwürdige Uhr verwirft bei anhängigem
    /// Sprung jede Probe): Sekunden über `evaluate`, Anteil bei TS über `evaluateFraction`, ohne Videospur
    /// über `evaluateAudio`. Das Gate bindet Lauf und Sprung-ID; ein Rücklauf eines ersetzten Sprungs ergibt nichts.
    func resolveSeek(for runID: PlaybackRunGate.RunID) {
        let statistics = currentStatistics()
        if var task = seekTask, task.id == gate.seek.id, gate.seek.stand == .pending {
            let elapsed = ProcessInfo.processInfo.systemUptime - task.issuedAtUptime
            let hasVideo = !(player?.videoTracks.isEmpty ?? true)
            let pictureGain = StallEvidence.gain(previous: task.picturesAtIssue, current: statistics.displayedPictures)
            let audioGain = StallEvidence.gain(previous: task.audioAtIssue, current: statistics.playedAudioBuffers)
            let verdict: SeekLandingRule.Verdict
            switch task.kind {
            case .seconds(let target):
                let clock = rawVLCClockSeconds()
                if let clock { task.clockSamples.append(.init(elapsed: elapsed, clock: clock)) }
                task.clockSamples = Array(task.clockSamples.suffix(6))
                verdict = hasVideo
                    ? SeekLandingRule.evaluate(
                        target: target, clockAtIssue: task.clockAtIssue, displayedPicturesGain: pictureGain,
                        clock: clock, elapsed: elapsed, rateFactor: playbackRate.factor
                    )
                    : SeekLandingRule.evaluateAudio(
                        target: target, clockAtIssue: task.clockAtIssue, audioGain: audioGain,
                        samples: task.clockSamples, elapsed: elapsed, rateFactor: playbackRate.factor
                    )
            case .fraction(let target):
                if let position = player?.position, position.isFinite {
                    task.fractionSamples.append(.init(elapsed: elapsed, position: position))
                }
                task.fractionSamples = Array(task.fractionSamples.suffix(6))
                verdict = SeekLandingRule.evaluateFraction(
                    target: target, positionAtIssue: task.positionAtIssue, oldRate: task.oldRate,
                    samples: task.fractionSamples, displayedPicturesGain: hasVideo ? pictureGain : audioGain,
                    elapsed: elapsed
                )
            }
            seekTask = task
            Self.stateLogger.info(
                "vlc-seek-settle gen=\(self.loadGeneration, privacy: .public) verdict=\(String(describing: verdict), privacy: .public)"
            )
            execute(gate.settleSeek(SeekStand.Reading(rule: verdict), seekID: task.id, for: runID))
        } else if let open = unconfirmedSeek, open.id == gate.seek.id, gate.seek.stand == .unconfirmed {
            let hasVideo = !(player?.videoTracks.isEmpty ?? true)
            let evidence = SeekStand.RecoveryEvidence(
                hasVideo: hasVideo,
                displayedPicturesGain: StallEvidence.gain(previous: open.picturesAtIssue, current: statistics.displayedPictures),
                audioGain: StallEvidence.gain(previous: open.audioAtIssue, current: statistics.playedAudioBuffers),
                clockProven: run.clock.provenTime != nil
            )
            execute(gate.recoverLocation(evidence, seekID: open.id, for: runID))
            if gate.seek.stand != .unconfirmed { unconfirmedSeek = nil }
        }
    }

    // MARK: - Spur-Wiederherstellung (Async-Tabelle „Spuren")

    /// Ein Schritt des `TrackRestorePlan` mit der **jetzt** gelesenen Liste. Ausgelöst von `Playing`,
    /// einer geänderten Spurliste und dem Takt — nie von einer gemerkten Wahl. Der Aufrufer hat das Gate gefragt.
    func applyTrackRestoreStep() {
        guard run.trackRestore.isArmed, let player else { return }
        let actions = run.trackRestore.step(
            epoch: gate.activeEpoch,
            availableAudio: audioTracks.map(\.id), availableSubtitles: subtitleTracks.map(\.id),
            selectedAudio: currentAudioSelection, selectedSubtitle: currentSubtitleSelection
        )
        for action in actions {
            switch action {
            case .selectAudio(let id): selectTrack(id: id, in: player.audioTracks, type: .audio, on: player)
            case .selectSubtitle(let id): selectTrack(id: id, in: player.textTracks, type: .text, on: player)
            case .deselectSubtitles: player.deselectAllTextTracks()
            }
        }
    }

    /// Die Wahl beim Spielen merken — **nur im Takt**, nie aus Spur-Ereignissen: Bei `Stopping` meldet VLC
    /// `trackSelected` (leer) und `trackRemoved` des alten Mediums, und das sähe aus wie „abgewählt". Eine
    /// wartende Wiederherstellung wird dabei **nicht** mit der Vorgabespur des Ersatzplayers überschrieben (L14).
    private func rememberChoiceWhilePlaying() {
        guard let player, player.state == .playing, state == .playing, !run.trackRestore.isArmed,
              pendingStallRestore == nil else { return }
        let audio = currentAudioSelection
        run.rememberedChoice = StallRestore(
            rate: playbackRate,
            audio: audio == .unknown ? (run.rememberedChoice?.audio ?? .unknown) : audio,
            subtitle: currentSubtitleSelection
        )
    }
}
