import Foundation
import IPTVModels
import IPTVPlayback
import VLCKit

// B-930 D2-4b: Das Gegenmittel nach einem frühen Halt, **nur ausführend** (Plan 4.4, K5, K6, K7). Das Gate (`PlaybackRunGate`,
// `PlaybackRunGate+HeldResume.swift`) entscheidet, ob und wann; die Stelle kommt aus der reinen Funktion `HeldLocation.resolve`.
// Diese Datei friert ein, springt und öffnet neu — es gibt hier kein `mute`, kein `publish`, kein eigenes `play()`.
//
// Warum: Wird VLC vor der Reife des Laufs angehalten, läuft die VLC-Uhr im Halt weiter (M12a: 36/36). Nach dem Fortsetzen verwirft
// VLC fast jedes Bild als zu spät, und das Bild steht. Ein Sprung an die **vor** dem Anhalten eingefrorene Stelle setzt die Uhr
// zurück (M12c: 3/3, ohne neue Bereichsanfrage); echtes Live lädt neu (M12d).

/// Das beim Anhalten eingefrorene Abbild eines Halts (Rang 2 der Stellenregel) samt den Fakten für Rang 3.
struct HeldSnapshot {
    let snapshot: RestartPoint.Snapshot
    /// Bild- und Tonzuwachs dieses Laufs waren beim Einfrieren 0.
    let nothingPlayed: Bool
    /// Der Lauf ist der erste des Mediums (kein Neuansatz an einer Stelle).
    let isFirstRun: Bool
    /// Laufzeit beim Einfrieren (monotone Uhr seit Laufbeginn).
    let runAge: TimeInterval
    /// Die rohe VLC-Zeit beim Einfrieren — nur für die Diagnosezeile „Uhr läuft im Halt“, nie als Stelle.
    let rawClockSeconds: TimeInterval?
    /// Die Epoche des Halts, zu dem diese Stelle gehört (`gate.haltEpoch`): Eine Stelle einer früheren Epoche gilt nie.
    let haltEpoch: Int
}

/// Das Sprungziel eines Sprungs in einem Halt, gebunden an dessen Epoche.
struct HeldSeekTarget {
    let location: RunLocation
    let haltEpoch: Int
}

extension VLCPlaybackEngine {
    /// Die Stelle des **aktuellen** Halts; eine Stelle aus einem früheren Halt (der Halt endete ohne Verbrauch, etwa durch spontanes Weiterlaufen in
    /// einer offenen Phase) gilt nicht mehr.
    var currentHeldSnapshot: HeldSnapshot? {
        heldSnapshot.flatMap { $0.haltEpoch == gate.haltEpoch ? $0 : nil }
    }

    /// Ein Ergebnis der Diagnose „Uhr läuft im Halt“ (Festlegung 2): die rohe VLC-Zeit hat sich seit dem Einfrieren um mehr als das
    /// bewegt. Reine Diagnose, nie Auslöser.
    static let heldClockAdvanceThreshold: TimeInterval = 0.5

    // MARK: - Einfrieren (`.captureHeldLocation`)

    /// Friert die Stelle ein — **einmal je Halt** (K6a): Ein erneutes `pause()` unter gesetztem Wunsch oder ein erneutes Roh-`Playing`
    /// darf die saubere Haltestelle nicht mit der vorlaufenden Uhr überschreiben (B7). Gelöscht wird sie beim Fortsetzen
    /// (`discardHeld`) und mit dem Lauf (`endRunTasks`).
    func captureHeldLocation() {
        guard currentHeldSnapshot == nil else { return }
        let statistics = currentStatistics()
        let pictures = StallEvidence.gain(previous: run.picturesBaseline, current: statistics.displayedPictures)
        let audio = StallEvidence.gain(previous: run.playedAudioBaseline, current: statistics.playedAudioBuffers)
        heldSnapshot = HeldSnapshot(
            snapshot: currentSnapshot(), nothingPlayed: pictures == 0 && audio == 0,
            isFirstRun: gate.origin == .first,
            runAge: ProcessInfo.processInfo.systemUptime - run.startUptime, rawClockSeconds: rawVLCClockSeconds(), haltEpoch: gate.haltEpoch
        )
    }

    /// Der Halt endet: Stelle, Sprungziel dieses Halts und die Diagnose werden verbraucht.
    func discardHeld() {
        heldSnapshot = nil
        heldSeekTarget = nil
    }

    /// Ein Sprung des Nutzers im Halt (`seek(to:)`, `seekByArchivePromise`): Sein Ziel hat Vorrang vor der eingefrorenen Stelle (F6, K6c).
    /// Er ersetzt auch die Stelle für Stufe 3 (K7c). Nur in einem Halt, der eingefroren wurde.
    func noteSeekDuringHold(to target: RunLocation) {
        heldRemedyPoint = nil
        guard currentHeldSnapshot != nil else { return }
        heldSeekTarget = HeldSeekTarget(location: target, haltEpoch: gate.haltEpoch)
    }

