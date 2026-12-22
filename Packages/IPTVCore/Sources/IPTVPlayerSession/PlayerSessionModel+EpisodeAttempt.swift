import Foundation
import IPTVDownloads
import IPTVModels
import IPTVPlayback
import IPTVSync

/// **Folgenbindung** eines Versuchs (B-907, Plan-Nachtrag 2026-11-27). Gleichheit nur über die
/// sitzungsweit einmalige Seriennummer.
struct EpisodeAttemptToken: Equatable {
    let serial: Int
    /// `playbackAttemptID` bei Anlage.
    let attemptID: Int
    /// Die Folge dieses Versuchs.
    let item: PlayableItem
    /// Die widerrufbare Startfreigabe dieses Versuchs (B-907 PR 3b). Jede Portwirkung des Starts trägt sie;
    /// `endEpisodeAttempt()` widerruft sie als Erstes — also ist sie ungültig, sobald `isLive(token)` falsch wird.
    let startPermit: PlaybackStartPermit

    static func == (lhs: Self, rhs: Self) -> Bool { lhs.serial == rhs.serial }
}

/// Startkontext eines Versuchs: optionale Folgenbindung, die widerrufbare Quelle und die Startmarke (B-931).
struct AttemptStartContext {
    let episode: EpisodeAttempt?
    let permitSource: PlaybackStartPermitSource
    let mark: PlaybackStartMark
}

/// Marke eines Starts: Versuch, (bei Serienfolgen) Folgenbindung und die einmal je Versuch ausgestellte,
/// widerrufbare Startfreigabe (B-931).
struct PlaybackStartMark {
    let attemptID: Int
    let episode: EpisodeAttemptToken?
    let permit: PlaybackStartPermit
}

/// Schlüssel einer Folge für Marken, die die Abschnittsarbeit überleben (Abbruch der Zählung).
struct EpisodeKey: Hashable {
    let sourceID: UUID?
    let streamID: String

    init(_ item: PlayableItem) {
        sourceID = item.sourceID
        streamID = item.streamID
    }
}

/// Die lebende Bindung: Marke, Fortschrittsbuch, Abschluss und die Abschnittsarbeit.
struct EpisodeAttempt {
    let token: EpisodeAttemptToken
    let ledger: EpisodeProgressLedger
    /// Die Quelle hinter `token.startPermit`; nur `endEpisodeAttempt()` und der Abbruchhandler widerrufen.
    let startPermitSource: PlaybackStartPermitSource
    /// A1: Die Folge ist in dieser Abspielrunde abgeschlossen (natürliches Ende, Tipp, Zählung).
    var didComplete = false
    var work: SegmentWork?
    /// Die Abdeckung hat laufende Arbeit unterbrochen; nach der Freigabe startet neue Arbeit.
    var resumesWorkAfterCover = false
    /// Nach „Abbrechen“ steht am natürlichen Ende nur der Knopf „Nächste Folge“; er übersteht die Abdeckung.
    var showsEndButton = false
    /// R1 (B-907 PR 5a): Die Netzberechtigung dieses Versuchs ist verbraucht. Startwert: Der Versuch beginnt als
    /// Übernahme aus Bild-in-Bild (`activeResumeSession != nil`); sonst setzt `startSegmentWork` die Marke beim
    /// ersten gestarteten Abruf. Danach liest jede Wiederaufnahme nur den Speicher.
    var referenceSpent = false
}

