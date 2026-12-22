import Foundation

/// Die Begriffe des Lauf-Gates (B-930 D2-3b). Eigene Datei, damit `PlaybackRunGate.swift` die
/// Übergänge trägt und diese Datei die Tabelle der Wörter.
public extension PlaybackRunGate {
    /// Ein Lauf: Epoche des Übersetzers (steigt mit jedem Start) und Ladegeneration der Engine.
    /// Wer eine `RunID` hält, fragt damit immer „gehört meine Antwort noch zum aktuellen Lauf?".
    struct RunID: Sendable, Hashable {
        public let epoch: Int
        public let generation: Int

        public init(epoch: Int, generation: Int) {
            self.epoch = epoch
            self.generation = generation
        }
    }

    enum Terminal: Sendable, Equatable, CaseIterable {
        case ended
        case failed
        case ownStop
    }

    /// Die Phasen eines Laufs. `opening`: gestartet, noch kein Roh-`Playing`. `startedRaw`: Roh-`Playing`
    /// gesehen, kein Beleg. `confirmed`: Beleg (Bild, Ton, Uhr, bei Live/Radio Datenzufluss).
    enum Phase: Sendable, Equatable {
        case idle
        case opening
        case startedRaw
        case confirmed
        case terminal(Terminal)

        public var isTerminal: Bool {
            if case .terminal = self { return true }
            return false
        }
    }

    /// `replaced` ist kein Zustand des Gates, sondern die Antwort auf eine alte `RunID`.
    enum Standing: Sendable, Equatable {
        case current(Phase)
        case replaced
    }

    /// Warum ein Lauf beginnt (G3). Jeder Grund hat seine eigene Aufgabenliste (`taskPlan(for:)`).
    enum StartReason: Sendable, Equatable, CaseIterable {
        /// Neues Medium auf ausdrücklichen Wunsch: vergisst Pausenwunsch, Fehler und Budget.
        case load
        /// Wiedergabe nach dem Ende desselben Mediums.
        case replay
        /// Medienwechsel auf derselben Player-Instanz (Archiv-Anschluss).
        case mediaChange
        /// Übernahme eines vorbereiteten Players.
        case takeover
        /// Neuansatz nach Stillstand oder Lauf-Ende: Pausenwunsch und Budget bleiben.
        case retry
    }

    /// Herkunft des Laufs: erster Versuch oder Neuansatz (mit Nummer des Versuchs).
    enum Origin: Sendable, Equatable {
        case first
        case retry(attempt: Int)
    }

    /// Der Pausenstand, unabhängig von der Phase (nur für laufende Läufe aussagekräftig).
    enum PauseStand: Sendable, Equatable, CaseIterable {
        case none
        /// Gewünscht, aber noch kein Roh-`Playing`: stumm halten, `pause()` erst beim ersten `Playing`.
        case wanted
        /// `pause()` ist an VLC gegangen, `Paused` steht aus.
        case sent
        case paused
    }

    // MARK: - Übernahmephase (N2)

    /// Das Ticket einer Übernahme. Es entsteht bei `begin(.takeover)`, überlebt jeden Neuansatz der Phase und
    /// bindet die Zustimmung der Sitzung an genau diese Übernahme.
    struct HandoffTicket: Sendable, Hashable {
        public let id: Int

        public init(id: Int) { self.id = id }
    }

    enum HandoffStage: Sendable, Equatable {
        /// B ist übernommen, das erste eigene Bild fehlt noch: stumm, kein `.playing`.
        case awaitingPicture
        /// Das Bild ist freigegeben; die Zustimmung der Sitzung zum Ton steht aus oder wurde abgelehnt.
        case awaitingConsent
    }

    /// **Ein laufgebundener Zustand** statt sechs Merkern (Nutzerentscheid 1): Bildvorbehalt, Tonentscheidung,
    /// Stummauftrag und Uhrsperre sind zusammen diese Phase, auch beim Neuansatz.
    enum Handoff: Sendable, Equatable {
        case none
        case open(HandoffTicket, HandoffStage)
    }

    enum AudioConsent: Sendable, Equatable {
        case granted
        case denied
    }

    enum HandoffDecline: Sendable, Equatable {
        /// Das Medium hat keine Videospur: Der nahtlose Wechsel wird abgebrochen (Nutzerentscheid 2).
        case noPicture
    }

    /// Erwartet das Medium ein Bild? `unknown`, solange die Spurlage nicht gesichert ist (K5).
    enum PictureExpectation: Sendable, Equatable, CaseIterable {
        case expected
        case absent
        case unknown

