import Foundation

/// **Das Lauf-Gate** (B-930 D2-3b, Plan Abschnitt 1, G1–G11): Ein Lauf, der aufgegeben, fehlgeschlagen,
/// beendet, ersetzt oder unbestätigt ist, darf keine Wirkung mehr auslösen — durch die Bauweise,
/// nicht durch einen Wächter je Fundstelle.
///
/// **Reiner Wert ohne VLC und ohne Uhr.** Er umschließt `VLC4SignalTranslator` und `PauseIntentPlan`
/// (beide bleiben in PR A öffentlich und unverändert nutzbar, G10). Befehle sind **synchrone
/// Übergänge beim Aufruf** und liefern geordnete `Order`s; Rückläufe (Ereignis, Beleg, Sprung,
/// Synthese) tragen eine `RunID` oder einen `Stamp` und ergeben für einen ersetzten Lauf nichts (I1).
///
/// **Die eine Tabelle** steht in `allows(_:)`; `permits(_:for:)` fragt sie für eine `RunID`.
///
/// | Wirkung | opening | startedRaw | confirmed | terminal | replaced/idle |
/// |---|---|---|---|---|---|
/// | loading/buffering veröffentlichen | ja | ja | ja | nein | nein |
/// | `.playing` veröffentlichen | nein | nein | ja, Roh-Playing, kein Pausenwunsch | nein | nein |
/// | `.paused` veröffentlichen, Uhrprobe, Spurplan, `pause()` | nein | ja | ja | nein | nein |
/// | bestätigter Stand | nein | nein | ja, wenn der Ort belegt ist | nein | nein |
/// | `play()`, Sprung | ja | ja | ja | nein | nein |
/// | Stillstandsurteil | nur wenn das Medium je bestätigt lief | ebenso | ja | nein | nein |
/// | Ende-Urteil | nein | nein | ja | nein | nein |
/// | Synthese (V3.4) | ja | nein | nein | nein | nein |
/// | Bildfreigabe | nein | nein | ja, mit eigenem Bild bei Übernahme und Medienwechsel | nein | nein |
/// | hörbar, Ersatzuhr verankern | nein | nein | nur ohne Übernahmephase, Pause, Selbstanhalten | nein | nein |
/// | Ressourcenabbau | ja | ja | ja | ja | **ja** |
public struct PlaybackRunGate: Sendable, Equatable {
    public typealias Stamp = VLC4SignalTranslator.Stamp

    public internal(set) var current: RunID?
    public internal(set) var phase = Phase.idle
    public internal(set) var origin = Origin.first
    public internal(set) var seek = SeekStand()
    public internal(set) var budget = RetryBudget()
    /// Der letzte Rohzustand ist `Playing` (nicht `Paused`).
    public internal(set) var rawPlaying = false
    /// Hat dieses Medium je einen bestätigten Lauf gehabt? Bedingung für das Stillstandsurteil.
    public internal(set) var mediumEverConfirmed = false

