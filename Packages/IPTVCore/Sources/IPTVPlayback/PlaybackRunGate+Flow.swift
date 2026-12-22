import Foundation

/// Rückläufe des Gates: Ereignisse, Beleg, Sprungauflösung, Synthese, Neuansatz.
/// Jede Funktion prüft Lauf bzw. Stempel **an der Schreibstelle** (I1).
public extension PlaybackRunGate {
    private var stamp: Stamp? {
        current.map { Stamp(epoch: $0.epoch, role: .active) }
    }

    // MARK: - Rohereignisse

    mutating func receive(_ event: VLC4SignalTranslator.Event, stamp: Stamp) -> [Order] {
        guard let current, stamp.epoch == current.epoch, stamp.role == .active, translator.accepts(stamp) else { return [] }
        guard phase == .opening || phase == .startedRaw || phase == .confirmed else { return [] }
        guard let output = translator.receive(event, stamp: stamp) else { return [] }
        switch output {
        case .raw(let raw): return handle(raw)
        case .runEnded:
            guard allows(.endJudgement), !verdictPending else { return [] }
            verdictPending = true
            return [.evaluateRunEnd]
        case .bufferProgress(let progress):
            return allows(.publishLoading) ? [.bufferProgress(progress)] : []
        }
    }

    private mutating func handle(_ raw: ArchiveSeamlessSwitch.RawState) -> [Order] {
        switch raw {
        case .playing:
            return handleRawPlaying()
        case .paused:
            guard allows(.publishPaused) else { return [] }
            // Die eine Einordnungsstelle (K2): gewöhnliche Antwort, späte Antwort auf eine überholte Pause oder
            // Selbstanhalten. Die späte Antwort wird nicht veröffentlicht, `play()` geht genau einmal raus.
            switch ledger.answerRawPaused(wished: plan.pauseIntent) {
            case .late:
                // Der Ausgleich einer verspäteten Pause (Entscheid 4) löst keinen Rücksprung aus (K2): Die Pause hat nichts gehalten.
                return [.sendPlay]
            case .requested:
                break
            case .selfHalt:
                selfHalted = true
                // D2-4b: Die Stelle wird beim Einordnen eines Selbstanhaltens eingefroren (nur vor der Reife, nie im Übernahmelauf).
                pictureProof?.interrupt()
                rawPlaying = false
                rawPaused = true
                return [.freezeWallClock] + heldCaptureOrders() + [.publish(.paused)]
            }
            pictureProof?.interrupt() // K3: Jedes Anhalten unterbricht den Beweis beim Übergang
            rawPlaying = false
            rawPaused = true
            return [.freezeWallClock, .publish(.paused)]
        case .error:
            return terminate(.failed, orders: [.publish(.failed)], announceOwnStop: false)
        case .stopped:
            // Nur der angekündigte eigene Stopp erreicht diese Stelle; `ownStop()` ist schon terminal.
            return terminate(.ownStop, orders: [], announceOwnStop: false)
        case .tracksChanged:
            return allows(.restoreTrackPlan) ? [.restoreTrackPlan] : []
        case .opening, .buffering, .ended, .other:
            return []
        }
    }

