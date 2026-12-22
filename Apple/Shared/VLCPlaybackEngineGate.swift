import Foundation
import IPTVModels
import IPTVPlayback
import VLCKit

// B-930 D2-3b (PR B): Die Verdrahtung des Lauf-Gates. Das Gate (`PlaybackRunGate`, Paket) entscheidet, ob
// ein Lauf eine Wirkung haben darf, und liefert **geordnete Aufträge**; diese Datei führt sie in genau
// dieser Reihenfolge aus und ist der einzige Weg, auf dem Befehle den aktiven VLC-Player erreichen (G11).

/// Befehle an den **aktiven** Player. Alles andere (Reserve-Player, Abbau) hat eigene, benannte Wege.
enum VLCCommand: Equatable {
    case play
    case pause
    case stop
    case mute(Bool)
    /// Relativposition 0…1.
    case position(Double)
    case time(milliseconds: Int32)
}

/// Ein Sprung auf der Engine-Seite: Zielart, Ausgangswerte und Proben. Die Sprung-ID kommt vom Gate
/// (`SeekStand.id`); ein Rücklauf mit anderer ID ergibt dort nichts.
struct SeekTask {
    enum Kind {
        case seconds(TimeInterval)
        case fraction(Double)
    }

    let id: Int
    let kind: Kind
    let clockAtIssue: TimeInterval
    let positionAtIssue: Double
    let picturesAtIssue: Int
    let audioAtIssue: Int
    var issuedAtUptime: TimeInterval
    /// Tempo des alten Stands (Anteil je Sekunde) aus den letzten bestätigten Positionsproben.
    let oldRate: Double?
    var fractionSamples: [SeekLandingRule.FractionSample] = []
    var clockSamples: [SeekLandingRule.ClockSample] = []
}

/// Was nach einem Sprung ohne Landung zur Wiedergewinnung des Orts gebraucht wird.
struct UnconfirmedSeek {
    let id: Int
    let picturesAtIssue: Int
    let audioAtIssue: Int
}

/// Der Sprung, den der nächste Auftrag `beginSeekTask` anlegt.
struct PlannedSeek {
    var kind: SeekTask.Kind
    var clockAtIssue: TimeInterval = 0
    var positionAtIssue: Double?
}

/// Die Zustimmung der Sitzung zu einer Übernahme (N3, K3): Ticket des Gates, die Prüfung (jedes Mal frisch gefragt) und
/// die Meldung, dass die Übernahme ohne Bild scheitert. Ein fehlender Eintrag oder ein fremdes Ticket heißt **abgelehnt**.
struct HandoffConsent {
    let ticket: PlaybackRunGate.HandoffTicket
    let ask: @MainActor () -> Bool
    let declined: @MainActor () -> Void
}

/// Woher `openMedia` das Medium nimmt.
enum VLCOpenPlan {
    /// Neuer Player (Laden, Neuansatz).
    case fresh(MediaItem, startTime: TimeInterval?)
    /// Replay: derselbe Player, dasselbe Medium.
    case reuse
    /// Medienwechsel auf derselben Instanz (Archiv-Anschluss).
    case mediaChange(VLCMedia)
    /// Übernahme des vorbereiteten Players.
    case takeover(ArchiveStandbyPlayer)
}

/// Welcher Text zu einem veröffentlichten Fehler gehört (der Text gehört der App, lokalisiert).
enum VLCFailureKind {
    case playback
    case providerSilent
}

/// Kontext, in dem ein Auftragsstapel läuft.
struct VLCOrderContext {
    var reason: PlaybackRunGate.StartReason?
    var open: VLCOpenPlan?
    var failure = VLCFailureKind.playback
    var snapshot: RestartPoint.Snapshot?
    /// Der Startbeleg vor einer Roh-Pause darf die Schreibaufträge für Uhr und Position nicht ausführen.
    var recordsPosition = true
}

extension VLCPlaybackEngine {
    static func profile(for media: MediaItem) -> StartEvidence.MediaProfile {
        // D2-4b (U5 a): Echtes Live (ohne Archiv-Abschnitt) lädt nach frühem Halt neu, alles andere springt an die Haltestelle.
        let reopens = media.kind == .live && media.archiveSegmentDuration == nil
        return StartEvidence.MediaProfile(isLive: media.kind == .live, heldResume: reopens ? .reopen : .seekBack)
    }

    // MARK: - Befehle (G11)

