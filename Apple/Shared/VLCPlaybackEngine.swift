import SwiftUI
import OSLog
import IPTVModels
import IPTVPlayback
import VLCKit

/// **Die eine Stelle, an der aus Einstellungen VLC-Optionen werden** (B-785).
///
/// Lebt in der App-Schicht, weil hier VLCKit lebt: `IPTVModels` traegt die Einstellungen als
/// Produktbegriffe und soll von Playern nichts wissen — stuende `:avcodec-hw=none` dort, machte
/// das Modell einen spaeteren Playerwechsel unnoetig teuer.
///
/// **Warum ein eigener Wert und keine Zeilen in `load`:** Die Zuordnung ist der einzige Pfad, auf
/// dem diese Einstellungen ueberhaupt wirken. Als reine Funktion ist sie pruefbar; im
/// Ladevorgang verstreut waere sie es nicht — die
/// urspruenglichen Tests waeren gruen geblieben, wenn jemand den Aufruf entfernt haette.
///
/// `resolve(from:)` nimmt die Defaults als Parameter statt `.standard` selbst zu lesen: Nur so
/// kann ein Test den unbelegten und den unbekannten Rohwert pruefen, ohne die Einstellungen des
/// laufenden Geraets anzufassen.
struct VLCPlaybackConfiguration: Equatable {
    /// Optionen, die beim OEFFNEN des Mediums gelten muessen — sie werden beim Aufbau des Dekoders
    /// ausgewertet, eine spaetere Aenderung erreicht den laufenden Titel nicht mehr.
    let mediaOptions: [String]
    /// Halbbild-Behandlung, am Player gesetzt statt als Medien-Option: Die Wahl bleibt damit an
    /// diesen einen Ladevorgang gebunden.
    let deinterlace: VLCDeinterlace
    /// VLCs eigener Standard auf Mobilgeraeten und der billigste Filter (B-670).
    let deinterlaceFilter = "blend"

    /// `requestHints` ohne Vorgabewert (B-893): Jede Aufrufstelle muss entscheiden, ob der Sender
    /// Header der Playlist trägt — ein stilles `nil` ließe ihn ohne sie öffnen. Die Werte sind
    /// geprüft (`StreamRequestHints.init?`: keine Steuerzeichen, begrenzte Länge) und werden nie
    /// protokolliert.
    static func resolve(from defaults: UserDefaults, requestHints: StreamRequestHints?) -> VLCPlaybackConfiguration {
        var options = [":network-caching=\(bufferLevel(in: defaults).networkCachingMilliseconds)"]
        if let userAgent = requestHints?.userAgent {
            options.append(":http-user-agent=\(userAgent)")
        }
        if let referer = requestHints?.referer {
            options.append(":http-referrer=\(referer)")
        }
        // **Im Werkszustand wird BEWUSST nichts gesetzt.** Eine gesetzte Option ist eine Aussage;
        // solange niemand umstellt, soll VLCs eigene Vorgabe gelten — auch wenn sie sich mit einer
        // kuenftigen VLCKit-Fassung aendert. Nur das Abschalten ist eine Nutzerentscheidung.
        if hardwareDecoding(in: defaults) == .disabled {
            options.append(":avcodec-hw=none")
        }
        return VLCPlaybackConfiguration(
            mediaOptions: options,
            deinterlace: deinterlaceMode(in: defaults)
        )
    }

    /// Ein unbelegter ODER unbekannter Rohwert faellt auf die Werkseinstellung zurueck — das deckt
    /// den Erststart genauso ab wie einen Wert aus einer aelteren oder neueren Fassung.
    private static func bufferLevel(in defaults: UserDefaults) -> PlaybackBufferLevel {
        defaults.string(forKey: PlaybackBufferSetting.key)
            .flatMap(PlaybackBufferLevel.init(rawValue:)) ?? .default
    }

    private static func hardwareDecoding(in defaults: UserDefaults) -> HardwareDecodingSetting {
        defaults.string(forKey: HardwareDecodingPreference.key)
            .flatMap(HardwareDecodingSetting.init(rawValue:)) ?? .default
    }