        /// Die Erwartung aus den **abgelesenen** Spurlisten. Eine leere Videoliste beweist
        /// keine Bildlosigkeit: VLCKit 4 meldet einzelne Spurereignisse (Hinzufügen, Entfernen, Aktualisieren,
        /// Auswahl), aber kein Ende der Spurerkennung — eine Videospur kann nach der Audiospur erscheinen. Ein
        /// Spurereignis ist deshalb nur der Anlass, neu abzulesen, nie der Beleg. Ohne Abschlussbeleg gilt
        /// `unknown`, und der Wächter der Sitzung (4 s/10 s) fängt ein Medium ohne Bild.
        /// - Parameter discoveryComplete: Liegt ein belastbarer Beleg vor, dass die Spurerkennung zu Ende ist?
        ///   Die VLC-Engine kann ihn nicht liefern und übergibt `false`.
        public static func derive(audioTracks: Int, videoTracks: Int, discoveryComplete: Bool) -> PictureExpectation {
            if videoTracks > 0 { return .expected }
            return discoveryComplete && audioTracks > 0 ? .absent : .unknown
        }
    }

    /// Alles, was ein Lauf bewirken kann — je Zeile der Wirkungstabelle (Plan Abschnitt 1, G6).
    enum Effect: Sendable, Equatable, CaseIterable {
        case publishLoading
        case publishPlaying
        case publishPaused
        case clockSample
        case rememberConfirmedState
        case sendPause
        case sendPlay
        /// `seek` und `seekByArchivePromise` dürfen `play()` rufen (nie über `player.isPlaying`).
        case seekMayCallPlay
        case restoreTrackPlan
        case stallJudgement
        case endJudgement
        case synthesizeOpening
        /// Hörbar werden (`setAudioMuted(false)`): nur wenn weder eine Übernahmephase noch ein Stummhalten gilt
        /// (`audioHeld`). Eigene Wirkung (G6).
        case audible
        /// Die Ersatzuhr verankern (`wallClockAnchor` setzen) und starten: nur, solange der Lauf freigegeben ist
        /// (`playbackReleased`) — also nicht in einer Übernahmephase, bei Pausenwunsch oder nach Selbstanhalten.
        case anchorWallClock
        /// Bildfreigabe (Standbild weg, Vorgänger weg). Eigene Wirkung (G6).
        case releasePicture
        /// Abbau eines Players/einer Ressource: **immer erlaubt**, auch für abgelöste Läufe.
        case teardownResources
    }

    /// Aufgaben, die an einem Lauf hängen (G3).
    enum RunTask: Sendable, Equatable, CaseIterable {
        case tick
        case startDeadline
        case stallWatch
        case trackPlan
        case wallClock
        case pendingSeek
        case relativeSeek
    }

    /// Welche Aufgaben bei einem Startgrund enden und welche neu beginnen.
    struct TaskPlan: Sendable, Equatable {
        public let ends: [RunTask]
        public let begins: [RunTask]
    }

    /// Was die Engine veröffentlichen soll. Der Fehlertext gehört der App (lokalisiert).
    enum Publication: Sendable, Equatable {
        case loading
        case playing
        case paused
        case failed
        case ended
    }

