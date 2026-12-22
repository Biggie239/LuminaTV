import Foundation
import IPTVModels
import IPTVPlayback
import IPTVSync

/// Warten auf den Anbieter (B-863): Nach einem Netzwechsel hält der Anbieter den einzigen Zugang noch
/// bis zu fünf Minuten für die alte Verbindung belegt. Ohne Bild nach 15 Sekunden (oder bei einem frühen
/// Fehler) wartet der Player sichtbar und baut die Engine im Minutentakt neu auf — höchstens sieben
/// Starts, danach `.failed(.providerStillBlocked)`.
///
/// **Gilt nur** für Film und Serie über das Netz bei `ConnectionLimit.single`. Live, lokale Dateien,
/// die Rückkehr aus Bild-in-Bild sowie unbekannte oder mehrfache Grenzen bleiben unverändert: Der
/// Hinweistext behauptet eine Ursache, die nur bei Grenze 1 belegt ist.
///
/// **Die Schleife lebt im laufenden Versuch** (`runPlaybackAttempt`): Die Sperre bleibt im Versuch (ein
/// Freigabepunkt, die Präsenz meldet ununterbrochen „spielt“), es gibt keine neue Auskunft, keinen
/// `invalidateCache` und keinen `resolveAttempt`-Bump je Runde. Alle Zeiten laufen über die Schlaf-Naht.
///
/// **Ein früher Fehler kann auch ein toter Titel sein (B-966).** Deshalb fragt die Schleife nach dem
/// ersten frühen Fehler **genau einmal** beim Anbieter nach (B-662-Klassifizierung), und zwar erst, wenn
/// die Engine abgebaut ist — die Nachfrage ist dann die einzige offene Verbindung (B-664). Nur eine
/// titelbezogene Antwort (404/406/410/451, hier zusätzlich 400) beendet das Warten mit „wird vom
/// Anbieter nicht bereitgestellt“; jede andere Antwort (gemessen: 458 bei belegtem Zugang), ein
/// Fehlschlag oder ein Abbruch lässt die Wartekarte stehen,
/// damit die Sperre nach einem Netzwechsel (der Zweck der Karte) weiter abgewartet wird.
extension PlayerSessionModel {

    /// Der Wartezustand für die Anzeige. Das Datum dient nur dem Countdown; die Zeitsteuerung läuft
    /// ausschließlich über `Dependencies.sleep`.
    public struct ProviderWait: Sendable, Equatable {
        /// So viele Neustarts nach dem ersten Start sind erlaubt (sieben Starts insgesamt).
        public static let maxRounds = 6
        /// Fenster nach jedem Start, in dem ein erstes Bild kommen muss.
        public static let probeWindow = Duration.seconds(15)
        /// Pause nach dem Abbau, bis die nächste Engine entsteht (zusammen 60 s Takt).
        public static let retryDelay = Duration.seconds(45)

        /// Wie viele Starts ohne Bild bisher vergangen sind (1…6).
        public let round: Int
        /// Wann die nächste Engine entsteht (nur Anzeige).
        public let nextRetryAt: Date

        public init(round: Int, nextRetryAt: Date) {
            self.round = round
            self.nextRetryAt = nextRetryAt
        }

        /// Nummer des nächsten Starts, von 1 an gezählt („Versuch 2 von 7“).
        public var nextAttemptNumber: Int { round + 1 }
        public var totalStarts: Int { Self.maxRounds + 1 }
    }

    /// Film oder Serie über das Netz, Grenze 1, kein Wiederherstellen aus Bild-in-Bild.
    var isProviderWaitEligible: Bool {
        currentItem.kind != .live
            && activeResumeSession == nil
            && currentItem.localDownloadID == nil
            && source != nil
            && attemptConnectionLimit.singleAccount != nil
    }