    /// **Der schmale Adapter:** Jeder Befehl an den aktiven Player geht hier durch. Die Gate-Frage („darf dieser
    /// Lauf das?") steht davor, im Auftrag oder im Aufrufer; hier wird nur noch ausgeführt.
    func command(_ command: VLCCommand) {
        // Während das Neuöffnen auf den Abbau des alten Players wartet, gehört der Player dem Abbau: Ein `play()` weckte
        // die Verbindung, die gerade zugehen soll. Das neue Öffnen setzt Stumm- und Spielzustand aus dem Gate selbst.
        // Nur die Stummschaltung wird für den neuen Player vorgemerkt (`openMedia`): Eine Pause im Warten muss ihn stumm öffnen.
        if heldReopenWaitingFor != nil {
            if case .mute(let muted) = command { heldReopenMute = muted }
            return
        }
        guard let player else { return }
        apply(command, to: player)
    }

    /// **Abbaukommando** (ausdrücklich benannt): Ein abgelöster oder abgebauter Player darf immer gestoppt werden.
    func teardownCommand(on player: VLCMediaPlayer?) {
        player?.stop()
    }

    /// **Reservekommando** (ausdrücklich benannt): Befehle an den vorausgeladenen Player B, nie an den aktiven.
    func reserveCommand(_ command: VLCCommand, on reserve: VLCMediaPlayer) {
        apply(command, to: reserve)
    }

    private func apply(_ command: VLCCommand, to player: VLCMediaPlayer) {
        switch command {
        case .play: player.play()
        case .pause: player.pause()
        case .stop: player.stop()
        case .mute(let muted): player.audio?.isMuted = muted
        case .position(let fraction):
            // libVLC bricht bei Werten außerhalb 0…1 ab. Der absolute Sprung und sein
            // Landenachweis behalten ihr Ziel, auch wenn der relative Fallback entfällt.
            guard (0...1).contains(fraction) else { return }
            player.position = fraction
        case .time(let milliseconds): player.time = VLCTime(int: milliseconds)
        }
    }

    // MARK: - Aufträge ausführen

    /// Beginn eines Laufs: erst das Relais auf den neuen Stempel, dann die Aufträge des Gates.
    @discardableResult
    func execute(
        _ started: PlaybackRunGate.Started, reason: PlaybackRunGate.StartReason, open: VLCOpenPlan,
        snapshot: RestartPoint.Snapshot? = nil
    ) -> Bool {
        // Derselbe Player behält sein Relais (Replay, Medienwechsel): Es stempelt ab jetzt mit der neuen Epoche.
        // Ein Neuansatz oder Laden baut ein neues Relais; das alte endet mit dem alten Player.
        if reason == .replay || reason == .mediaChange, let stamp = gate.activeStamp { eventRelay?.restamp(stamp) }
        firstStopUptime = nil
        var context = VLCOrderContext(reason: reason, open: open)
        context.snapshot = snapshot
        return execute(started.orders, context)
    }

    /// Führt die Aufträge **in der Reihenfolge des Gates** aus. Gibt `false` zurück, wenn der Stapel
    /// abgebrochen wurde (das Öffnen scheiterte).
    @discardableResult
    func execute(_ orders: [PlaybackRunGate.Order], _ context: VLCOrderContext = VLCOrderContext()) -> Bool {
        executionDepth += 1
        defer { finishExecution() }
        var queue = orders
        while true {
            var consentTicket: PlaybackRunGate.HandoffTicket?
            var declined: PlaybackRunGate.HandoffTicket?
            for order in queue {
                switch order {
                case .requestAudioConsent(let ticket): consentTicket = ticket
                case .declineHandoff(let ticket, _): declined = ticket
                case .openMedia(let muted):
                    // Scheitert das Öffnen, bricht die Restfolge ab; Fehler und Neuansatz laufen als neue Folge.
                    if !openMedia(muted: muted, context) { return false }
                default: performCommandOrder(order, context)
                }
            }
            // Beide sind der letzte Auftrag ihrer Folge. Die Anfrage geht als **neue** Folge ans Gate zurück (typisiert,
            // mit Ticket und Lauf-Kennung); es bleibt nichts Vorberechnetes übrig.
            if let ticket = declined { announceDecline(ticket) }
            guard let ticket = consentTicket, let run = gate.current else { return true }
            queue = gate.audioConsent(askConsent(ticket) ? .granted : .denied, ticket: ticket, for: run)
            if queue.isEmpty { return true }
        }
    }