    /// Aufträge an die Engine, in der Reihenfolge, in der sie auszuführen sind.
    enum Order: Sendable, Equatable {
        case publish(Publication)
        case bufferProgress(Float)
        case sendPause
        case sendPlay
        case sendStop
        /// **Der eine Stummauftrag.** Der Sollwert ist immer `audioHeld`; entstummt wird nur an zwei Gate-Stellen
        /// (Zustimmung, `requestPlay`), jeweils nur wenn `!audioHeld` (N3).
        case setAudioMuted(Bool)
        /// Übernahme: Die Engine fragt die Zustimmung der Sitzung zu **diesem** Ticket und meldet
        /// das Ergebnis mit `audioConsent(_:ticket:for:)` zurück. **Letzter Auftrag seiner Folge:** Veröffentlichung
        /// und Uhrstart liefert erst die Antwort des Gates — nichts Vorberechnetes läuft darüber hinaus.
        case requestAudioConsent(HandoffTicket)
        /// Die Übernahme ist gescheitert (B hat kein Bild): B ist vorher gestoppt, die Sitzung ruft neu ab.
        /// **Letzter Auftrag seiner Folge**, damit nie zwei Anbieterverbindungen gleichzeitig bestehen (N6, E3).
        case declineHandoff(HandoffTicket, HandoffDecline)
        case releasePicture
        /// **Der Rücksprung auf den Anfang** (B-930 D2-4, Nutzerentscheid U3b „immer an den Anfang“): `position = 0` bei **jeder**
        /// Übernahme unmittelbar vor `sendPlay`, dazu R-B1/R-B2 (B steht nach dem Fortsetzen mit stehendem Bild; höchstens einmal
        /// je Lauf über den gemeinsamen Verbrauchsmerker). Die Engine führt ihn über den Sprungweg des Gates aus
        /// (`requestSeek(rewindingToStart: true)`, K5); er gibt weder Ton noch „spielt“ noch Uhr frei, das Standbild bleibt stehen.
        case rewindToStart
        /// Nach dem Rücksprung läuft das Bild noch immer nicht (K4): der **vorhandene** Fehlerweg des Stillstands. Die Engine
        /// fragt den Neuansatz mit Stillstandsurteil (`requestRetry(.stalled)`); sein Budget endet in `.failed`.
        case restartStuckPicture
        /// **Stufe 1 des frühen Halts** (B-930 D2-4b): Die Engine friert die Stelle ein (nur beim ersten Anhalten eines Halts, K6a). Steht
        /// vor jedem ausgegebenen `sendPause` und beim Einordnen eines Selbstanhaltens, solange der Lauf nicht gereift ist; nie im
        /// Übernahmelauf. Die Engine führt nichts an VLC aus.
        case captureHeldLocation
        /// Sprung an die eingefrorene Haltestelle, **unmittelbar vor `.sendPlay`** — oder allein direkt nach einem unaufgeforderten
        /// Roh-`Playing`, dort vor jedem `publish(.playing)` (B1). Er gibt weder Ton noch „spielt“ noch Uhr frei (B4). Die Engine führt
        /// ihn über den Sprungweg des Gates aus (`requestSeek(resyncingHeld: true)`, K5).
        case resyncHeldPosition
        /// Echtes Live nach frühem Halt: neu öffnen statt fortsetzen. Ersetzt genau das `.sendPlay` (B4); die Engine führt es am Ende
        /// der äußersten Auftragsfolge als `requestRetry(cause: .heldResume)` aus.
        case reopenHeld
        case restoreTrackPlan
        /// Neuansatz per Anteil (TS): `position` setzen — beim **ersten** Roh-`Playing` des Laufs, vor
        /// Tempo/Spuren und vor dem Pausenbefehl. Trägt die Sprung-ID: Ist sie am
        /// Adapter-Eingang nicht mehr `seek.id`, ist der Auftrag ersetzt und zu verwerfen. Erst ab hier
        /// ist der Sprung aktiv (Frist, Landung); `beginSeekTask` folgt unmittelbar.
        case applyRelativeJump(fraction: Double, seekID: Int)
        case startWallClock
        case freezeWallClock
        case rememberConfirmedState
        /// Das Ende-Urteil auswerten (`PlaybackEndDecision.decideRunEnd`).
        case evaluateRunEnd
        /// **Der eine Auftrag, der alle Nebenläufe eines Laufs beendet:** Takt und Frist, Spurplan,
        /// offenen Sprung und Relativsprung verwerfen, Ersatzuhr einfrieren. Bei `terminal` endet auch
        /// die Stillstandswache; beim Neuansatz läuft sie weiter.
        case endRun(includesStallWatch: Bool)
        case beginTasks([RunTask])
        /// Takeover: B wird aktiv (Rollenwechsel zuerst).
        case switchRole
        /// Neue Zählerbasis für Bild, Ton und Daten.
        case resetCounterBase
        case openMedia(muted: Bool)
        case discardClockSamples
        case beginSeekTask
        case endSeekTask
        case rebaseClock(withExpectation: Bool)
    }

    struct Started: Sendable, Equatable {
        public let runID: RunID
        public let orders: [Order]
    }

    /// Der Start einer Übernahme: die Aufträge und das Ticket der Übernahmephase, zusammen (B-930 D2-4, K1).
    struct Takeover: Sendable, Equatable {
        public let started: Started
        public let ticket: HandoffTicket
    }

    enum RetryCause: Sendable, Equatable {
        /// Das Urteil der Statistik (`StallEvidenceTracker`). Nur `.stalled` verbraucht Budget.
        case stalled(StallEvidence.Verdict)
        /// Ein Lauf-Ende ohne Titelende (`decideRunEnd` → `.retry`).
        case runEnded
        /// Das Öffnen eines Neuansatzes schlug fehl: Der Versuch gilt als verbraucht.
        case openFailed
        /// Das Bild einer Übernahme steht auch nach dem Rücksprung (`.restartStuckPicture`, B-930 D2-4, K4). **Eigene Zulassung**
        /// statt `.stalled`: Der Beweis zählt schon im unbestätigten Lauf (`startedRaw`), das Stillstandsurteil verlangt aber ein
        /// je bestätigtes Medium und lehnte dort ab — das Sicherheitsnetz verpuffte.
        case stuckPicture
        /// Das Fortsetzen eines frühen Halts bei echtem Live (`.reopenHeld`, B-930 D2-4b). **Verbraucht kein Budget** und legt keine
        /// Folge-Epoche an; eine eigene Erlaubnis (`reopenGrants`) und ein Deckel je Medium ohne Reife (K4a) begrenzen es.
        case heldResume
    }