    /// Schärft die Wache für den ersten Start des Versuchs (nach `phase = .playing`).
    func armProviderWaitWatchForFirstStart() {
        guard isProviderWaitEligible else { return }
        providerWaitStarts = 1
        armProviderWaitWatch()
    }

    private func armProviderWaitWatch() {
        cancelProviderWaitWatch()
        let token = UUID()
        providerWaitToken = token
        let attemptID = playbackAttemptID
        providerWaitRoundStart = Date()
        providerWaitTask = Task {
            do {
                try await attachedDependencies.sleep(ProviderWait.probeWindow)
            } catch {
                return
            }
            // Das erste `.playing` entwaffnet die Wache (`observePlayback`); `didBeginPlayback` ist die zweite Sicherung.
            guard !Task.isCancelled, providerWaitToken == token, playbackAttemptID == attemptID,
                  case .playing = phase, !didBeginPlayback else { return }
            watchdogLogger.info(
                "provider-wait-armed attempt=\(attemptID, privacy: .public) start=\(self.providerWaitStarts, privacy: .public)"
            )
            enterProviderWait()
        }
    }

    func cancelProviderWaitWatch() {
        providerWaitTask?.cancel()
        providerWaitTask = nil
        providerWaitToken = UUID()
    }

    /// Ein früher Fehler ohne erstes Bild führt bei Grenze 1 in den Wartezustand (Nutzerentscheid 4. Nov. 2026).
    /// Die Anbieter-Probe läuft hier bewusst **nicht**: Die Engine hielte sonst noch ihre Verbindung (B-664).
    /// Sie folgt in der Warteschleife nach dem Abbau (`refusesTitleAfterTeardown`, B-966).
    /// `true`: Der Fehler wurde umgeleitet, der Aufrufer beendet seine Beobachtung.
    func divertsEarlyFailureToProviderWait() -> Bool {
        guard providerWaitStarts > 0, isProviderWaitEligible, !didBeginPlayback else { return false }
        enterProviderWait(keepingProbeWindow: true)
        // Nur solange die eine Nachfrage dieses Versuchs noch offen ist (`claimRefusalProbeURL`).
        if refusalProbeAttemptID != playbackAttemptID { providerWaitTitleCheckPending = true }
        return true
    }

    /// Die eine Nachfrage nach einem frühen Fehler (B-966), nach dem Abbau der Engine. Stellt der Anbieter
    /// den Titel nachweislich nicht bereit, endet das Warten sofort mit `.providerRefusesTitle`.
    /// - Returns: `true`, wenn der Versuch damit gescheitert ist.
    private func refusesTitleAfterTeardown(start: PlaybackStartMark) async -> Bool {
        guard providerWaitTitleCheckPending else { return false }
        // Vorbedingung: Die Engine ist abgebaut, sonst wäre die Nachfrage eine zweite Verbindung (B-664).
        // Steht sie noch, bleibt die Nachfrage offen, statt still verbraucht zu werden.
        guard engine == nil else {
            watchdogLogger.info("provider-wait-title-check-deferred attempt=\(start.attemptID, privacy: .public)")
            return false
        }
        providerWaitTitleCheckPending = false
        guard let url = claimRefusalProbeURL() else { return false }
        let verdict = await attachedDependencies.refusalProbe(url)
        watchdogLogger.info(
            "provider-wait-title-check attempt=\(start.attemptID, privacy: .public) verdict=\(String(describing: verdict), privacy: .public)"
        )
        guard Self.waitRefusesTitle(verdict), !Task.isCancelled, playbackAttemptID == start.attemptID,
              isCurrentStart(start), case .waitingForProvider = phase else { return false }
        cancelProviderWaitWatch()
        phase = .failed(.providerRefusesTitle)
        return true
    }