/// **Regel:** Das ungebundene `endEpisodeAttempt()` rufen nur Sitzungsbefehle (Wechsel, Retry, Verdrängung,
/// Sperre, Abbau, neuer Versuch). Alles, was aus einem Versuch heraus läuft, endet nur über
/// `endEpisodeAttempt(ifLive:)` oder ein Ticket. Filme und Live haben keine Folgenbindung, tragen seit B-931
/// aber bis zur Übernahme der Engine eine eigene widerrufbare Startfreigabe (`unboundStartPermitSource`), die
/// `endEpisodeAttempt()` als Erstes synchron widerruft; danach ist sie abgegeben (`releaseUnboundStart`).
extension PlayerSessionModel {
    /// Legt die Bindung an — synchron am Ende von `prepareForNewPlaybackAttempt`, für jede Serienfolge (B-931,
    /// Nutzerentscheid 2026-12-14). Der Zugang zu den Abschnittsmarken entscheidet nur über die Abschnittsarbeit.
    func beginEpisodeAttemptIfNeeded() {
        segmentRuntime.progressClaim = nil
        guard currentItem.kind == .series else { return }
        segmentRuntime.nextSerial += 1
        let permitSource = PlaybackStartPermitSource()
        let token = EpisodeAttemptToken(
            serial: segmentRuntime.nextSerial, attemptID: playbackAttemptID, item: currentItem,
            startPermit: permitSource.permit()
        )
        // Alle Bücher der Sitzung teilen eine Schreibkette.
        let ledger = EpisodeProgressLedger(
            item: currentItem, sourceID: currentItem.sourceID, container: modelContainer,
            chain: segmentRuntime.progressChain
        )
        segmentRuntime.attempt = EpisodeAttempt(
            token: token, ledger: ledger, startPermitSource: permitSource,
            referenceSpent: activeResumeSession != nil
        )
        segmentRuntime.progressClaim = ledger
    }

    /// Widerruft die Startfreigabe eines ungebundenen Starts, solange er noch nicht übernommen ist — synchron und
    /// idempotent (L4, kein `await`). Nach der Übernahme ist die Quelle abgegeben (`releaseUnboundStart`), und der
    /// Aufruf ist wirkungslos.
    func revokeUnboundStart() {
        unboundStartPermitSource?.revoke()
        unboundStartPermitSource = nil
    }

    /// **Abgabe nach der Übernahme** (B-931): Ein ungebundener Start, dessen Engine übernommen ist,
    /// läuft weiter, auch wenn ein Sitzungsbefehl danach den Versuch wechselt, ohne ihn zu verwerfen (In-Place-Zap,
    /// bestätigter Zap, Bild-in-Bild-Übergabe). Seine Freigabe wird deshalb hier vergessen, **nicht widerrufen**:
    /// Eine schon unterwegs befindliche Wirkung (etwa die Präsenzbuchung hinter `beginPlaybackHold`) gilt weiter,
    /// und kein späterer Widerruf trifft sie. Ab hier gilt für Film und Live wieder der Weg der Basis.
    func releaseUnboundStart(_ source: PlaybackStartPermitSource) {
        if unboundStartPermitSource === source { unboundStartPermitSource = nil }
    }

    /// Baut einmal je Versuch den Startkontext (Folgenbindung oder ungebundene Quelle samt Freigabe; B-931).
    func makeAttemptStartContext() -> AttemptStartContext {
        let episode = segmentRuntime.attempt
        let permitSource: PlaybackStartPermitSource
        let permit: PlaybackStartPermit
        if let episode {
            permitSource = episode.startPermitSource
            permit = episode.token.startPermit
        } else {
            // Die einzige Anlage: `prepareForNewPlaybackAttempt` hat die vorige Quelle schon widerrufen.
            let source = PlaybackStartPermitSource()
            unboundStartPermitSource = source
            permitSource = source
            permit = source.permit()
        }
        let mark = PlaybackStartMark(attemptID: playbackAttemptID, episode: episode?.token, permit: permit)
        return AttemptStartContext(episode: episode, permitSource: permitSource, mark: mark)
    }

    /// Versuch, Bindung und Freigabe, unter denen ein Start begann — die Marke jeder Prüfstelle im Startpfad.
    func isCurrent(_ mark: PlaybackStartMark) -> Bool {
        playbackAttemptID == mark.attemptID && isCurrentStart(mark)
    }

    /// Läuft das Laden der Engine unter der Startfreigabe des Versuchs: Wird die Aufgabe abgebrochen, ist die
    /// Freigabe sofort widerrufen — auch für einen Port-Aufruf, der gerade wartet (gebunden wie ungebunden, B-931).
    /// Der Abbruchhandler ruft nichts als `revoke()` (L3).
    func loadEngineRevokingOnCancel(
        probe: PlaybackStartupProbe?,
        adoptedHold: DownloadLeaseHandle?,
        start: PlaybackStartMark,
        permitSource: PlaybackStartPermitSource
    ) async -> (engine: (any PlaybackEngine)?, lease: DownloadLeaseHandle?) {
        await withTaskCancellationHandler {
            await loadEngine(probe: probe, adoptedHold: adoptedHold, start: start)
        } onCancel: {
            permitSource.revoke()
        }
    }