    enum RetryAnswer: Sendable, Equatable {
        case go(Started, RestartPoint.Plan)
        /// Deckel erreicht (oder Öffnen des ersten Laufs gescheitert): terminal `failed`.
        case giveUp([Order])
        /// Kein Neuansatz zulässig; nichts hat sich geändert.
        case refused
    }

    struct SeekAnswer: Sendable, Equatable {
        public let allowed: Bool
        /// Kennung dieses Sprungs. Rückläufe (Frist, Landung, Ortswiedergewinnung) tragen sie mit.
        public let seekID: Int?
        /// `play()` darf der Sprung aufrufen (kein Pausenwunsch, kein Fehler).
        public let mayCallPlay: Bool
        public let orders: [Order]
    }

    /// Befund des Fristtests (V3.4): wird zur geordneten Synthese verarbeitet (G9).
    struct SynthesisFinding: Sendable, Equatable {
        public var playerState: MissingEventRecovery.ObservedState
        public var mediaIsBound: Bool
        public var readBytesGain: Int
        public var displayedPicturesGain: Int
        public var audioGain: Int

        public init(
            playerState: MissingEventRecovery.ObservedState, mediaIsBound: Bool,
            readBytesGain: Int, displayedPicturesGain: Int, audioGain: Int = 0
        ) {
            self.playerState = playerState
            self.mediaIsBound = mediaIsBound
            self.readBytesGain = readBytesGain
            self.displayedPicturesGain = displayedPicturesGain
            self.audioGain = audioGain
        }
    }

    /// Eine Ablesung im Takt: Beleg, Ort und Ausgabezuwachs.
    struct Reading: Sendable, Equatable {
        public var evidence: StartEvidence.Reading
        /// Bestätigte Stelle (aus `CrediblePlaybackClock.provenTime` bzw. dem Anteil), falls vorhanden.
        public var location: RunLocation?
        /// Bild oder Ton sind seit der letzten Ablesung gewachsen (nur für das Budget, G8).
        public var outputGrew: Bool
        /// Erwartet das Medium ein Bild? Aus den Spurlisten abgeleitet (G5); `.unknown`, solange die Spurlage
        /// nicht gesichert ist (K5).
        public var picture: PictureExpectation
        /// Zeitstempel der Statistikprobe (monotone Uhr). **Nur eine echte, zeitgestempelte Probe kann den Bildbeweis einer
        /// Übernahme speisen** (K3): `nil` (Standardwert, Synthese, fehlende Statistik) ist kein negatives Urteil.
        public var uptime: TimeInterval?
        /// Zuwachs der verlorenen Bilder seit der Zählerbasis des Laufs (B-930 D2-4, N1).
        public var lostPicturesGain: Int
        /// Zuwachs der dekodierten Videobilder seit der Zählerbasis des Laufs (Zweig „gezeigte wachsen nicht“, M10e).
        public var decodedVideoGain: Int

        public init(
            evidence: StartEvidence.Reading, location: RunLocation? = nil, outputGrew: Bool = false,
            picture: PictureExpectation = .unknown, uptime: TimeInterval? = nil,
            lostPicturesGain: Int = 0, decodedVideoGain: Int = 0
        ) {
            self.evidence = evidence
            self.location = location
            self.outputGrew = outputGrew
            self.picture = picture
            self.uptime = uptime
            self.lostPicturesGain = lostPicturesGain
            self.decodedVideoGain = decodedVideoGain
        }
    }

    /// Die Aufgabenliste je Startgrund (G3). Retry lässt die Stillstandswache laufen: Das Budget lebt
    /// über den Neuansatz hinaus. Alle anderen Gründe beenden und beginnen sie neu — auch das Replay.
    static func taskPlan(for reason: StartReason) -> TaskPlan {
        let everything = RunTask.allCases
        switch reason {
        case .retry:
            return TaskPlan(ends: everything.filter { $0 != .stallWatch }, begins: [.tick, .startDeadline])
        case .load, .replay, .mediaChange, .takeover:
            return TaskPlan(ends: everything, begins: [.tick, .startDeadline, .stallWatch])
        }
    }
}