    var translator = VLC4SignalTranslator()
    var plan = PauseIntentPlan()
    var rawPaused = false
    var verdictPending = false
    var profile = StartEvidence.MediaProfile(isLive: false)
    var dataGrowthSteps = 0
    var lastDataGain = 0
    /// **Die Übernahmephase** (N2): Bildvorbehalt, Tonentscheidung, Stummauftrag und Uhrsperre als ein
    /// laufgebundener Zustand. Sie überlebt den Neuansatz, endet aber nie durch Ablehnung oder Pausenwunsch.
    public internal(set) var handoff = Handoff.none
    /// Die Anfrage an die Sitzung ist ausgegeben, die Antwort steht aus. Höchstens eine offene Anfrage (H4).
    var consentOpen = false
    var handoffCounter = 0
    var pictureSeenThisRun = false
    /// Die Bildfreigabe ist für diesen Lauf erledigt.
    var released = false
    /// Die Bildfreigabe verlangt ein eigenes Bild dieses Laufs (B-930 D2-4, Weg 23): gesetzt bei `.mediaChange` und
    /// `.takeover`, gelöscht mit der Freigabe. Für `mediaChange` bestätigt sonst schon der Ton den Lauf, bevor das erste Bild
    /// kommt, und das Fenster schlösse zu früh.
    var releaseNeedsOwnPicture = false
    /// Der Lauf entstand aus `start(.takeover)` (B-930 D2-4): nur dort gibt es den Start-Rücksprung, den Bildbeweis und das
    /// Sicherheitsnetz. Falsch bei jedem anderen Start, auch beim Neuansatz.
    var takeoverRun = false
    /// Der Bildbeweis des Übernahmelaufs (R-B2); `nil`, solange er nicht läuft oder erledigt ist.
    var pictureProof: HeldStartPictureProof?
    /// Das Fenster des letzten Urteils dieses Laufs (B-986), nur zur Auskunft: Das Protokoll des Rücksprungs nennt damit die
    /// Zahlen, die ihn auslösten. `nil` bis zum ersten Urteil; jeder Start setzt es zurück.
    public internal(set) var lastPictureProofWindow: HeldStartPictureProof.Window?
    /// **Der gemeinsame Verbrauchsmerker von R-B1 und R-B2** (K2): Der Rücksprung geht höchstens einmal je Übernahmelauf aus.
    var rewindConsumed = false
    /// Offene Ausführungserlaubnisse für `.rewindToStart`: Jeder ausgegebene Auftrag (Start, R-B1, R-B2) gibt genau eine; der
    /// Sprungweg der Engine (`requestSeek(rewindingToStart:)`) verbraucht sie. Ohne Auftrag kein Rücksprung-Sprung (K5).
    var rewindGrants = 0
    /// Reife, Gegenmittel-Merker, Erlaubnisse und der Deckel der Neuöffnungen (B-930 D2-4b, `PlaybackRunGate+HeldResume.swift`).
    var resumeState = HeldResumeState()
    /// Das Befehlsbuch Pause/Play (N4, K2).
    var ledger = CommandLedger()
    /// VLC hat von selbst angehalten (Roh-`Paused` ohne Wunsch und ohne offenen Eintrag). Es gilt, solange VLC
    /// angehalten bleibt: `requestPlay` **oder ein unaufgefordertes Roh-`Playing`** löschen es (Nutzerentscheid 6,
    /// „einfach weiterspielen“; ändert K4). Daraus folgt `selfHalted ⇒ rawPaused`. Ein Pausenwunsch ist ein anderer
    /// Halt und bleibt vom Roh-`Playing` unberührt (es wird mit `pause()` beantwortet).
    public internal(set) var selfHalted = false
    /// Hat dieses Medium je ein eigenes Bild gezeigt (E1)? Gesetzt bei Bildzuwachs, gelöscht bei `load`,
    /// `mediaChange` und `takeover`; es überlebt Neuansatz und Replay. Hat A nie ein Bild gezeigt, wird B nicht vorbereitet.
    public internal(set) var mediumShowedPicture = false
    /// Anteilssprung des Neuansatzes, beim ersten Roh-`Playing` einmal auszuführen — gebunden an die
    /// Sprung-ID, die der Neuansatz im `SeekStand` belegt. Ein jüngerer Nutzersprung entwertet ihn.
    var pendingRelativeJump: RelativeJump?

    struct RelativeJump: Sendable, Equatable {
        let fraction: Double
        let seekID: Int
    }

    public init() {}

    // MARK: - Abfragen

    public var pauseStand: PauseStand {
        guard plan.pauseIntent else { return .none }
        if phase != .opening, rawPaused { return .paused }
        return ledger.openPause != nil ? .sent : .wanted
    }

    /// Das Ticket der offenen Übernahmephase, falls es eine gibt.
    public var handoffTicket: HandoffTicket? {
        if case .open(let ticket, _) = handoff { ticket } else { nil }
    }

    /// Soll der Ton dieses Laufs stumm sein? Der **eine** Sollwert für `openMedia(muted:)` und die Durchsetzung
    /// in der Engine: eine offene Übernahmephase oder ein Stummhalten bei Pause.
    public var audioHeld: Bool { handoff != .none || plan.muteHold }