    /// Roh-`Playing`: der Start ist **nicht** bestätigt. Es stößt Wiederherstellung und Pausenbefehl
    /// an; veröffentlicht wird `.playing` erst bestätigt und ohne Pausenwunsch (I2).
    private mutating func handleRawPlaying() -> [Order] {
        rawPlaying = true
        rawPaused = false
        // Nutzerentscheid 6 („einfach weiterspielen“): Ein unaufgefordertes Roh-`Playing` beendet ein Selbstanhalten. Es
        // gilt wieder als „spielt“ — über die Logik unten. Pausenwunsch und offene Übernahmephase sind andere Halte und
        // bleiben bestehen (Pause wird mit `pause()` beantwortet, die Phase fragt weiter die Sitzung).
        let wasSelfHalted = selfHalted
        selfHalted = false
        if phase == .opening { phase = .startedRaw }
        _ = plan.note(.playing)
        // D3 (D2-4b, K3): Das spontane Weiterlaufen nach einem Selbstanhalten vor der Reife bekommt das Gegenmittel **vor** jeder
        // Veröffentlichung. Echtes Live lädt neu: nur `.reopenHeld`, kein „spielt“ und keine Ersatzuhr für den Lauf, der gleich ersetzt wird.
        let spontaneous = takeSpontaneousRemedy(wasSelfHalted: wasSelfHalted)
        if spontaneous == .reopen { return [.reopenHeld] }
        var orders: [Order] = []
        // Reihenfolge beim ersten Roh-`Playing` eines Neuansatzes: Relativsprung, dann Tempo und
        // Spuren, dann Pause. Der Sprung geht genau einmal raus, auch bei doppeltem `Playing`.
        if let jump = pendingRelativeJump {
            pendingRelativeJump = nil
            // Nur, solange der automatische Sprung noch der aktuelle ist (kein jüngerer Nutzersprung).
            if seek.id == jump.seekID, seek.stand == .pending {
                orders += [.applyRelativeJump(fraction: jump.fraction, seekID: jump.seekID), .beginSeekTask]
            }
        }
        if allows(.restoreTrackPlan) { orders.append(.restoreTrackPlan) }
        if spontaneous == .seekBack { orders.append(.resyncHeldPosition) }
        if plan.pauseIntent {
            // Jedes Roh-`Playing` bei gesetztem Wunsch sendet `pause()` erneut (`set_pause(1)` ist harmlos).
            if allows(.sendPause) {
                ledger.sendPause()
                orders += heldCaptureOrders()
                orders.append(.sendPause)
            }
        } else if allows(.publishPlaying) {
            orders += [.publish(.playing), .startWallClock]
        } else if wasSelfHalted, case .open(let ticket, .awaitingConsent) = handoff, !consentOpen {
            // Die Phase wartete auf die Zustimmung und stand wegen des Selbstanhaltens (die Antwort war nur der Uhrstopp):
            // Jetzt läuft sie normal weiter — Anfrage als letzter Auftrag, das Ja startet (Entscheid 3 gilt weiter).
            consentOpen = true
            orders.append(.requestAudioConsent(ticket))
        }
        return orders
    }

    // MARK: - Beleg

    /// Eine Ablesung im Takt. Im Zustand `startedRaw` kann sie den Start bestätigen; im Zustand
    /// `confirmed` führt sie den bestätigten Stand und das Budget.
    mutating func noteEvidence(_ reading: Reading, for run: RunID) -> [Order] {
        guard run == current, allows(.clockSample) else { return [] }
        return process(reading)
    }

    private mutating func process(_ reading: Reading) -> [Order] {
        let gain = reading.evidence.readBytesGain
        dataGrowthSteps = gain > lastDataGain ? dataGrowthSteps + 1 : 0
        lastDataGain = gain
        if reading.evidence.displayedPicturesGain > 0 {
            pictureSeenThisRun = true
            mediumShowedPicture = true
        }
        if let abort = abortWithoutPicture(reading) { return abort }
        // R-B2 (D2-4): **Ein Urteil gilt nur für seine Probe**. Sagt der Bildbeweis „läuft nicht“, steht sein
        // Auftrag (Rücksprung oder Neuansatz) allein: Dieselbe Probe bestätigt den Lauf nicht, gibt das Bild nicht frei und fragt
        // die Sitzung nicht nach dem Ton — das Bild ist gerade als defekt erkannt. Die Zähler sind oben schon verbucht; die
        // nächste Probe holt die Bestätigung nach (`startedRaw` bleibt dafür nicht hängen: sie wertet die kumulierten Zuwächse).
        let proofOrders = judgePictureProof(reading)
        if !proofOrders.isEmpty { return proofOrders }
        return continueProcess(reading)
    }

    private mutating func continueProcess(_ reading: Reading) -> [Order] {
        if phase == .startedRaw {
            guard StartEvidence.confirms(reading.evidence, profile: profile, dataGrowthSteps: dataGrowthSteps) else { return [] }
            return confirm()
        }
        // Übernahme: die Freigabe folgt dem eigenen Bild, auch wenn der Lauf schon bestätigt ist.
        var orders = releaseIfDue()
        guard allows(.rememberConfirmedState) else { return orders }
        if let location = reading.location {
            budget.noteProgress(location: location, outputGrew: reading.outputGrew)
        }
        appendRememberedState(to: &orders)
        return orders
    }