    // MARK: - Sprung (`.resyncHeldPosition`)

    /// Springt an die Haltestelle, **unmittelbar vor `sendPlay`** — nach dem Vorbild von `rewindTakeoverToStart` und `seek`. Reihenfolge
    /// (K5): Stelle auflösen (reines Lesen), Sprung vom Gate erlauben lassen, im Archiv Übertragung entwerten und das Standbild nur
    /// außerhalb des offenen Anschlussfensters verwerfen, `plannedSeek` setzen (sonst bliebe der Sprung ewig `.pending`), Sprungfolge
    /// des Gates, Befehl, Ersatzuhr auf die Stelle.
    func resyncHeldPosition() {
        guard let current = gate.current else { return }
        let held = currentHeldSnapshot
        let target = heldSeekTarget.flatMap { $0.haltEpoch == gate.haltEpoch ? $0.location : nil }
        discardHeld()
        let length = ownLengthSeconds()
        let frozen = held?.snapshot ?? RestartPoint.Snapshot(
            ownLength: length, expectedDuration: length ?? currentMedia?.expectedDuration
        )
        let location = HeldLocation.resolve(HeldLocation.Input(
            seekTarget: target, frozen: frozen, nothingPlayed: held?.nothingPlayed ?? false,
            isFirstRun: held?.isFirstRun ?? false, runAge: held?.runAge
        ))
        noteHeldClockAdvance(held)
        // Die Restklasse (U6) springt nicht, nur Protokoll; die Erlaubnis und der Merker für Stufe 3 gehen mit (K7a).
        guard location != .none else { return skipHeldResync("noLocation", for: current) }
        let answer = gate.requestSeek(resyncingHeld: true)
        guard answer.allowed, let seekID = answer.seekID else { return skipHeldResync("refused", for: current) }
        invalidateArchiveTransfer(isSeek: true)
        // K5b: Ein offenes Anschlussfenster (nahtloser Medienwechsel) braucht sein Überbrückungs-Standbild noch.
        if seamlessSwitch == nil { resetArchiveFreezeFrame() }
        issueHeldSeek(to: location, orders: answer.orders, seekID: seekID, current: current, frozen: frozen)
        wallClockAnchor = wallClockMayAnchor ? Date() : nil
        heldResyncCount += 1
        Self.stateLogger.info(
            "vlc-held-resync gen=\(self.loadGeneration, privacy: .public) to=\(String(describing: location), privacy: .public)"
        )
    }

    private func skipHeldResync(_ reason: String, for run: PlaybackRunGate.RunID) {
        gate.cancelHeldResync(for: run)
        heldSkippedCount += 1
        Self.stateLogger.info("vlc-held-resync skipped=\(reason, privacy: .public) gen=\(self.loadGeneration, privacy: .public)")
    }

    /// Der Befehl des Sprungs samt Sprungfolge des Gates und Stelle für Stufe 3.
    private func issueHeldSeek(
        to location: HeldLocation.Result, orders: [PlaybackRunGate.Order], seekID: Int, current: PlaybackRunGate.RunID,
        frozen: RestartPoint.Snapshot
    ) {
        let clockAtIssue = rawVLCClockSeconds() ?? 0
        switch location {
        case .seconds(let seconds):
            plannedSeek = PlannedSeek(kind: .seconds(seconds), clockAtIssue: clockAtIssue, positionAtIssue: player?.position)
            execute(orders)
            // Wie `seek(to:)`: bei bekannter Länge beides setzen (M12c (b): `time` + `position` landet bei MP4 3/3).
            let lengthMs = Int(player?.media?.length.intValue ?? 0)
            if lengthMs > 0 { command(.position(seconds / (TimeInterval(lengthMs) / 1_000))) }
            command(.time(milliseconds: Int32(min(max((seconds * 1_000).rounded(), 0), Double(Int32.max)))))
            wallClockBase = seconds
            heldRemedyPoint = RestartPoint.Snapshot(confirmedSeconds: seconds, ownLength: frozen.ownLength, expectedDuration: frozen.expectedDuration)
        case .fraction(let fraction):
            plannedSeek = PlannedSeek(kind: .fraction(fraction), clockAtIssue: clockAtIssue, positionAtIssue: player?.position)
            execute(orders)
            command(.position(fraction))
            heldRemedyPoint = RestartPoint.Snapshot(confirmedFraction: fraction, ownLength: frozen.ownLength, expectedDuration: frozen.expectedDuration)
        case .runStart, .none:
            // `position = 0` mit sofortiger Landung (kein verlässliches Landesignal, wie beim Rücksprung der Übernahme); die Uhr
            // beginnt mit Erwartung 0 (K5c) — sonst würde eine nachlaufende Probe mit vorlaufender Uhr als Stand akzeptiert.
            execute(orders)
            command(.position(0))
            execute(gate.settleSeek(SeekStand.Reading(rule: .landed), seekID: seekID, for: current))
            run.clock.rebase(expectedStart: 0, vlcTimeAtRebase: rawVLCClockSeconds())
            wallClockBase = 0
            heldRemedyPoint = RestartPoint.Snapshot()
        }
    }