    /// Ende einer Auftragsfolge: die Zustimmung lebt nur mit der Phase; `.restartStuckPicture` ersetzt den Lauf und läuft erst,
    /// wenn die Folge des alten Laufs ganz ausgeführt ist (äußerste Ebene).
    private func finishExecution() {
        executionDepth -= 1
        releaseConsentIfPhaseEnded()
        if executionDepth == 0, let stuck = stuckPictureRestart {
            stuckPictureRestart = nil
            // Stufe 3 im Lauf nach einem Gegenmittel nutzt dieselbe eingefrorene Stelle, nicht die von VLC jetzt gelesene (B7).
            restartRun(cause: .stuckPicture, snapshot: heldRemedyPoint ?? currentSnapshot(), for: stuck)
        }
        if executionDepth == 0, let reopen = heldReopenRequest {
            heldReopenRequest = nil
            reopenHeldRun(for: reopen)
        }
    }

    /// Fragt die Sitzung — jedes Mal frisch. Ein fehlender Eintrag oder ein fremdes Ticket heißt **abgelehnt**.
    private func askConsent(_ ticket: PlaybackRunGate.HandoffTicket) -> Bool {
        guard let consent = handoffConsent, consent.ticket == ticket else { return false }
        return consent.ask()
    }

    /// B ist gestoppt (`sendStop` ging vor diesem Auftrag aus): Die Sitzung erfährt es, der Eintrag endet.
    private func announceDecline(_ ticket: PlaybackRunGate.HandoffTicket) {
        guard let consent = handoffConsent, consent.ticket == ticket else { return }
        handoffConsent = nil
        consent.declined()
    }

    /// Die Zustimmung lebt genau so lange wie die Übernahmephase des Gates.
    private func releaseConsentIfPhaseEnded() {
        if gate.handoffTicket == nil { handoffConsent = nil }
    }

    /// Aufträge, die einen Befehl an VLC oder eine Veröffentlichung auslösen.
    private func performCommandOrder(_ order: PlaybackRunGate.Order, _ context: VLCOrderContext) {
        switch order {
        case .publish(let publication): publish(publication, context)
        case .bufferProgress(let progress): applyBufferProgress(progress)
        case .sendPause: command(.pause)
        case .sendPlay: sendPlay(context)
        case .sendStop: command(.stop)
        case .setAudioMuted(let muted): command(.mute(muted))
        case .releasePicture: closeSeamlessWindowOnRelease()
        default: performBookkeepingOrder(order, context)
        }
    }

    /// `load` öffnet nur: Gespielt wird erst auf ausdrückliches `play()` (die Sitzung kann vorher pausieren).
    private func sendPlay(_ context: VLCOrderContext) {
        // Das Fortsetzen beendet den Halt: Auch ohne Gegenmittel (später Ausgleich) gilt die Stelle nicht weiter. Die Diagnose zuerst.
        noteHeldClockAdvance(heldSnapshot)
        discardHeld()
        guard context.reason != .load else { return }
        if context.reason == .takeover { takeoverPlayUptime = ProcessInfo.processInfo.systemUptime }
        command(.play)
    }

    /// Aufträge, die Lauf, Uhr, Sprung und Spuren der Engine-Seite führen.
    private func performBookkeepingOrder(_ order: PlaybackRunGate.Order, _ context: VLCOrderContext) {
        guard context.recordsPosition || (order != .startWallClock && order != .rememberConfirmedState) else { return }
        switch order {
        case .restoreTrackPlan: restoreTrackPlan()
        case .applyRelativeJump(let fraction, let seekID): applyRelativeJump(fraction: fraction, seekID: seekID)
        case .startWallClock: resumeWallClock()
        case .freezeWallClock: freezeWallClock()
        case .rememberConfirmedState: rememberConfirmedState()
        case .evaluateRunEnd: evaluateRunEnd()
        case .endRun(let includesStallWatch): endRunTasks(includesStallWatch: includesStallWatch)
        case .beginTasks(let tasks): beginTasks(tasks)
        default: performStartOrder(order, context)
        }
    }