    /// Ein Start (Auflösung, Sperre, Engine, Beobachtung) wirkt nur, solange seine Freigabe nicht widerrufen ist
    /// (gebunden wie ungebunden, B-931; ungebunden widerrufen nur Befehle vor der Übernahme) — und bei Serienfolgen
    /// zusätzlich seine Folgenbindung lebt.
    func isCurrentStart(_ start: PlaybackStartMark) -> Bool {
        guard start.permit.isValid else { return false }
        guard let episode = start.episode else { return true }
        return isLive(episode)
    }

    /// Zwischenfenster nach `switchEpisode`: Die Engine gehört noch zur alten Folge (ihr Buch nennt sie), das
    /// Item ist schon die neue.
    var isInSwitchWindow: Bool {
        guard let claim = segmentRuntime.progressClaim else { return false }
        return claim.item != currentItem
    }

    /// Sichert den Stand beim Schließen und Sperren. **Schreibbesitz statt Bindung**:
    /// Gehört die Engine einer gebundenen Folge — auch nach dem Ende ihrer Bindung —, geht der Stand nur ins Buch,
    /// dessen Siegel ein „gesehen“ schützt; im Zwischenfenster gar nicht. Ohne Schreibbesitz der Weg der Basis.
    func persistClosingProgress() {
        guard let ledger = segmentRuntime.progressClaim else {
            persistProgressBeforeClosing()
            return
        }
        guard !isInSwitchWindow, let engine, canCaptureProgress(of: engine), !(providerWaitUsed && !didBeginPlayback)
        else { return }
        ledger.record(engine.progressEvidenceTime)
    }

    /// Die Engine ist abgebaut oder abgegeben: Ihr Schreibbesitz endet.
    func releaseProgressClaim() {
        segmentRuntime.progressClaim = nil
    }

    /// **Die eine Prüfung:** Bindung aktuell, nicht verdrängt, gleicher Versuch, gleiche Folge; mit `engine`
    /// zusätzlich dieselbe Engine (das Anbieter-Warten tauscht sie innerhalb eines Versuchs).
    func isLive(_ token: EpisodeAttemptToken, engine observed: (any PlaybackEngine)? = nil) -> Bool {
        guard segmentRuntime.attempt?.token == token, !isDisplaced,
              playbackAttemptID == token.attemptID, currentItem == token.item else { return false }
        guard let observed else { return true }
        guard let engine else { return false }
        return ObjectIdentifier(engine as AnyObject) == ObjectIdentifier(observed as AnyObject)
    }

    /// **Der eine Entwerter:** synchron, idempotent, ohne `await`. Widerruft zuerst eine noch nicht abgegebene
    /// ungebundene Startfreigabe (Film, Live vor der Übernahme; B-931) und — bei Serienfolgen — die gebundene
    /// Freigabe samt Fortschrittsbuch, Abschnittsarbeit und Fortschrittstakt.
    func endEpisodeAttempt() {
        // Zuerst und synchron (L4): Auch ungebundene Starts (Film, Live) verlieren sofort ihre Freigabe.
        revokeUnboundStart()
        guard let attempt = segmentRuntime.attempt else { return }
        // Zuerst und synchron (L4): Danach wirkt kein Port dieses Starts mehr. Hält hier keine andere Sperre.
        attempt.startPermitSource.revoke()
        if let engine, canCaptureProgress(of: engine), !(providerWaitUsed && !didBeginPlayback) {
            attempt.ledger.record(engine.progressEvidenceTime)
        }
        revokeSegmentWork()
        progressTask?.cancel()
        progressTask = nil
        segmentRuntime.attempt = nil
    }