    /// Die Automatik aus B-670 bleibt der Werkszustand und ist seit B-785 uebersteuerbar — fuer
    /// Material, das faelschlich als Halbbild gekennzeichnet ist, und fuer Halbbild-Material, das
    /// sich nicht als solches ausweist.
    private static func deinterlaceMode(in defaults: UserDefaults) -> VLCDeinterlace {
        let setting = defaults.string(forKey: DeinterlacePreference.key)
            .flatMap(DeinterlaceSetting.init(rawValue:)) ?? .default
        switch setting {
        case .automatic: return .auto
        case .alwaysOn: return .on
        case .alwaysOff: return .off
        }
    }
}

/// `PlaybackEngine`-Implementierung über VLCKit 4. Lebt bewusst in der APP-Schicht (nicht im
/// SwiftPM-Package `IPTVCore`): VLCKit hängt als Binärziel nur an den App-Targets (B-930 D2-2), und
/// die Paket-Tests sollen es nicht auflösen müssen. T-005 hat NUR die AUSWAHL-/ERZEUGUNGS-Logik
/// konsolidiert (`PlaybackEngineFactory`-Protokoll im Package + `AppPlaybackEngineFactory` hier),
/// nicht diese Klasse selbst.
///
/// Für ts/rtsp/rtmp/dash/unknown-Streams (siehe
/// `EngineRouter`). Übernimmt die Coordinator-Logik des Phase-0-Spikes
/// (`VLCPlayerRepresentable.Coordinator`, IPTVPlayback/Spike) hinter das `PlaybackEngine`-Protokoll
/// — der Spike selbst bleibt bewusst unangetastet.
@MainActor
public final class VLCPlaybackEngine: NSObject, PlaybackEngine, VLCMediaDelegate {
    // Nicht `private`: `VLCPlaybackEngineClock.swift` setzt darauf das Tempo (SE-0169).
    var player: VLCMediaPlayer?
    weak var drawable: UIView?
    /// B-815: Die eine Zeichenfläche dieser Engine. VLC hängt seine Bildebene beim Start fest
    /// an genau eine View und zieht beim Wechsel von `player.drawable` nicht um. Baut SwiftUI
    /// die Videofläche neu (Duo-Falte schaltet die Anordnung um), wandert deshalb diese View in
    /// den neuen Rahmen, statt eine leere neue zu bekommen. Stark gehalten: die Engine lebt so
    /// lange wie das Bild, die Fläche hält die Engine nur schwach.
    var surfaceCanvas: UIView?