    /// Ist der Lauf freigegeben? Nur dann gibt es `.playing`, einen Uhrstart und eine verankerte Ersatzuhr:
    /// kein Pausenwunsch, kein Selbstanhalten (VLC steht angehalten), keine offene Übernahmephase (N5, K4, Entscheid 6).
    public var playbackReleased: Bool { pauseStand == .none && !selfHalted && handoff == .none }

    public func standing(of run: RunID) -> Standing {
        run == current ? .current(phase) : .replaced
    }

    /// Die Tabelle: Darf dieser Lauf diese Wirkung haben? Für einen ersetzten oder nie begonnenen Lauf
    /// gilt nur der Ressourcenabbau (G6).
    public func permits(_ effect: Effect, for run: RunID) -> Bool {
        if effect == .teardownResources { return true }
        guard run == current else { return false }
        return allows(effect)
    }

    func allows(_ effect: Effect) -> Bool {
        // Der Lauf ist zu Ende, das Urteil steht aus: Bis genau ein gebundener
        // Abschluss (`concludeRunEnd`) oder Neuansatz (`requestRetry(.runEnded)`) es verbraucht, hat der
        // Lauf keine Wirkung außer dem Abbau — kein Merken, kein Sprung, kein Stillstandsurteil.
        if verdictPending { return effect == .teardownResources }
        return allowsInRunningPhase(effect)
    }

    private func allowsInRunningPhase(_ effect: Effect) -> Bool {
        let running = phase == .opening || phase == .startedRaw || phase == .confirmed
        let started = phase == .startedRaw || phase == .confirmed
        let confirmed = phase == .confirmed
        switch effect {
        case .publishLoading, .sendPlay: return running
        case .publishPaused, .clockSample, .sendPause, .restoreTrackPlan: return started
        case .publishPlaying: return confirmed && rawPlaying && playbackReleased
        // Im frühen Halt keine bestätigte Lage und kein Fortschritt: Die VLC-Uhr läuft dort womöglich schon wieder.
        case .rememberConfirmedState: return confirmed && seek.hasConfirmedLocation && !holdsPositionWrites
        case .endJudgement: return confirmed
        // Bei einer Übernahme erst mit dem eigenen Bild dieses Laufs.
        case .releasePicture: return confirmed && pictureGateOpen
        case .synthesizeOpening: return phase == .opening
        case .teardownResources: return true
        case .audible, .anchorWallClock, .seekMayCallPlay, .stallJudgement: return allowsWhileRunning(effect, running: running)
        }
    }

    /// Die Wirkungen, die an Stummhalten, Freigabe und Pausenwunsch hängen (N2, N5, K4).
    private func allowsWhileRunning(_ effect: Effect, running: Bool) -> Bool {
        switch effect {
        // Entstummen nur ohne Übernahmephase und ohne Stummhalten.
        case .audible: return running && !audioHeld
        // Ein Sprung ruft nur `play()`, wenn VLC läuft und niemand Pause will (nie über den veröffentlichten Zustand).
        case .seekMayCallPlay: return running && rawPlaying && plan.seekMayCallPlay
        case .stallJudgement: return running && stallJudgementEligible
        case .anchorWallClock: return running && playbackReleased
        default: return false
        }
    }

    /// Stillstandsurteil: nur, wenn das Medium je bestätigt lief, niemand Pause will, VLC nicht selbst
    /// angehalten hat (ein Roh-`Paused` ohne Wunsch ist keine Wiedergabe, die stocken kann; das deckt `rawPaused` ab,
    /// denn `selfHalted ⇒ rawPaused`, seit ein Roh-`Playing` es löscht — Entscheid 6) und kein Sprung offen ist. Der
    /// Neuansatz nach einem tatsächlichen Lauf-Ende ist davon unabhängig.
    var stallJudgementEligible: Bool {
        mediumEverConfirmed && pauseStand == .none && !rawPaused && seek.stand != .pending
    }

    /// Bei einer Übernahme und einem Medienwechsel erst nach eigenem Bild dieses Laufs; sonst sofort mit der Bestätigung.
    var pictureGateOpen: Bool {
        if releaseNeedsOwnPicture { return pictureSeenThisRun }
        if case .open(_, .awaitingPicture) = handoff { return pictureSeenThisRun }
        return true
    }