    private mutating func confirm() -> [Order] {
        phase = .confirmed
        mediumEverConfirmed = true
        if let stamp {
            // Roh-`Playing` ohne vorheriges `Opening`: Der Übersetzer wartet sonst
            // weiter auf `Opening`, verwirft den Beleg und damit jedes spätere Lauf-Ende.
            translator.apply(.openingSynthesized(stamp))
            translator.apply(.lifeSignObserved(stamp))
        }
        var orders = releaseIfDue()
        if allows(.publishPlaying) { orders += [.publish(.playing), .startWallClock] }
        appendRememberedState(to: &orders)
        return orders
    }

    /// `rememberConfirmedState` gehört vor die Anfrage: Sie bleibt der **letzte** Auftrag ihrer Folge.
    private func appendRememberedState(to orders: inout [Order]) {
        guard allows(.rememberConfirmedState) else { return }
        if case .requestAudioConsent = orders.last {
            orders.insert(.rememberConfirmedState, at: orders.count - 1)
        } else {
            orders.append(.rememberConfirmedState)
        }
    }

    // MARK: - Synthese (G9)

    /// Die Frist ohne Ereignisse ist abgelaufen. **Geordneter Übergang:** Befund (Bindung, Zustand,
    /// Bytes/Bilder) → `openingSynthesized` → Beleg aus genau diesem Befund → `confirmed`.
    mutating func synthesizeOpening(_ finding: SynthesisFinding, for run: RunID) -> [Order] {
        guard run == current, allows(.synthesizeOpening), let stamp else { return [] }
        let grew = finding.readBytesGain > 0 || finding.displayedPicturesGain > 0
        guard finding.playerState == .playing, finding.mediaIsBound, grew else { return [] }
        translator.apply(.openingSynthesized(stamp))
        var orders = handleRawPlaying()
        let evidence = StartEvidence.Reading(
            displayedPicturesGain: finding.displayedPicturesGain, audioGain: finding.audioGain,
            readBytesGain: finding.readBytesGain
        )
        orders += process(Reading(evidence: evidence))
        return orders
    }

    // MARK: - Sprung

    /// Ordnet den offenen Sprung ein (`SeekStand.resolve`). Gelandet: Uhr auf das Ziel umsetzen;
    /// unbestätigt: ohne Erwartungsstelle umsetzen, die Anzeige bleibt frei.
    /// Gebunden an Lauf **und** Sprung (`seekID`): Ein Rücklauf eines ersetzten Sprungs ändert nichts,
    /// und Aufträge entstehen nur beim tatsächlichen Übergang.
    mutating func settleSeek(_ reading: SeekStand.Reading, seekID: Int, for run: RunID) -> [Order] {
        guard seekRecallAccepted(seekID: seekID, run: run),
              phase == .opening || phase == .startedRaw || phase == .confirmed else { return [] }
        switch seek.transition(reading, seekID: seekID) {
        case .some(.landed): return [.rebaseClock(withExpectation: true), .endSeekTask]
        case .some(.unconfirmed): return [.rebaseClock(withExpectation: false), .endSeekTask]
        case .some(.none), .some(.pending), nil: return []
        }
    }

    /// Ort wiedergewonnen nach `unconfirmed` (Bild- bzw. Tonzuwachs seit dem Sprung plus belegte Uhr).
    mutating func recoverLocation(_ evidence: SeekStand.RecoveryEvidence, seekID: Int, for run: RunID) -> [Order] {
        guard seekRecallAccepted(seekID: seekID, run: run), phase == .confirmed || phase == .startedRaw else { return [] }
        let stand = seek.recoverTransition(seekID: seekID, evidence)
        return stand == .landed && allows(.rememberConfirmedState) ? [.rememberConfirmedState] : []
    }

    /// Ein Sprungrücklauf darf den Stand nur ändern, wenn er zum aktuellen Lauf gehört, kein Ende-Urteil
    /// aussteht (der Stand ist dann für das Urteil eingefroren) und der Sprung nicht bloß **reserviert**
    /// ist: Ein automatischer Anteilssprung wird erst mit `applyRelativeJump` aktiv.
    private func seekRecallAccepted(seekID: Int, run: RunID) -> Bool {
        run == current && !verdictPending && pendingRelativeJump?.seekID != seekID
    }

    // MARK: - Neuansatz (G8)