    /// B-555-Diagnose: Zustandswechsel der Engine protokollieren. Bis hierher gab es dafür keine
    /// Spur — bei einem hängenden Stream war am Gerät nicht ablesbar, was VLC überhaupt meldet.
    static let stateLogger = Log.engineState
    /// Nur Wechsel protokollieren: `.buffering` feuert bei gesunden Streams gehäuft.
    var lastLoggedRawEvent: VLC4SignalTranslator.Event?
    /// **Das Lauf-Gate** (B-930 D2-3b): der einzige Ort, der entscheidet, ob ein Lauf eine Wirkung haben
    /// darf. Das Relais stempelt jedes VLC-Ereignis beim Eingang mit Epoche und Rolle, das Gate prüft den
    /// Stempel an der Schreibstelle (hier im Hauptaktor) und liefert geordnete Aufträge, die
    /// `execute(_:)` ausführt. Nicht `private`: Die Erweiterungsdateien lesen es (SE-0169).
    var gate = PlaybackRunGate()
    var eventRelay: VLCPlayerEventRelay?
    var eventTask: Task<Void, Never>?
    /// Laufende Nummer je `load()` — bindet jede Engine-Zeile an genau den Ladevorgang, aus dem sie
    /// stammt. Ohne sie wären nach einem In-Place-Senderwechsel alle Zeilen ununterscheidbar.
    var loadGeneration = 0
    /// Der Parser der gemeinsamen Bibliothek (`mediaParser()`), einmal je Engine.
    var mediaParserStorage: VLCMediaParser?
    /// Nur für Tests gelesen (B-930 D1, H5): Eingangsmeldungen `Stopping`/`Stopped` des aktiven Laufs (nach der
    /// Herkunftsprüfung, vor der Übersetzung) — ein Stopp, den kein sichtbarer Zustand zeigt.
    var stoppedEventCount = 0
    /// Nur für Tests (B-930 D2-4): Wie oft hat die Engine einen Rücksprung der Übernahme ausgeführt (Start eingerechnet)?
    /// Das Protokoll trägt die Zeile `vlc-takeover-rewind` für die Geräteabnahme (Erwartung: 1 je Übernahme, jeder weitere
    /// ist R-B1 oder das Sicherheitsnetz R-B2).
    var takeoverRewindCount = 0
    /// Nur für Tests (H6, monotone Uhr `systemUptime`): „bereit“ von B, das `play()` der Übernahme, das erste `Stopping` des
    /// aktiven Laufs und der letzte Rücksprung. Das 50-ms-Polling der Tests kaschierte sonst ein zu frühes Ende (K9).
    var standbyReadyUptime: TimeInterval?
    var takeoverPlayUptime: TimeInterval?
    var firstStopUptime: TimeInterval?
    var lastRewindUptime: TimeInterval?
    /// Verschachtelungstiefe von `execute` und der Lauf, dessen Bild nach dem Rücksprung noch steht (`.restartStuckPicture`):
    /// Der Neuansatz ersetzt den Lauf und läuft erst, wenn die Folge des alten Laufs ganz ausgeführt ist.
    var executionDepth = 0
    var stuckPictureRestart: PlaybackRunGate.RunID?
    /// B-930 D2-4b (`VLCPlaybackEngineHeldResume.swift`): die beim Anhalten eingefrorene Stelle dieses Halts, das Ziel eines Sprungs
    /// in diesem Halt (K6c) und die Stelle des Gegenmittels für Stufe 3. Alle laufgebunden: `endRunTasks` löscht sie.
    var heldSnapshot: HeldSnapshot?
    var heldSeekTarget: HeldSeekTarget?
    var heldRemedyPoint: RestartPoint.Snapshot?
    /// Das ausgegebene `.reopenHeld` des Laufs; es läuft am Ende der äußersten Auftragsfolge.
    var heldReopenRequest: PlaybackRunGate.RunID?
    /// Das Neuöffnen wartet auf den belegten Abbau des alten Players: der neue Lauf und die Aufgabe, die auf `stopped`
    /// wartet. Solange es gesetzt ist, gehen keine Befehle an den sterbenden Player.
    var heldReopenWaitingFor: PlaybackRunGate.RunID?
    var heldReopenWait: Task<Void, Never>?
    /// Die im Warten eingegangene Stummschaltung (ein Pausenwunsch vor dem ersten `Playing`): Sie gilt für den neuen Player.
    var heldReopenMute = false
    /// Nur für Tests: Wie oft das Neuöffnen nach dem Warten wirklich geöffnet hat.
    var heldReopenOpenedCount = 0
    /// Nur für Tests: Der Stopp des alten Players beim Neuöffnen geschieht erst nach so vielen Sekunden (absichtlich verzögerter Abbau).
    var stopDelayForTesting: TimeInterval = 0
    /// Nur für Tests und die Geräteabnahme (Protokollzeilen `vlc-held-resync`, `vlc-held-reopen`, `vlc-held-clock-advanced`): wie oft
    /// das Gegenmittel ausgeführt, übersprungen oder die Uhr im Halt weitergelaufen ist.
    var heldResyncCount = 0
    var heldReopenCount = 0
    var heldSkippedCount = 0
    var heldClockAdvancedCount = 0
    /// B-810: die bevorzugte Tonspur höchstens einmal je Ladevorgang setzen — sonst würde jedes
    /// Nachzügler-`.playing` die manuelle Spurwahl im Track-Sheet wieder überschreiben.
    var didApplyPreferredAudio = false
    /// Ob der aktuelle Titel eine Film-/Serien-Wiedergabe ist — Live bleibt von der Sprachvorgabe
    /// ausgenommen (B-810 nennt Filme und Serien).
    /// Nicht `private`: Die Spurwahl wohnt in `VLCPlaybackEngineTracks.swift` (SE-0169 gilt nur je Datei).
    var appliesPreferredAudioLanguage = false
    /// B-811: Serien-Schlüssel für die gemerkte manuelle Tonspur; `nil` bei Film/Live.
    var currentAudioMemoryKey: String?