    /// Welche Antworten die Nachfrage aus der Wartekarte als toten Titel liest (B-966, Nutzerentscheid
    /// 2026-12-15): die Positivliste von B-662 und **nur hier** zusätzlich 400. Gemessen bei Testanbieter A: Film
    /// ohne Datei → 400, belegter Zugang nach Netzwechsel → 458 (`.accountBusy`, Karte bleibt).
    static func waitRefusesTitle(_ verdict: PlaybackRefusalCheck.Verdict?) -> Bool {
        switch verdict {
        case .providerRefusesTitle, .badRequest: true
        case .inconclusive, .accountBusy, nil: false
        }
    }

    /// Baut die Engine ab und wechselt in den Wartezustand — oder, nach dem siebten Start, in den Ablauf.
    ///
    /// **Der Startabstand ist 60 s ab Rundenbeginn** (15 s Probe-Fenster + 45 s Pause). Bei einem frühen
    /// Fehler erscheinen Karte und Abbau sofort, das Probe-Fenster läuft aber weiter (`keepingProbeWindow`):
    /// Die Schleife wartet es über die Schlaf-Naht ab, bevor die 45 s beginnen. Sonst starteten die Engines
    /// nach schnellen Ablehnungen im 45-s-Takt, und die sieben Starts wären nach 4½ Minuten verbraucht —
    /// vor dem Ende der gemessenen Anbietersperre.
    func enterProviderWait(keepingProbeWindow: Bool = false) {
        if !keepingProbeWindow || providerWaitStarts > ProviderWait.maxRounds { cancelProviderWaitWatch() }
        cancelLiveStreamStartupWatch()
        providerWaitUsed = true
        let leaving = engine
        engine = nil
        playbackState = .idle
        if providerWaitStarts > ProviderWait.maxRounds {
            phase = .failed(.providerStillBlocked)
        } else {
            let cadence = ProviderWait.probeWindow + ProviderWait.retryDelay
            scheduleProviderWaitRetry(
                round: providerWaitStarts,
                at: providerWaitRoundStart.addingTimeInterval(Double(cadence.components.seconds))
            )
        }
        leaving?.teardown()
    }

    private func scheduleProviderWaitRetry(round: Int, at retryAt: Date) {
        phase = .waitingForProvider(ProviderWait(round: round, nextRetryAt: retryAt))
    }

    /// Wartet den Rest des Probe-Fensters einer Runde ab, die früh gescheitert ist (siehe `enterProviderWait`).
    /// Nach einem Zeitablauf der Wache ist sie schon beendet; dann gibt es nichts abzuwarten.
    private func finishProbeWindow() async {
        guard let window = providerWaitTask else { return }
        await withTaskCancellationHandler {
            await window.value
        } onCancel: {
            window.cancel()
        }
        if providerWaitTask == window { providerWaitTask = nil }
    }

    /// Verdrängt (`.displaced`) oder im Wartezustand: Die Beobachtung der Engine-Zustände endet.
    var endsPlaybackObservation: Bool {
        switch phase {
        case .displaced, .waitingForProvider: true
        default: false
        }
    }

    /// Das erste `.playing` entwaffnet die Wache.
    func disarmProviderWaitWatch(on state: PlaybackState) {
        if state == .playing { cancelProviderWaitWatch() }
    }

    /// Ein Engine-Fehler: bei Grenze 1 ohne erstes Bild ins Warten (dort folgt die Probe nach dem Abbau),
    /// sonst Fehleransicht samt Anbieter-Probe.
    /// - Returns: `true`, wenn der Versuch gescheitert ist.
    func applyObservedFailure(_ error: PlaybackError) -> Bool {
        if divertsEarlyFailureToProviderWait() { return false }
        phase = .failed(.playbackFailed(error))
        refineFailureMessageIfProviderRefusesTitle()
        return true
    }