    /// Ein Neuansatz. Das Budget wird **synchron** verbraucht, die Ansatzstelle aus dem Abbild des alten
    /// Laufs berechnet, bevor Sprung und Uhr verworfen werden. Nur `.stalled` verbraucht beim
    /// Stillstand etwas; `.undecided` und `.progressing` ergeben `.refused`.
    /// Gebunden an den Lauf `run`, dessen Befund oder Urteil der Anlass ist: Ein Altbefund eines
    /// ersetzten Laufs (Stillstand, Öffnungsfehler, Lauf-Ende) ergibt `.refused`.
    mutating func requestRetry(cause: RetryCause, snapshot: RestartPoint.Snapshot, for run: RunID) -> RetryAnswer {
        guard let current, run == current, !plan.hasFailed else { return .refused }
        if let early = admission(of: cause) { return early }
        // Das Fortsetzen eines frühen Halts bei Live ist kein Fehlversuch: Es verbraucht kein Budget (D2-4b).
        if cause != .heldResume, !budget.consume() {
            return .giveUp(cause == .runEnded ? fail() : giveUp())
        }
        let restart = RestartPoint.plan(from: snapshot)
        // Nutzerentscheid 5 (2026-11-30): Ein Selbstanhalten ohne Play überlebt das tatsächliche Laufende wie ein
        // Pausenwunsch — der Neuansatz lädt neu, bleibt aber stumm und angehalten, bis der Nutzer Play drückt.
        if cause == .runEnded, selfHalted { _ = plan.requestPause() }
        guard let started = start(.retry, generation: current.generation, profile: profile) else { return .refused }
        // Ein automatischer Sprung (Sekunden per `:start-time`, Anteil per `position`) ist ein Sprung wie
        // jeder andere: Er belegt eine Sprung-ID, der Ort gilt erst nach seiner Landung, und ein jüngerer
        // Nutzersprung entwertet ihn. Die ID liest der Aufrufer aus `seek.id`.
        switch restart.jump {
        case .fraction(let fraction):
            // Reserviert, noch nicht aktiv: Frist und Landung beginnen erst mit `applyRelativeJump`.
            pendingRelativeJump = RelativeJump(fraction: fraction, seekID: seek.issue())
            return .go(started, restart)
        case .seconds:
            seek.issue()
            return .go(Started(runID: started.runID, orders: started.orders + [.beginSeekTask]), restart)
        case .none:
            return .go(started, restart)
        }
    }

    /// Ist der Anlass zulässig? `nil`: ja, weiter mit dem Budget. Sonst die Antwort.
    private mutating func admission(of cause: RetryCause) -> RetryAnswer? {
        switch cause {
        case .stalled(let verdict):
            return verdict == .stalled && allows(.stallJudgement) ? nil : .refused
        case .runEnded:
            return phase == .confirmed && verdictPending ? nil : .refused
        case .stuckPicture:
            // Dieselben Haltezustände wie für jedes Urteil über „läuft nicht“, aber ohne bestätigtes Medium: Kein Pausenwunsch,
            // kein Anhalten (auch kein Selbstanhalten), kein offener Sprung, kein offenes Ende-Urteil.
            let running = phase == .startedRaw || phase == .confirmed
            return running && !verdictPending && pauseStand == .none && !rawPaused && !selfHalted && seek.stand != .pending
                ? nil : .refused
        case .heldResume:
            // Genau die Erlaubnis des ausgegebenen `.reopenHeld`, nur für einen laufenden Lauf ohne Pausenwunsch (B8) und unter dem
            // Deckel je Medium ohne Reife (K4a). Die Erlaubnis ist mit dem Aufruf verbraucht, auch bei Ablehnung.
            guard reopenGrants > 0 else { return .refused }
            reopenGrants -= 1
            let running = phase == .opening || phase == .startedRaw || phase == .confirmed
            guard running, !verdictPending, !plan.pauseIntent, heldReopensWithoutMaturity < Self.maximumHeldReopens else {
                return .refused
            }
            heldReopensWithoutMaturity += 1
            return nil
        case .openFailed:
            guard phase == .opening else { return .refused }
            // Scheitert schon der erste Lauf, gibt es nichts zum Wiederholen: Fehler.
            guard case .retry = origin else { return .giveUp(fail()) }
            return nil
        }
    }
}