    /// **Genau ein Schreiber:** `publish(_:)` unten. Jede Zuweisung außerhalb dieser Datei scheitert am Compiler.
    public private(set) var state: PlaybackState = .idle {
        didSet {
            // VOR dem `yield`, damit die Protokollreihenfolge der Emissionsreihenfolge entspricht.
            if oldValue != state {
                Self.stateLogger.info(
                    """
                    vlc-mapped gen=\(self.loadGeneration, privacy: .public) \
                    from=\(oldValue.logToken, privacy: .public) \
                    to=\(self.state.logToken, privacy: .public)
                    """
                )
            }
            stateTap?(state)
            continuation.yield(state)
        }
    }
    /// Nur für Tests: sieht **jeden** veröffentlichten Zustand, auch den, den eine Abtastung auslassen würde.
    var stateTap: (@MainActor (PlaybackState) -> Void)?

    public var statePublisher: AsyncStream<PlaybackState> { stream }

    public let engineKind: EngineRouter.EngineKind = .vlc

    /// Wenn VLC `time`/`position` bei manchen VOD-Dateien tot bleiben, schätzen wir die Anzeige
    /// über die Wanduhr — Seek setzt den Anker neu (B-509). Nicht `private`: Die Zeitrechnung wohnt
    /// seit dem Längen-Gate in `VLCPlaybackEngineClock.swift` (SE-0169 gilt nur je Datei).
    var wallClockAnchor: Date?
    var wallClockBase: TimeInterval = 0
    /// Der zuletzt ausgelöste, von VLC noch nicht bestätigte Sprung. Solange er anhängt, zeigt
    /// `playbackTime` das Ziel — für Anzeige und nächsten Sprung. Gespeichert
    /// wird davon nichts (`progressEvidenceTime`). Wann er endet, entscheidet allein
    /// `SeekSettlementPolicy`.
    var pendingSeek: PendingSeek?
    /// B-930 D2-3: Der Lauf-Zustand (glaubwürdige Uhr, Spurplan, Zählerbasis, bestätigter Stand). Takt und
    /// Frist der verlorenen Ereignisse hängen am Lauf des Gates (`VLCPlaybackEngineRunControl.swift`).
    var run = VLCRunControl()
    var runTickTask: Task<Void, Never>?
    var missingEventTask: Task<Void, Never>?
    /// Offener Sprung der Engine-Seite (Zielart, Ausgangswerte, Proben) — gehört zur Sprung-ID des Gates.
    var seekTask: SeekTask?
    /// Ein Sprung, dessen Frist ohne Landung ablief: Der Ort wird nur über Zuwachs wiedergewonnen.
    var unconfirmedSeek: UnconfirmedSeek?
    /// Zählerbasis ist angefordert und wird beim Zuweisen des Mediums genommen (`openMedia`).
    var counterBasePending = false
    /// Der Sprung, den `beginSeekTask` als nächstes anlegt (vom Aufrufer vor `execute` gesetzt).
    var plannedSeek: PlannedSeek?
    /// Die Sprung-ID des automatischen Neuansatz-Sprungs (für den Landebeleg des Folgelaufs).
    var followUpSeekID: Int?
    /// Wie oft das Bildformat angewendet wurde (nur für Tests: G7, ein Parser-Rücklauf ändert nur das Bild).
    var gravityApplications = 0