    /// Entwertet nur, wenn `token` noch die lebende Bindung ist — für Aufräumarbeiten eines Versuchs.
    func endEpisodeAttempt(ifLive token: EpisodeAttemptToken?) {
        if let token, segmentRuntime.attempt?.token == token { endEpisodeAttempt() }
    }

    /// Ein Ereignis einer Engine, die nicht mehr zur lebenden Bindung gehört (abgelöster Versuch, Folge
    /// gewechselt). Ohne Bindung nie veraltet.
    func isStaleObservation(_ token: EpisodeAttemptToken?, engine observed: any PlaybackEngine) -> Bool {
        guard let token else { return false }
        return !isLive(token, engine: observed)
    }

    /// Schließt die gebundene Folge ab (A1), höchstens einmal je Abspielrunde: Siegel und „gesehen“ im Buch.
    @discardableResult
    func completeEpisode(_ token: EpisodeAttemptToken) -> Bool {
        guard isLive(token), let attempt = segmentRuntime.attempt, !attempt.didComplete else { return false }
        segmentRuntime.attempt?.didComplete = true
        segmentRuntime.attempt?.resumesWorkAfterCover = false
        attempt.ledger.finish()
        return true
    }

    /// Erneut abgespielt nach dem Ende: Siegel lösen, neuer Takt, neue Abschnittsarbeit (Nutzerentscheid
    /// 2026-11-27).
    func resumeEpisodeAfterEnd(_ token: EpisodeAttemptToken, engine resumed: any PlaybackEngine) {
        guard isLive(token, engine: resumed), let attempt = segmentRuntime.attempt else { return }
        // Erst nach der Prüfung: Ein veralteter Start löscht nie den Countdown einer neueren Folge.
        autoplayPrompt = nil
        segmentRuntime.attempt?.didComplete = false
        segmentRuntime.attempt?.showsEndButton = false
        publishSkipOffer(.none)
        attempt.ledger.reactivate()
        progressTask?.cancel()
        progressTask = startProgressTrackingIfNeeded(engine: resumed)
        startSegmentWork(engine: resumed)
    }

    /// Entscheidung für ein veraltetes Ereignis: übergehen; nur `.failed` beendet die Beobachtung (ohne die
    /// Fehlerwirkung auf die Sitzung, die `applyObservedFailure` hätte).
    static func staleDecision(for state: PlaybackState) -> PlayerZapCoordinator.IncomingPlaybackDecision {
        if case .failed = state { return .stop }
        return .skip
    }

    /// Auslauf eines Versuchs. Gebunden: Der letzte Stand geht ins Buch, und nur die eigene Bindung endet (A1,
    /// A2) — ein ersetzter Versuch räumt nie die neue. Ungebunden: der Weg der Basis; die Startfreigabe ist seit der
    /// Übernahme abgegeben (`releaseUnboundStart`).
    func finishAttemptProgress(
        context: AttemptStartContext,
        attemptItem: PlayableItem,
        finalEngine: (any PlaybackEngine)?,
        startDiscarded: Bool
    ) async {
        if let episode = context.episode {
            // Die Sitzung wartet nie auf das Buch; ausstehende Schreibvorgänge laufen in der Kette aus.
            endEpisodeAttempt(ifLive: episode.token)
            return
        }
        // B-908 P4b (T1): Ein verworfener Titelstart hat nie einen Takt gestartet und nie gesprungen — seine Engine
        // hat keinen Fortschritt zu sichern, und der laufende Takt wie der gespeicherte Stand gehören einem neueren
        // Versuch. Das Verwerfen ist der Ausgang genau dieser Beobachtung (kein versuchsübergreifender Merker).
        if startDiscarded { return }
        progressTask?.cancel()
        progressTask = nil
        // Eine Verdrängung hat den Fortschritt schon gesichert, solange die Engine noch lebte.
        // Ohne erstes Bild (Warten auf den Anbieter) gibt es nichts zu sichern.
        let attemptID = context.mark.attemptID
        if displacedAttemptID != attemptID, let finalEngine, !(providerWaitUsed && !didBeginPlayback) {
            await persistFinalProgress(of: attemptItem, engine: finalEngine, attemptID: attemptID)
        }
    }
}