    /// Diagnose (Festlegung 2): Lief die rohe VLC-Uhr im Halt weiter? Sie sagt den Defekt voraus (36/36), löst aber nie etwas aus.
    func noteHeldClockAdvance(_ held: HeldSnapshot?) {
        guard let held, let before = held.rawClockSeconds, let now = rawVLCClockSeconds(),
              now - before > Self.heldClockAdvanceThreshold else { return }
        heldClockAdvancedCount += 1
        Self.stateLogger.info(
            "vlc-held-clock-advanced gen=\(self.loadGeneration, privacy: .public) seconds=\(now - before, privacy: .public)"
        )
    }

    // MARK: - Neu öffnen (`.reopenHeld`)

    /// Echtes Live nach frühem Halt (U5 a): Der Neuansatz **ohne Budget und ohne Folge-Epoche** (`RetryCause.heldResume`). Läuft am Ende
    /// der äußersten Auftragsfolge (`finishExecution`), wie `.restartStuckPicture`. Lehnt das Gate ab (Wunsch, ersetzter Lauf, Deckel),
    /// gilt sein Ausweg: Ein Play bleibt nie wirkungslos (K4b).
    func reopenHeldRun(for run: PlaybackRunGate.RunID) {
        discardHeld()
        if restartRun(cause: .heldResume, snapshot: RestartPoint.Snapshot(), for: run) {
            heldReopenCount += 1
            Self.stateLogger.info("vlc-held-reopen gen=\(self.loadGeneration, privacy: .public)")
        } else {
            Self.stateLogger.info("vlc-held-reopen refused gen=\(self.loadGeneration, privacy: .public)")
            execute(gate.heldReopenFallback(for: run))
        }
    }

    // MARK: - Neu öffnen erst nach belegtem Abbau

    /// Frist, bis zu der die Engine auf den belegten Abbau der alten Verbindung wartet. Läuft sie ab, öffnet sie trotzdem (Rückfall, im
    /// Protokoll sichtbar): Ein Live-Sender, der nie wieder kommt, ist schlimmer als eine überlappende Verbindung.
    static let heldReopenCloseDeadline: TimeInterval = 2

    /// Stoppt den alten Player und öffnet erst, wenn **er selbst `stopped` meldet**. `stop()` ist in 4.x asynchron (`stop_async`): Zwischen
    /// dem Aufruf und dem Ende der Eingabe steht die Anbieterverbindung noch, und ein sofort geöffneter neuer Player überlappte sie
    /// (Anbieter mit einem Stream je Zugang). Der Zustand `stopped` des Players ist der Beleg, dass seine Eingabe beendet und die Verbindung
    /// geschlossen ist; bei einem Stopp ohne Medienwechsel kommt er zuverlässig (M6 betraf nur den Wechsel auf `media = B`).
    /// Der Lauf ist im Gate schon der neue, jedes Ereignis des alten Players fällt am Stempel. Befehle gehen in der Wartezeit nicht an den
    /// sterbenden Player (`command`). Ein inzwischen ersetzter Lauf, ein `load` oder der Abbau verwerfen das Öffnen; eine späte Bestätigung
    /// öffnet dann nichts.
    func awaitClosed(_ old: VLCMediaPlayer, thenOpen run: PlaybackRunGate.RunID, _ open: @escaping @MainActor () -> Void) {
        heldReopenWait?.cancel()
        heldReopenWaitingFor = run
        heldReopenMute = false
        let delay = stopDelayForTesting
        if delay > 0 {
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(delay))
                self?.teardownCommand(on: old)
            }
        } else {
            teardownCommand(on: old)
        }
        heldReopenWait = Task { @MainActor [weak self] in
            let deadline = ProcessInfo.processInfo.systemUptime + delay + Self.heldReopenCloseDeadline
            while !Task.isCancelled, old.state != .stopped, ProcessInfo.processInfo.systemUptime < deadline {
                try? await Task.sleep(for: .milliseconds(20))
            }
            guard !Task.isCancelled, let self, self.heldReopenWaitingFor == run, self.gate.current == run else { return }
            let closed = old.state == .stopped
            Self.stateLogger.info(
                "vlc-held-reopen closed=\(closed, privacy: .public) gen=\(self.loadGeneration, privacy: .public)"
            )
            self.heldReopenWaitingFor = nil
            self.heldReopenWait = nil
            self.heldReopenOpenedCount += 1
            open()
        }
    }

    /// Das Warten auf den Abbau endet ohne Öffnen (neuer Titel, Abbau).
    func cancelHeldReopenWait() {
        heldReopenWait?.cancel()
        heldReopenWait = nil
        heldReopenWaitingFor = nil
    }

}