    var stallWatchTask: Task<Void, Never>?
    /// Der Titel, der gerade läuft. Der Neuansatz öffnet genau ihn erneut.
    var currentMedia: MediaItem?
    /// Was nach einem Neuansatz wiederherzustellen ist, sobald VLC spielt.
    var pendingStallRestore: StallRestore?
    /// B-891 PR 3b (Steuerung in `VLCPlaybackEngineStallRecovery.swift`): offenes Anschlussfenster,
    /// das Medium, dessen Bilder und Rückrufe zählen (12.3), Archiv-Takt, Standbild (Plan 13) und
    /// die zuletzt gespielte Spurwahl — am Dateiende hat VLC die Spuren schon abgebaut.
    var seamlessSwitch: ArchiveSeamlessSwitch?
    var activeVLCMedia: VLCMedia?
    var archiveWatchTask: Task<Void, Never>?
    var archiveFreezeFrame = ArchiveFreezeFrame()
    var archiveTrackChoice: StallRestore?
    /// Eine Pause hält bis `play()` — auch über ein spätes VLC-Playing: Das Gate führt den Wunsch.
    var pauseWished: Bool { gate.pauseWished }
    /// B-891 PR 3c: Bibliothek, Trägeransicht und Übertragungswache je Player, dazu B (Vorausladen,
    /// Steuerung in `VLCPlaybackEngineClock.swift`).
    var archiveStandby = ArchiveStandbyEngineState()
    /// Die Zustimmung der Sitzung zur laufenden Übernahmephase: Ticket des Gates, Prüfung und Abbruchmeldung. **Außerhalb**
    /// von `ArchiveStandbyEngineState`, damit der Abbau des Players beim Neuansatz sie nicht mitnimmt.
    /// Gelöscht wird sie am Ende von `execute`, sobald das Gate kein Ticket mehr führt, und im Abbau (`teardown`).
    var handoffConsent: HandoffConsent?

    /// Dünner Kleber über die VLC-Uhr; fällt bei kaputter Uhr auf die Wanduhr zurück (B-509).
    ///
    /// **Ein reiner Getter** (B-930 D2-3b, Weg 20): Er schreibt weder Uhr noch Sprung noch Merker. Die
    /// Schreibzugriffe liegen im Takt (`sampleCredibleClock`, `resolveSeek`), und dort fragt das Gate.
    /// Während ein Sprung anhängt, steht die Anzeige am Ziel — bei nie brauchbarer Uhr läuft die Ersatzuhr.
    public var playbackTime: PlaybackTime? {
        guard player != nil, let (mapped, vlcUsable) = peekVLCClock() else { return nil }
        if gate.seek.stand == .pending, let pending = pendingSeek {
            let position = run.clock.everUsable ? pending.target : wallClockPosition
            return PlaybackTime.sanitized(position: position, duration: mapped.duration)
        }
        if vlcUsable { return mapped }

        // Z2: Spielbeleg ist der zuletzt empfangene Rohzustand, nicht `hasVideoOut` (bleibt nach `stop()` wahr).
        let showingVideo = gate.rawPlaying || state == .playing
        guard showingVideo, state != .paused else { return mapped }
        return PlaybackTime.sanitized(position: wallClockPosition, duration: mapped.duration)
    }

    public let allowsPiP = false

    /// B-669: Wiedergabetempo, **pro Wiedergabe**. `load()` baut einen frischen `VLCMediaPlayer`,
    /// der bei einfacher Geschwindigkeit startet — der Wert hier folgt dem und steht wieder auf
    /// `.normal`. Dasselbe Muster wie das Bildformat (B-461): Eine Tempowahl gilt dem Titel, den man
    /// gerade sieht, und soll den nächsten nicht heimlich mit verändern.
    public internal(set) var playbackRate: PlaybackRateChoice = .normal

    private let stream: AsyncStream<PlaybackState>
    private let continuation: AsyncStream<PlaybackState>.Continuation

    public override init() {
        let (stream, continuation) = AsyncStream.makeStream(of: PlaybackState.self)
        self.stream = stream
        self.continuation = continuation
        super.init()
        continuation.yield(.idle)
    }