    // MARK: - Start (G3)

    /// Beginnt einen Lauf und ersetzt den bisherigen. Die Aufträge enthalten die Aufgabenliste des
    /// Startgrunds (`taskPlan(for:)`) und für `takeover` die festgeschriebene Reihenfolge
    /// Rollenwechsel → neue Zählerbasis → Öffnen → `play()` (G6).
    /// - Returns: `nil`, wenn ein automatischer Start (`replay`, `retry`) nach einem Fehler verweigert wird.
    public mutating func begin(
        _ reason: StartReason, generation: Int, profile: StartEvidence.MediaProfile = .init(isLive: false)
    ) -> Started? {
        // Ein Neuansatz verbraucht Budget und läuft deshalb nur über `requestRetry`.
        guard reason != .retry else { return nil }
        return start(reason, generation: generation, profile: profile)
    }

    mutating func start(
        _ reason: StartReason, generation: Int, profile: StartEvidence.MediaProfile
    ) -> Started? {
        let automatic = reason == .replay || reason == .retry
        guard !(automatic && plan.hasFailed) else { return nil }
        return startRun(reason, generation: generation, profile: profile)
    }

    /// Der Kern von `start` ohne die Verweigerung automatischer Starts — **total**: Er liefert immer einen Start.
    mutating func startRun(
        _ reason: StartReason, generation: Int, profile: StartEvidence.MediaProfile
    ) -> Started {
        let automatic = reason == .replay || reason == .retry
        let replacesRunning = current != nil && phase != .idle && !phase.isTerminal

        _ = automatic ? plan.startRun(.automatic) : plan.startRun(.load)
        seek.reset()
        switch reason {
        case .load, .mediaChange, .takeover:
            budget.reset()
            mediumEverConfirmed = false
            mediumShowedPicture = false
            origin = .first
        case .replay:
            budget.reset()
            origin = .first
        case .retry:
            origin = .retry(attempt: budget.used)
        }
        translator.apply(reason == .mediaChange ? .ownMediaChange : .opened)
        let run = RunID(epoch: translator.activeEpoch, generation: generation)
        current = run
        phase = .opening
        rawPlaying = false
        rawPaused = false
        verdictPending = false
        dataGrowthSteps = 0
        lastDataGain = 0
        self.profile = profile
        beginHandoff(for: reason)
        beginHeldStart(for: reason)
        ledger.reset()
        selfHalted = false
        consentOpen = false
        pictureSeenThisRun = false
        released = false
        pendingRelativeJump = nil

        let tasks = Self.taskPlan(for: reason)
        var orders: [Order] = []
        if replacesRunning { orders.append(.endRun(includesStallWatch: tasks.ends.contains(.stallWatch))) }
        if reason == .takeover { orders.append(.switchRole) }
        // Der Sollwert ist für jeden Startgrund derselbe: `audioHeld` (Übernahmephase oder Stummhalten).
        orders += [.resetCounterBase, .publish(.loading), .openMedia(muted: audioHeld)]
        // U3b (D2-4): Bei **jeder** Übernahme springt B vor dem `play()` an den Anfang (`position = 0`). Nie beim Neuansatz: Er öffnet
        // einen frischen Player an der Ansatzstelle (`restart.jump`), ein Rücksprung auf 0 höbe sie auf.
        if reason == .takeover { orders.append(.rewindToStart) }
        orders += [.sendPlay, .beginTasks(tasks.begins)]
        return Started(runID: run, orders: orders)
    }

    /// Die Übernahme des vorbereiteten Players (B-930 D2-4, K1/B11): **total** — sie kann weder verweigert werden noch ohne
    /// Ticket enden. Das Ticket gehört zu diesem Start (`beginHandoff` zählt es hoch), nicht zu einer späteren Abfrage; die
    /// Engine legt damit nach ihrem irreversiblen Umbau keinen Rückweg „nicht bereit“ mehr an, den es nicht geben kann.
    public mutating func beginTakeover(generation: Int, profile: StartEvidence.MediaProfile) -> Takeover {
        let started = startRun(.takeover, generation: generation, profile: profile)
        return Takeover(started: started, ticket: HandoffTicket(id: handoffCounter))
    }