    private func performStartOrder(_ order: PlaybackRunGate.Order, _ context: VLCOrderContext) {
        switch order {
        case .switchRole: switchRoleForTakeover(context)
        case .requestAudioConsent, .declineHandoff: break // `execute` fragt bzw. meldet nach der Folge
        case .resetCounterBase: counterBasePending = true
        case .discardClockSamples: run.clock.discardSamples()
        case .beginSeekTask: beginSeekTask()
        case .endSeekTask: endSeekTask()
        case .rebaseClock(let withExpectation): rebaseClock(withExpectation: withExpectation)
        default: performHeldStartOrder(order)
        }
    }

    /// Rücksprung und der Stillstandsweg der Übernahme (B-930 D2-4): nur ausführend, das Gate hat entschieden.
    private func performHeldStartOrder(_ order: PlaybackRunGate.Order) {
        switch order {
        case .rewindToStart: rewindTakeoverToStart()
        case .restartStuckPicture: stuckPictureRestart = gate.current
        default: performHeldResumeOrder(order)
        }
    }

    /// Das Gegenmittel des frühen Halts (B-930 D2-4b): nur ausführend, das Gate hat entschieden.
    private func performHeldResumeOrder(_ order: PlaybackRunGate.Order) {
        switch order {
        case .captureHeldLocation: captureHeldLocation()
        case .resyncHeldPosition: resyncHeldPosition()
        case .reopenHeld: heldReopenRequest = gate.current
        default: break // `.openMedia` behandelt `execute` selbst
        }
    }

    private func publish(_ publication: PlaybackRunGate.Publication, _ context: VLCOrderContext) {
        switch publication {
        case .loading:
            // Nie `.loading` für einen Folgelauf: kein neuer Versuch, kein Zap-Zaun (Plan 9.4 Schritt 6).
            switch context.reason {
            case .mediaChange, .takeover, .retry: publish(.buffering)
            default: publish(.loading)
            }
        case .playing:
            publish(.playing)
            applyVideoGravity()
            sampleCredibleClock(recordsPosition: context.recordsPosition)
            applyPreferredAudioIfNeeded()
        case .paused: publish(.paused)
        case .failed:
            discardArchiveStandby() // Plan 12.4: Fehler von A verwirft B, bevor `.failed` gemeldet wird
            let message: String
            switch context.failure {
            case .playback: message = String(localized: "VLCKit-Wiedergabefehler")
            case .providerSilent:
                message = String(localized: "Der Anbieter liefert keine Daten mehr. Läuft über denselben Zugang gerade etwas anderes?")
            }
            publish(.failed(.loadFailed(message)))
        case .ended:
            let isArchive = currentMedia?.archiveSegmentDuration != nil
            resetWallClock()
            if isArchive { showArchiveFreezeFrame() }
            publish(.ended) // explizites Ende statt `.idle` (B-604)
        }
    }

    /// Pufferkante (4.x: kein Zustand, M2). Das Gate gibt sie nur aus, wenn der Lauf läuft. Läuft der Roh-Zustand
    /// schon, gilt „spielt“ (Auflösung wie `PlaybackStateResolver`) — aber nur, wenn das Gate `.playing` erlaubt
    /// (`publishPlaying`: bestätigt, freigegeben); sonst „puffert“. Eine Pause, ein Selbstanhalten und `.paused` bleiben
    /// unberührt, die Kante löst nie `pause()` aus (V2.3).
    private func applyBufferProgress(_ progress: Float) {
        guard let current = gate.current, !gate.pauseWished, !gate.selfHalted else { return }
        let mayPlay = gate.permits(.publishPlaying, for: current)
        if progress < 1 {
            // Genau eine Meldung je Zustandswechsel: Der Rücksprung der Übernahme löst `buffering(0,0)` aus, und eine
            // zweite `.playing`-Meldung im Abstand von Millisekunden war genau das Doppelte aus M10d.
            let target: PlaybackState = mayPlay ? .playing : .buffering
            if state != target { publish(target) }
        } else if state == .buffering, mayPlay {
            publish(.playing)
        }
    }

    // MARK: - Öffnen