    /// **Der einzige Schreiber für `state`** (B-930 D2-3b). Wer veröffentlichen will, geht über die Aufträge
    /// des Gates (`execute`); nur diese Funktion setzt den Wert.
    func publish(_ newState: PlaybackState) {
        state = newState
    }

    public func load(_ media: MediaItem) {
        PlaybackAudioSession.activate()
        teardownPlayer()
        heldReopenMute = false // eine Stummschaltung aus einem verworfenen Warten gilt nicht für den neuen Titel
        // Neuer Titel: Uhr, Spurplan und Belege des vorigen Titels gelten nicht mehr.
        run = VLCRunControl()
        seekTask = nil
        unconfirmedSeek = nil
        followUpSeekID = nil
        videoGravity = .fit
        // B-669: neuer Titel, neues Tempo — der frische Player startet bei einfacher Geschwindigkeit.
        playbackRate = .normal
        didApplyPreferredAudio = false
        appliesPreferredAudioLanguage = media.kind == .onDemand
        currentAudioMemoryKey = media.audioMemoryKey
        resetWallClock()
        currentMedia = media
        loadGeneration += 1
        Self.stateLogger.info("vlc-load gen=\(self.loadGeneration, privacy: .public)")
        // B-930 D2-3b: Ein neuer Titel beginnt einen Lauf im Gate; die Aufträge öffnen, melden `.loading`
        // und starten Takt und Frist in genau dieser Reihenfolge. Scheitert das Öffnen, ist der Lauf `failed`.
        guard let started = gate.begin(.load, generation: loadGeneration, profile: Self.profile(for: media)) else { return }
        execute(started, reason: .load, open: .fresh(media, startTime: nil))
    }

    public func play() {
        // Nach `.failed` (Fehler, aufgegebener Neuansatz) startet nichts mehr von selbst und auch nicht
        // auf `play()`: Das Medium braucht ein neues `load` (V2.4).
        guard !gate.hasFailed else { return }
        // Explizite Wiedergabe nach dem Ende ist ein Replay (B-604): Die
        // Terminalregel von `.ended` gilt NACHZÜGLERN, nicht der Nutzerabsicht. Der Replay beginnt einen
        // neuen Lauf im Gate (Aufgaben enden und beginnen neu, G3), auf demselben Player, ohne `stop()`.
        if gate.phase == .terminal(.ended), let media = currentMedia {
            invalidateArchiveTransfer()
            resetWallClock()
            run.clock.rebase(expectedStart: 0, vlcTimeAtRebase: rawVLCClockSeconds())
            run.followUp = nil
            guard let started = gate.begin(.replay, generation: loadGeneration, profile: Self.profile(for: media)) else { return }
            execute(started, reason: .replay, open: .reuse)
            return
        }
        // Das Gate entstummt selbst (`setAudioMuted(false)`), aber nur ohne Übernahmephase und Stummhalten; in einer
        // offenen Übernahmephase fragt es die Sitzung neu (Nutzerentscheid 3).
        execute(gate.requestPlay())
    }

    public func pause() {
        discardArchiveStandby() // B-891 PR 3c: B als Erstes verwerfen (Plan 11.1)
        // B-930 V2: `pause()` vor dem ersten `Playing` stoppt den 4.x-Player (M1, Z1). Das Gate führt den
        // Wunsch und gibt `pause()` erst nach dem ersten Roh-`Playing` aus; davor nur die Stummschaltung.
        // Außerhalb des Archivs hält eine Pause beim Laden zusätzlich stumm (B-899). Den Uhrstopp führt das Gate als
        // Auftrag an der Spitze der Pausenfolge mit (N5).
        //
        // **Im Archiv hält die Pause stumm** (B-930 D2-4, A7/A11): `holdsPause` ist dort immer wahr. Das Gate führt dann
        // `audioHeld`, der Archiv-Takt gleicht VLCs Stummschaltung dagegen ab, und Play entstummt über das Gate.
        let isArchive = currentMedia?.archiveSegmentDuration != nil
        let holds = ArchivePauseHold.holdsPause(isArchive: isArchive, state: state)
        execute(gate.requestPause(holdMute: holds))
    }