    /// Beobachtet die erste Runde und setzt den Versuch bei Bedarf im Wartezustand fort.
    func observeWithProviderWait(
        engine first: any PlaybackEngine,
        start: PlaybackStartMark,
        probe: PlaybackStartupProbe?,
        isAutoplayEnabled: Bool
    ) async -> AttemptEnd {
        let firstOutcome = await observePlayback(
            engine: first, probe: probe, isAutoplayEnabled: isAutoplayEnabled, episode: start.episode
        )
        return await continueProviderWaitIfNeeded(
            engine: first, outcome: firstOutcome, start: start,
            probe: probe, isAutoplayEnabled: isAutoplayEnabled
        )
    }

    /// Setzt den Versuch nach der ersten Runde fort, wenn sie im Wartezustand endete: schlafen, neu aufbauen,
    /// beobachten — bis ein Bild kommt, der Ablauf greift, eine Verdrängung dazwischenkommt oder der Versuch
    /// abgebrochen wird. Ohne Warten gibt sie die Eingaben unverändert zurück.
    ///
    /// - Returns: Die Engine, die der Versuch am Ende noch besitzt (`nil`, wenn schon abgebaut), und ob
    ///   der Versuch gescheitert ist. `start`: Versuch und Bindung, unter denen er begann (B-907).
    func continueProviderWaitIfNeeded(
        engine first: any PlaybackEngine,
        outcome firstOutcome: ObservationOutcome,
        start: PlaybackStartMark,
        probe: PlaybackStartupProbe?,
        isAutoplayEnabled: Bool
    ) async -> AttemptEnd {
        let attemptID = start.attemptID
        let episode = start.episode
        guard providerWaitUsed else { return AttemptEnd(engine: first, outcome: firstOutcome) }
        var current: (any PlaybackEngine)? = engine === first ? first : nil
        var outcome = firstOutcome
        while case let .waitingForProvider(wait) = phase {
            if await refusesTitleAfterTeardown(start: start) { break }
            await finishProbeWindow()
            guard !Task.isCancelled, case .waitingForProvider = phase else { break }
            do {
                try await attachedDependencies.sleep(ProviderWait.retryDelay)
            } catch {
                return AttemptEnd(engine: nil, outcome: ObservationOutcome(engineFailed: false, startDiscarded: outcome.startDiscarded))
            }
            // Eine Verdrängung (`.displaced`) oder ein neuer Versuch hat die Phase verlassen: kein Aufbau mehr.
            guard !Task.isCancelled, playbackAttemptID == attemptID, isCurrentStart(start),
                  case .waitingForProvider = phase else { break }
            // Im Hintergrund entsteht keine Engine; die Runde bleibt liegen und zählt nicht.
            if sceneActivity == .background {
                scheduleProviderWaitRetry(
                    round: wait.round, at: Date().addingTimeInterval(Double(ProviderWait.retryDelay.components.seconds))
                )
                continue
            }
            guard let url = currentMediaURL else { break }
            let mediaItem = playbackMediaItem(for: url, requestHints: currentRequestHints)
            let rebuilt = engineFactory.makeEngine(for: mediaItem)
            providerWaitStarts += 1
            // Eine verschobene Nachfrage gehört zur abgebauten Runde; nur ein neuer früher Fehler setzt sie wieder.
            providerWaitTitleCheckPending = false
            engine = rebuilt
            setVideoGravity(rebuilt.videoGravity)
            phase = .playing
            rebuilt.load(mediaItem)
            playHoldingUnderCover(rebuilt, adoptsIntent: false)
            armProviderWaitWatch()
            outcome = await observePlayback(
                engine: rebuilt, probe: probe, isAutoplayEnabled: isAutoplayEnabled, episode: episode
            )
            current = engine === rebuilt ? rebuilt : nil
        }
        if case .failed = phase { outcome.engineFailed = true }
        return AttemptEnd(engine: current, outcome: outcome)
    }

    /// „Abbrechen“ auf der Wartekarte schließt den Player; `handleDisappear` räumt wie sonst ab.
    public func cancelProviderWait() {
        attachedDependencies.onDismissRequested()
    }
}