    /// `.openMedia`: Je nach Plan ein neuer Player, derselbe Player (Replay), der Medienwechsel auf derselben
    /// Instanz oder die Übernahme von B. Danach die Zählerbasis, ein Stummwunsch.
    private func openMedia(muted: Bool, _ context: VLCOrderContext) -> Bool {
        switch context.open {
        case .fresh(let media, let startTime):
            if context.reason == .retry { teardownPlayer(abandoningRun: false) }
            guard openPlayer(for: media, startTime: startTime) else {
                handleOpenFailure(context)
                return false
            }
            // M10g (D2-4): Der Archiv-Takt läuft auch für ein frisch geladenes A (sonst bliebe die Übertragungswache stumm).
            startArchiveWatchIfNeeded()
        case .reuse, .none:
            break
        case .mediaChange(let vlcMedia):
            activeVLCMedia = vlcMedia
            player?.media = vlcMedia
        case .takeover(let standby):
            adoptStandby(standby)
        }
        if counterBasePending {
            counterBasePending = false
            takeCounterBase()
        }
        // Der Sollwert ist der des Gates (`audioHeld`), für jeden Startgrund derselbe — nie aus dem Grund abgeleitet. Eine Stummschaltung, die
        // im Warten auf den Abbau des alten Players einging, gilt für den neuen.
        command(.mute(muted || heldReopenMute))
        heldReopenMute = false
        return true
    }

    /// Das Öffnen scheiterte. Ein Neuansatz zählt als verbrauchter Versuch (G8): `requestRetry(.openFailed)` gibt
    /// den nächsten Versuch frei oder meldet `.failed`, sobald das Budget erschöpft ist. Sonst ist es `fail()`.
    private func handleOpenFailure(_ context: VLCOrderContext) {
        guard let run = gate.current else { return }
        if context.reason == .retry {
            restartRun(cause: .openFailed, snapshot: context.snapshot ?? currentSnapshot(), for: run)
        } else {
            execute(gate.fail(), VLCOrderContext(failure: .playback))
        }
    }

    // MARK: - Zählerbasis, Takt, Fristen

    /// Zähler des Mediums beim Beginn des Laufs: Ein Replay zählt nur, was **danach** dazukommt.
    func takeCounterBase() {
        let statistics = currentStatistics()
        run.beginRun(
            uptime: ProcessInfo.processInfo.systemUptime, readBytes: statistics.readBytes,
            pictures: statistics.displayedPictures, playedAudio: statistics.playedAudioBuffers,
            lostPictures: statistics.lostPictures, decodedVideo: statistics.decodedVideo
        )
    }

    private func beginTasks(_ tasks: [PlaybackRunGate.RunTask]) {
        guard let current = gate.current else { return }
        for task in tasks {
            switch task {
            case .tick: startTick(for: current)
            case .startDeadline: startMissingEventDeadline(for: current)
            case .stallWatch: if let media = currentMedia { startStallWatchIfNeeded(for: media, run: current) }
            case .trackPlan, .wallClock, .pendingSeek, .relativeSeek: break // entstehen aus eigenen Aufträgen
            }
        }
    }

    /// **Der eine Auftrag, der alle Nebenläufe eines Laufs beendet** (Plan Abschnitt 1): Takt und Frist, Spurplan,
    /// offener Sprung, Ersatzuhr. Bei `terminal` endet auch die Stillstandswache.
    private func endRunTasks(includesStallWatch: Bool) {
        stopRunTasks()
        run.trackRestore.disarm()
        seekTask = nil
        unconfirmedSeek = nil
        pendingSeek = nil
        discardHeld()
        heldRemedyPoint = nil
        heldReopenRequest = nil
        freezeWallClock()
        if includesStallWatch { stopStallWatch() }
    }

    // MARK: - Spurplan

    /// Wiederherstellung nach Neuansatz, Spurliste, Sprachvorgabe — alles **Spurplan**, vom Gate erlaubt.
    private func restoreTrackPlan() {
        if playbackRate != .normal { player?.rate = playbackRate.factor }
        restoreAfterStallRecoveryIfNeeded()
        applyTrackRestoreStep()
        applyPreferredAudioIfNeeded()
    }

    // MARK: - Relativsprung

    /// Neuansatz per Anteil (TS): **Der Adapter verwirft einen ersetzten Auftrag** — ist die Sprung-ID nicht mehr
    /// die des Gates, hat ein jüngerer Sprung ihn abgelöst („für PR B mitgenommen").
    private func applyRelativeJump(fraction: Double, seekID: Int) {
        guard seekID == gate.seek.id else {
            Self.stateLogger.info("vlc-raw dropped=staleRelativeJump gen=\(self.loadGeneration, privacy: .public)")
            return
        }
        plannedSeek = PlannedSeek(
            kind: .fraction(fraction), clockAtIssue: rawVLCClockSeconds() ?? 0,
            positionAtIssue: player?.position
        )
        command(.position(fraction))
    }
}