    public func seek(to seconds: TimeInterval) {
        discardArchiveStandby() // B-891 PR 3c: erst B schließen, dann die Range-Anfrage für A
        guard seconds.isFinite else { return }
        // Im Warten auf den Abbau gibt es keinen Player, der springen könnte; ein Sprung bliebe offen und unbestätigt.
        // Live ohne Archiv bietet keinen Sprung an, deshalb wird er abgelehnt statt vorgemerkt — sichtbar im Protokoll.
        guard heldReopenWaitingFor == nil else {
            Self.stateLogger.info("vlc-seek dropped=reopenWait gen=\(self.loadGeneration, privacy: .public)")
            return
        }
        // Jeder Archivsprung entwertet die Freigabe VOR beiden Sprungzweigen.
        invalidateArchiveTransfer(isSeek: true)
        let milliseconds = (seconds * 1000).rounded()
        let clampedMs = min(max(milliseconds, 0), Double(Int32.max))
        let clampedSeconds = clampedMs / 1_000
        if seekByArchivePromise(to: clampedSeconds) { return }
        // **Das Gate entscheidet, ob ein Sprung erlaubt ist** (Weg 4): Nach `.ended`/`.failed`, im Urteil und
        // ohne Lauf schreibt `seek` weder Sprung noch Uhr noch Budget und veröffentlicht nie selbst.
        let answer = gate.requestSeek(target: .seconds(clampedSeconds))
        guard answer.allowed else { return }
        noteSeekDuringHold(to: .seconds(clampedSeconds))
        // VOR den Befehlen lesen: Das ist der Stand, den VLC bis zur Landung weiter melden kann
        // und der deshalb nicht als Landung zählt. Ein neuer Sprung ersetzt den anhängigen.
        plannedSeek = PlannedSeek(kind: .seconds(clampedSeconds), clockAtIssue: peekVLCClock()?.time.position ?? 0)
        run.stallEvidence.reset() // ein Sprung ist kein Stillstand
        execute(answer.orders)
        // Manche VOD-Dateien reagieren auf `time`-Seek zuverlässiger über die Relativposition
        // (B-509 Scrub-Stop). Beides setzen; `play()` danach nur, wenn das Gate es erlaubt (V2.6, kein
        // Lesen von `player.isPlaying`).
        if let length = player?.media?.length.intValue, length > 0 {
            command(.position(clampedSeconds / (TimeInterval(length) / 1_000)))
        }
        command(.time(milliseconds: Int32(clampedMs)))
        if answer.mayCallPlay { command(.play) }
        wallClockBase = clampedSeconds
        // Pausiert, angehalten oder in der Übernahmephase steht die Wanduhr auf dem Ziel (das Gate fragt, nicht `state`).
        wallClockAnchor = wallClockMayAnchor ? Date() : nil
    }

    // MARK: - Bildformat (VLC-Controls v2, Protokoll seit B-461)

    /// Aktueller Bildformat-Modus — pro Wiedergabe, `load()` setzt auf `.fit` zurück.
    public private(set) var videoGravity: VideoGravity = .fit

    /// Bildformat (B-470): Crop für Füllen, `videoAspectRatio` für feste Ratios/Strecken.
    /// `scaleFactor` bleibt 0 — absolute Pixel-Skalierung (PR #99) erzeugte am Gerät ein Mini-Bild.
    public func setVideoGravity(_ gravity: VideoGravity) {
        videoGravity = gravity
        applyVideoGravity()
    }

    /// Auch von `VLCDrawableView.layoutSubviews()` bei JEDEM Bounds-Wechsel erneut aufgerufen —
    /// Crop- und Stretch-Strings hängen vom aktuellen Drawable-Seitenverhältnis ab.
    /// B-891 PR 3c (Plan 12.5): Im Archiv gilt das Bildformat auch für den vorausgeladenen Player;
    /// die Zuordnung je Player steht in `VLCPlaybackEngineClock.swift`.
    func applyVideoGravity() {
        gravityApplications += 1
        if let player { applyVideoGravity(on: player) }
        if let standby = archiveStandby.standby?.player { applyVideoGravity(on: standby) }
    }