    // MARK: - Übergänge beim Befehl

    /// Der Nutzer oder die Sitzung will Pause. `pause()` geht nur nach dem ersten Roh-`Playing` an VLC
    /// (I6, M1); davor bleibt es beim Wunsch und der Stummschaltung. Der Wunsch gilt ab diesem
    /// Moment für Stillstandswache und Budget — nicht erst mit dem asynchronen `Paused`.
    public mutating func requestPause(holdMute: Bool = false) -> [Order] {
        guard current != nil, phase == .opening || phase == .startedRaw || phase == .confirmed else { return [] }
        pictureProof?.interrupt() // K3: Eine Pause unterbricht den Bildbeweis beim Übergang, nicht erst bei der nächsten Probe
        // Der Uhrstopp ist ein Auftrag des Gates (N5): Er steht an der Spitze der Pausenfolge
        // und wird mit ihr ausgeführt — Pausenwunsch, Uhrstopp und Pausenbefehl entstehen an einer Stelle.
        switch plan.requestPause(holdMute: holdMute) {
        case .pauseNow:
            guard allows(.sendPause) else { return [] } // zwischen Lauf-Ende und Urteil keine Wirkung
            ledger.sendPause()
            // Auch nach dem ersten Roh-`Playing` hält ein Stummwunsch den Ton. Die Stelle wird **vor** dem
            // Pausenbefehl eingefroren (D2-4b): danach liest niemand sie mehr aus VLC (B7).
            return [.freezeWallClock] + (holdMute ? [.setAudioMuted(true)] : []) + heldCaptureOrders() + [.sendPause]
        case .pauseOnFirstPlaying: return [.freezeWallClock, .setAudioMuted(true)]
        case .stop, .never: return []
        }
    }

    /// Ausdrückliche Wiedergabe. Nach einem terminalen Zustand nichts: Ein Replay ist `begin(.replay)`.
    ///
    /// **In einer offenen Übernahmephase hebt es nur den Pausenwunsch auf, nie die Tonsperre** (Nutzerentscheid 3):
    /// Es stößt die Zustimmung der Sitzung neu an (`requestAudioConsent`); erst die Antwort `granted` gibt Ton,
    /// „spielt“ und Uhr frei. Sonst `play()`, Entstummen nur wenn `!audioHeld`.
    public mutating func requestPlay() -> [Order] {
        guard current != nil, allows(.sendPlay) else { return [] }
        let action = plan.resume()
        guard action.playAllowed else { return [] }
        selfHalted = false
        if case .open(let ticket, let stage) = handoff {
            guard stage == .awaitingConsent else { return issuePlay(unmuting: false) }
            // Höchstens eine offene Anfrage: Nach jeder Antwort darf ein Play erneut fragen.
            guard !consentOpen else { return [] }
            consentOpen = true
            return [.requestAudioConsent(ticket)]
        }
        return issuePlay(unmuting: action.unmute)
    }

    /// Der einzige Weg zu `sendPlay`: Das Befehlsbuch vermerkt, dass eine offene Pause überholt ist.
    /// „spielt“ und Uhr kommen mit dem Roh-`Playing`, das auf `play()` folgt; ein Selbstanhalten gibt es hier nur bei
    /// roh pausiertem VLC (Entscheid 6), das Roh-`Playing` steht also noch aus. Rücksprung (R-B1) und Gegenmittel des frühen
    /// Halts (D1) stehen in `resumeHeldPlayback()`.
    private mutating func issuePlay(unmuting: Bool) -> [Order] {
        let resume = resumeHeldPlayback()
        var orders: [Order] = []
        if unmuting, allows(.audible) { orders.append(.setAudioMuted(false)) }
        return orders + resume.orders
    }

    /// Ein Nutzersprung. Er setzt die Marke des Budgets auf das Ziel, aber **nicht** das Budget zurück.
    ///
    /// - Parameter rewindingToStart: Der Rücksprung des Gates selbst (`.rewindToStart`, K5), nicht der Nutzer: Er braucht den
    ///   verbrauchten Rücksprung im Übernahmelauf und beendet den Bildbeweis nicht. Jeder andere Sprung beendet ihn.
    /// - Parameter resyncingHeld: Der Sprung des Gegenmittels (`.resyncHeldPosition`, D2-4b, K5): verbraucht die Erlaubnis dieses
    ///   Auftrags und **unterbricht** den Bildbeweis (er beginnt nach dem Fortsetzen neu), beendet ihn aber nicht.
    public mutating func requestSeek(
        target: RunLocation? = nil, rewindingToStart: Bool = false, resyncingHeld: Bool = false
    ) -> SeekAnswer {
        guard current != nil, allows(.sendPlay), seekGrantExists(rewinding: rewindingToStart, resyncing: resyncingHeld) else {
            return SeekAnswer(allowed: false, seekID: nil, mayCallPlay: false, orders: [])
        }
        if rewindingToStart { rewindGrants -= 1 }
        noteSeekForHeldResume(rewinding: rewindingToStart, resyncing: resyncingHeld)
        let id = seek.issue()
        if let target { budget.noteUserSeek(to: target) }
        return SeekAnswer(
            allowed: true, seekID: id, mayCallPlay: allows(.seekMayCallPlay),
            orders: [.discardClockSamples, .beginSeekTask]
        )
    }

    /// Der Stillstandsschutz gibt auf: sofort terminal `failed`, **vor** `player.stop()`.
    public mutating func giveUp() -> [Order] {
        terminate(.failed, orders: [.publish(.failed), .sendStop], announceOwnStop: true)
    }

    /// Das Öffnen oder ein Rohfehler ist gescheitert.
    public mutating func fail() -> [Order] {
        terminate(.failed, orders: [.publish(.failed)], announceOwnStop: false)
    }

    /// Das Titelende ist festgestellt.
    public mutating func end() -> [Order] {
        terminate(.ended, orders: [.publish(.ended)], announceOwnStop: false)
    }

    /// Abschluss des Ende-Urteils (`evaluateRunEnd`) **für genau diesen Lauf**: Ein
    /// spät eintreffendes Urteil eines ersetzten Laufs ändert nichts.
    public mutating func concludeRunEnd(_ verdict: RunEndVerdict, for run: RunID) -> [Order] {
        guard run == current, phase == .confirmed, verdictPending else { return [] }
        switch verdict {
        case .ended: return end()
        case .failed: return fail()
        case .retry: return []   // läuft über `requestRetry(cause: .runEnded, …, for:)`
        }
    }

    /// Ein eigener Stopp: der nächste `Stopping` dieser Epoche gehört der Engine.
    public mutating func ownStop() -> [Order] {
        terminate(.ownStop, orders: [], announceOwnStop: true)
    }

    /// Abbau des Players (`teardownPlayer`): Der Lauf ist abgelöst, jede spätere Antwort ergibt nichts.
    public mutating func abandon() -> [Order] {
        let wasRunning = current != nil && phase != .idle && !phase.isTerminal
        current = nil
        phase = .idle
        rawPlaying = false
        rawPaused = false
        verdictPending = false
        endHandoffAndLedger()
        seek.reset()
        return wasRunning ? [.endRun(includesStallWatch: true)] : []
    }

    /// Gemeinsamer Weg in einen terminalen Zustand: einmal veröffentlichen (I4), einmal beenden. Der **einzige**
    /// terminale Schreiber — er beendet auch Übernahmephase und Befehlsbuch, nie mit `setAudioMuted(false)`.
    mutating func terminate(_ terminal: Terminal, orders: [Order], announceOwnStop: Bool) -> [Order] {
        guard current != nil, phase != .idle, !phase.isTerminal else { return [] }
        phase = .terminal(terminal)
        verdictPending = false
        endHandoffAndLedger()
        if terminal == .failed { _ = plan.note(.error) }
        if announceOwnStop { translator.apply(.ownStop) }
        return orders + [.endRun(includesStallWatch: true)]
    }

    private mutating func endHandoffAndLedger() {
        resumeState.inHalt = false // ein Laufende beendet auch den Halt
        handoff = .none
        consentOpen = false
        ledger.reset()
        selfHalted = false
        pictureProof = nil
        releaseNeedsOwnPicture = false
    }
}