    public func teardown() {
        handoffConsent = nil
        stopStallWatch()
        stopArchiveWatch()
        teardownPlayer()
        publish(.idle)
        continuation.finish()
    }

    /// Von `VLCVideoSurface.makeUIView`/`updateUIView` aufgerufen, sobald die Drawable-View bereit
    /// ist bzw. sich ändert — analog zu `Coordinator.attach`/`updateDrawable` im Spike.
    func attach(drawable view: UIView) {
        // B-891 PR 3c: Im Archiv zeichnet jeder Player in seine Trägeransicht; nur sie wandern mit.
        if attachArchiveCarriers(to: view) { return }
        drawable = view
        player?.drawable = view
        // Bounds können sich mit der Drawable geändert haben (Rotation, Erst-Attach).
        applyVideoGravity()
    }

    /// - Parameter abandoningRun: `true` löst den Lauf im Gate ab (`abandon()`): jede spätere Antwort ergibt
    ///   nichts. Ein Neuansatz ruft mit `false`, weil das Gate den neuen Lauf schon begonnen hat.
    func teardownPlayer(abandoningRun: Bool = true) {
        cancelHeldReopenWait()
        discardArchiveStandby() // B-891 PR 3c: B schließt, bevor etwas anderes öffnet (Plan 11.5)
        if abandoningRun {
            pendingStallRestore = nil
            execute(gate.abandon())
        }
        // Den Delegaten am eigenen Medienobjekt lösen (nicht an `player.media`).
        activeVLCMedia?.delegate = nil
        // B-930 D2-2: Die Ereigniskette zuerst schließen — ein verspätetes Ereignis dieses Players
        // erreicht den Hauptaktor nie mehr (der Strom ist beendet, die Aufgabe gekündigt).
        stopEventDelivery()
        // Takt und Frist des Laufs enden mit dem Player; ein laufendes Parsen wird abgebrochen, damit sein
        // Rückruf kein abgebautes Medium mehr trifft (Async-Tabelle „Parser").
        stopRunTasks()
        if let media = activeVLCMedia { mediaParserStorage?.cancelParsing(for: media) }
        // `stop()` ist in 4.x asynchron (`stop_async`); der Player lebt über `DeferredPlayerRelease` weiter.
        teardownCommand(on: player)
        player?.delegate = nil
        player?.drawable = nil
        // B-914: Ein eben erst geöffneter Player darf nicht sofort sterben — VLCs Abbau hinge
        // dann für immer, auf dem Hauptthread als eingefrorene App (`DeferredPlayerRelease`).
        if let player { DeferredPlayerRelease.release(player) }
        player = nil
        resetArchiveSeamlessState()
        // Die Entprellung des Roh-Logs gehört zur Lebensdauer GENAU DIESES Players.
        lastLoggedRawEvent = nil
        resetWallClock()
    }

    // MARK: - VLCMediaDelegate

    public nonisolated func mediaDidFinishParsing(_ aMedia: VLCMedia) {
        // **G7: Ein Parser-Rücklauf ändert nur das Bildformat und gilt medienweit** — über Fehler und Replay
        // desselben Objekts hinweg, ohne Wirkung auf den Laufzustand (kein Gate, kein `publish`). Nur für
        // das aktive Medium (Plan 12.3): Ein abgelöstes darf nichts mehr anstoßen.
        let media = ObjectIdentifier(aMedia)
        Task { @MainActor [weak self] in
            guard let self, self.activeVLCMedia.map(ObjectIdentifier.init) == media else { return }
            self.applyVideoGravity()
        }
    }

    public nonisolated func mediaMetaDataDidChange(_ aMedia: VLCMedia) {
        // Absichtlich leer — reine Beobachter-Semantik fürs Parse.
    }
}
