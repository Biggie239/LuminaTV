import Foundation
import UIKit
import IPTVModels
import IPTVPlayback
import VLCKit

/// Was ein Neuansatz vom laufenden Titel mitnimmt. Der neue Player startet sonst mit
/// Werkszustand, und die gewählte Tonspur oder das Tempo wären still verloren.
struct StallRestore {
    var rate: PlaybackRateChoice
    /// Ton: `.unknown` = keine Tonspur bekannt, dann wird nichts gesetzt (B-930 D1, A5).
    var audio: TrackSelection
    /// Untertitel: `.off` stellt „Aus" wieder her, auch das ist eine Wahl.
    var subtitle: TrackSelection
}

// Ausgelagert aus `VLCPlaybackEngine.swift` (Datei- und Typlängen-Gate): die Selbstheilung bei
// versiegtem Film (B-819). Die Entscheidung trifft `PlaybackStallWatch`, hier wird nur gemessen
// und ausgeführt.
extension VLCPlaybackEngine {
    /// Baut Medium und Player — gemeinsam für den normalen Start und den Neuansatz. `startTime` setzt VLC an
    /// dieser Stelle auf, statt am Anfang. Der Lauf hat das Gate **vorher** begonnen (Epoche und Stempel stehen).
    /// - Returns: `false`, wenn VLC kein Medium für die Adresse bauen konnte (4.x: `VLCMedia(url:)` ist
    ///   fehlbar). Dann ist weder ein Player noch ein Lauf entstanden.
    @discardableResult
    func openPlayer(for media: MediaItem, startTime: TimeInterval?) -> Bool {
        guard let (vlcMedia, configuration) = makeVLCMedia(for: media, startTime: startTime) else { return false }
        // B-819: Diagnoseprotokoll vor dem ersten Player anhängen — ohne Umgebungsvariable ein
        // reiner Lesezugriff auf eine Konstante.
        _ = VLCDiagnosticLogger.isInstalled
        // B-891 PR 3c (Plan 12.1): Im Archiv hat jeder Player eine eigene Bibliothek und Trägeransicht.
        let newPlayer = makeArchivePlayerIfNeeded(for: media) ?? VLCMediaPlayer()
        newPlayer.media = vlcMedia
        // B-930 D2-2: Ein Relais mit dem Stempel des Gate-Laufs als Delegat — VOR `play()`, sonst gingen
        // frühe Ereignisse verloren.
        startEventDelivery(for: newPlayer)
        activeVLCMedia = vlcMedia
        // B-670: Halbbild-Glättung als Automatik, ohne Bedienelement. `VLCDeinterlaceAuto` heißt in
        // libvlc: Der Filter läuft nur, wenn das Bildmaterial selbst als Halbbild gekennzeichnet
        // ist — ein sauberer Progressiv-Sender kostet dadurch nichts. Gesetzt am Player und nicht
        // als Medien-Option, damit die Wahl an diesen einen Ladevorgang gebunden bleibt.
        // `blend` ist VLCs eigener Standard auf Mobilgeräten: der billigste der Filter, und die
        // Kammartefakte an Bewegungskanten verschwinden damit bereits.
        // Halbbild-Behandlung am Player statt als Medien-Option: Die Wahl bleibt damit an diesen
        // einen Ladevorgang gebunden. Welcher Modus, entscheidet dieselbe pruefbare Zuordnung.
        newPlayer.setDeinterlace(configuration.deinterlace, withFilter: configuration.deinterlaceFilter)
        if archiveStandby.activeCarrier == nil, let drawable {
            newPlayer.drawable = drawable
        }
        player = newPlayer
        return true
    }

    /// **Die gemeinsame Medien-Funktion** für Laden, Selbstheilung und den Anschluss auf derselben
    /// Instanz (B-891 PR 3b, Plan 10.4): Optionen und Anfrage-Hinweise genau einmal zugeordnet.
    func makeVLCMedia(
        for media: MediaItem, startTime: TimeInterval?
    ) -> (VLCMedia, VLCPlaybackConfiguration)? {
        // B-930 D2-2: Fehlbar in 4.x — `nil` ergibt `.failed` beim Aufrufer, nie einen halben Start.
        guard let vlcMedia = VLCMedia(url: media.url) else { return nil }
        // **Alle Medien-Optionen kommen aus einer pruefbaren Zuordnung** (B-785):
        // Puffergroesse und Hardware-Dekodierung MUESSEN hier stehen und nicht am Player — sie
        // werden beim Oeffnen des Mediums ausgewertet, eine spaetere Aenderung erreicht den
        // laufenden Titel nicht mehr. Genau deshalb sagen die Hilfetexte, dass sie erst beim
        // naechsten gestarteten Titel wirken.
        //
        // Gelesen wird bei JEDEM Laden frisch, nicht einmal gespeichert — sonst zeigte eine
        // Umstellung erst nach einem Kaltstart Wirkung, und die Einstellung wirkte kaputt.
        let configuration = VLCPlaybackConfiguration.resolve(from: .standard, requestHints: media.requestHints)
        for option in configuration.mediaOptions {
            vlcMedia.addOption(option)
        }
        if let startTime {
            vlcMedia.addOption(":start-time=\(startTime)")
        }
        vlcMedia.delegate = self
        // Netzwerk-VOD: ohne Parse bleibt `length` oft 0 → kein Scrubber (B-509).
        //
        // **Bei Live entfällt er** (B-674): Dort gibt es keine Laufzeit und damit nichts zu spulen —
        // die Abfrage könnte gar nichts liefern, öffnet aber eine ZWEITE Verbindung zum Anbieter,
        // zusätzlich zu der, mit der gleich abgespielt wird. Beim Durchzappen ist das je Sender eine
        // Anfrage mehr, und genau diese Anfrageklasse hat einen Anbieter schon einmal für einen
        // ganzen Tag drosseln lassen (B-664).
        //
        // **Die Unterscheidung kommt vom Aufrufer, nicht aus der Adresse.** Sie an der Endung
        // festzumachen war der erste, zurückgenommene Versuch (`31bef657`): `.ts` ist eine Endung,
        // kein Live-Signal — ein endlicher MPEG-TS-Film hätte dadurch seinen Fortschrittsbalken
        // verloren.
        if media.kind != .live {
            // 4.x: Ein Parser je Bibliothek (wiederverwendbar), Ergebnis über `mediaDidFinishParsing`.
            // Beim Abbau bricht `teardownPlayer` das Parsen ab (`cancelParsing(for:)`); zusätzlich trägt der
            // Identitätsvergleich im Rückruf (ein abgelöstes Medium stößt nichts mehr an).
            _ = mediaParser().queue(vlcMedia, options: .parse)
        }
        return (vlcMedia, configuration)
    }

    /// Der Parser der gemeinsamen Bibliothek, einmal je Engine (D0a 3.1). Erst hier erzeugt, damit die
    /// Bibliothek nach dem Diagnoselogger entsteht (`VLCDiagnosticLogger.isInstalled` läuft vorher).
    func mediaParser() -> VLCMediaParser {
        if let existing = mediaParserStorage { return existing }
        let parser = VLCMediaParser(library: VLCLibrary.shared(), timeout: 8_000)
        mediaParserStorage = parser
        return parser
    }

    /// Nur Filme und Serienfolgen aus dem Netz. Live hat eigene Regeln für den Start, und eine
    /// geladene Datei kann nicht versiegen. Die Wache hängt am Lauf des Gates (`RunID`).
    func startStallWatchIfNeeded(for media: MediaItem, run runID: PlaybackRunGate.RunID) {
        stopStallWatch()
        guard media.kind == .onDemand, !media.url.isFileURL else { return }
        stallWatchTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled, let self else { return }
                // Eine Wache, die den Neuansatz überlebt, gilt dem **aktuellen** Lauf des Gates.
                guard let current = self.gate.current else { return }
                self.checkForStall(for: current)
            }
        }
    }

    func stopStallWatch() {
        stallWatchTask?.cancel()
        stallWatchTask = nil
    }

    /// Der aktuelle Neuansatz übernimmt die jüngste Wahl bis zur Übergabe an seinen Spurplan.
    /// Das gilt auch zwischen dem Öffnen des Ersatzplayers und seiner ersten Wiedergabemeldung.
    @discardableResult
    func noteChoiceBeforeTrackRestore(
        rate: PlaybackRateChoice? = nil, audio: TrackSelection? = nil, subtitle: TrackSelection? = nil
    ) -> Bool {
        guard gate.isRunning, var pending = pendingStallRestore else { return false }
        pending.rate = rate ?? pending.rate
        pending.audio = audio ?? pending.audio
        pending.subtitle = subtitle ?? pending.subtitle
        pendingStallRestore = pending
        return true
    }

    /// Einmal je Neuansatz, sobald VLC wieder spielt: Tempo wie vorher; die Spuren stellt der
    /// `TrackRestorePlan` wieder her — **sobald ihre Kennung erscheint** (in 4.x geht die Wahl bei neuem
    /// Medium verloren, und TS liefert die zweite Tonspur erst nach `Playing`).
    func restoreAfterStallRecoveryIfNeeded() {
        guard let restore = pendingStallRestore, player != nil else { return }
        pendingStallRestore = nil
        run.rememberedChoice = restore
        if restore.rate != .normal {
            setPlaybackRate(restore.rate)
        }
        run.trackRestore.arm(audio: restore.audio, subtitle: restore.subtitle, epoch: gate.activeEpoch)
        applyTrackRestoreStep()
    }
}

/// Standbild für den Anschluss (B-891 PR 3b, Plan 13): eine UIKit-Momentaufnahme der
/// Zeichenfläche, keine Datei.
struct ArchiveFreezeFrame {
    var snapshot: UIView?
    /// Momentaufnahmen dieses Mediums (`ArchiveFreezeFramePolicy.capturesDue`).
    var capturesTaken = 0
    weak var view: VLCFreezeFrameView?
}

// MARK: - Anschluss auf derselben Instanz (B-891 PR 3b, Plan K4b, 10.4, 12.3)

extension VLCPlaybackEngine {
    /// Wechselt nach dem Ende eines Archiv-Abschnitts auf demselben `VLCMediaPlayer` das Medium.
    /// Verlässt `.ended` ausdrücklich — nicht über `play()`, das im Ende-Zustand `stop()` ruft und
    /// die alte Datei neu startete. Zurückgesetzt: Uhrbelege, `pendingSeek`, Ende-Belege,
    /// Medienreferenz. Übernommen: Player, Bildausgabe, Bildformat (Player-Eigenschaft) und die
    /// zuletzt gespielte Spurwahl; fehlt eine Spur im neuen Medium, behält VLC die Vorgabe.
    /// Eine gehaltene Pause verhindert den Wechsel (die Sitzung lädt dann pausiert neu).
    public func continueSeamlessly(with media: MediaItem) -> Bool {
        discardArchiveStandby() // PR 3c: B als Erstes verwerfen (Plan 11.1)
        guard gate.phase == .terminal(.ended), !gate.pauseWished, let player, media.kind == .live,
              media.archiveSegmentDuration != nil, currentMedia?.archiveSegmentDuration != nil else { return false }
        guard let (vlcMedia, configuration) = makeVLCMedia(for: media, startTime: nil) else { return false }
        activeVLCMedia?.delegate = nil
        resetWallClock()
        currentMedia = media
        run.resetForNewMedium() // Uhr, Folge-Epoche und Spurwunsch gehörten dem alten Medium
        // Derselbe Wiederherstellungsweg wie nach einem Neuansatz: beim ersten `.playing`.
        pendingStallRestore = archiveTrackChoice
        archiveFreezeFrame.capturesTaken = 0
        seamlessSwitch = ArchiveSeamlessSwitch()
        // PR 3c: Ein übernommener Player, der hier weiterläuft, gibt seinen Vorgänger jetzt frei.
        retireArchiveStandbyReveal()
        invalidateArchiveTransfer()
        loadGeneration += 1
        Self.stateLogger.info("vlc-continue gen=\(self.loadGeneration, privacy: .public)")
        player.setDeinterlace(configuration.deinterlace, withFilter: configuration.deinterlaceFilter)
        // B-930 D2-2 (V3.1): erst die neue Epoche und der neue Stempel (`begin(.mediaChange)`), dann das Medium
        // (`openMedia`). Ein `Stopped` des beendeten Mediums trägt noch den alten Stempel und fällt am Gate; auf
        // ein ausbleibendes `Stopped` wartet nichts (M5b).
        guard let started = gate.begin(.mediaChange, generation: loadGeneration, profile: Self.profile(for: media)) else {
            return false
        }
        execute(started, reason: .mediaChange, open: .mediaChange(vlcMedia))
        startArchiveWatchIfNeeded()
        return true
    }

    /// Hat das aktuelle Medium ein eigenes Bild gezeigt (Plan 10.1, M0)?
    ///
    /// **B-930 D2-4 (K8): der laufgebundene Bildbeleg des Gates.** Engine und Sitzung lesen denselben Beleg — das erste
    /// eigene Bild dieses Laufs gegen die Zählerbasis, nie ein Bild aus dem Vorladen. Er ersetzt die
    /// Statistik des Medienobjekts, die ein Bild vor dem Lauf mitzählen konnte (auch dort war es nie `player.media`).
    public var hasDisplayedPictureOfCurrentMedia: Bool {
        player != nil && gate.ownPictureShown
    }

    /// Rohzustand-Eingang für den Archiv-Anschluss: Fehler oder Stopp von A verwerfen B, bevor `.failed`
    /// gemeldet wird (Plan 12.4). Die Bindung an den aktiven Player und den aktuellen Lauf hat vorher das Relais
    /// mit dem Stempel und das Gate erledigt; eine gehaltene Pause, das Anschlussfenster und die Zustände
    /// entscheidet das Gate (Wunsch, Phase), nicht mehr diese Datei.
    func noteArchiveRawEvent(_ event: VLC4SignalTranslator.Event) {
        if event == .error || (event == .stopped && state != .ended) { discardArchiveStandby() }
    }

    /// **Weg 23, der einzige Fensterschließer** (B-930 D2-4): Das Fenster schließt im Auftrag `.releasePicture` des Gates und
    /// sonst nirgends. Der Auftrag ist die Erlaubnis — er kommt für einen Medienwechsel und eine Übernahme erst nach dem
    /// eigenen Bild des Laufs (`releaseNeedsOwnPicture`), und genau einmal. Standbild weg, Stelle wieder gültig, B nach vorn.
    /// **Veröffentlicht nichts selbst** (L16): `.playing` kommt als Auftrag des Gates. Steht die Engine schon auf `.playing`
    /// (der Ton hat den Medienwechsel vor dem Bild bestätigt), stellt sie der Sitzung die Bestätigung ein zweites Mal zu: Ihr
    /// Fenster schließt mit `.playing` **und** Bildbeleg, und sonst fehlte der Anlass, es zu schließen (K8).
    func closeSeamlessWindowOnRelease() {
        guard seamlessSwitch != nil, player != nil, let current = gate.current else { return }
        seamlessSwitch = nil
        hideArchiveFreezeFrame()
        // PR 3c (Plan 12.5): erst jetzt B nach vorn, A weg.
        retireArchiveStandbyReveal()
        Self.stateLogger.info("vlc-continue-picture gen=\(self.loadGeneration, privacy: .public)")
        if state == .playing, gate.permits(.publishPlaying, for: current) { publish(.playing) }
    }

    /// **`.rewindToStart`** (U3b: bei jeder Übernahme vor `play()`; R-B1/R-B2, K5): B steht nach dem Halten, oder das Bild steht. Der Rücksprung ist ein Sprung des
    /// Gates: erst Lauf und Erlaubnis (`requestSeek(rewindingToStart:)`), **dann** die Übertragung entwerten (die Datei wird
    /// neu gelesen), dann beide Auftragsfolgen des Gates mit dem Befehl dazwischen, die Landung sofort (für diesen Weg gibt es
    /// keine verlässliche VLC-Zeit zur Landungsprüfung, wie bei `seekByArchivePromise`; das belegt keine erfolgreiche
    /// Wiederaufnahme — den Nachweis führt der neue Bildbeweis). Kein `mute`, kein `publish`, kein eigenes `play()`: Das
    /// Standbild bleibt stehen, Ton, „spielt“ und Uhr kommen allein aus den Aufträgen des Gates.
    func rewindTakeoverToStart() {
        let answer = gate.requestSeek(rewindingToStart: true)
        guard answer.allowed, let seekID = answer.seekID, let current = gate.current else {
            // Ein Rückfall muss wirken oder sichtbar scheitern: Das Gate lehnt ihn ab, wenn der Lauf ersetzt,
            // beendet oder im Urteil ist — dann gibt es keinen Rücksprung, und das Protokoll sagt es.
            Self.stateLogger.info("vlc-takeover-rewind refused gen=\(self.loadGeneration, privacy: .public)")
            return
        }
        invalidateArchiveTransfer(isSeek: true)
        execute(answer.orders)
        command(.position(0))
        execute(gate.settleSeek(SeekStand.Reading(rule: .landed), seekID: seekID, for: current))
        // Die Ersatzuhr beginnt bei 0 und wird nur verankert, wenn das Gate es erlaubt (offene Übernahmephase, Pause).
        wallClockBase = 0
        wallClockAnchor = wallClockMayAnchor ? Date() : nil
        takeoverRewindCount += 1
        lastRewindUptime = ProcessInfo.processInfo.systemUptime
        // Die Zahlen des Urteils, das den Rücksprung auslöste (B-986); der Start-Rücksprung hat keins („proof=-“).
        let proof = gate.lastPictureProofWindow.map {
            "shown=\($0.displayedPictures) lost=\($0.lostPictures) decoded=\($0.decodedVideo) window=\($0.seconds)"
        } ?? "-"
        Self.stateLogger.info(
            "vlc-takeover-rewind gen=\(self.loadGeneration, privacy: .public) proof=\(proof, privacy: .public)"
        )
    }

    /// Takt nur im Archiv: Spurwahl merken, Standbild vor dem Ende, im Fenster den Bildnachweis
    /// abfragen (VLC meldet nach dem ersten Bild nicht zwingend einen neuen Zustand).
    func startArchiveWatchIfNeeded() {
        stopArchiveWatch()
        guard currentMedia?.archiveSegmentDuration != nil else { return }
        archiveWatchTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                let interval: Duration = self?.seamlessSwitch == nil ? .milliseconds(500) : .milliseconds(100)
                try? await Task.sleep(for: interval)
                guard !Task.isCancelled, let self else { return }
                self.archiveWatchTick()
            }
        }
    }

    func stopArchiveWatch() {
        archiveWatchTask?.cancel()
        archiveWatchTask = nil
    }

    private func archiveWatchTick() {
        // Der Abgleich der Stummschaltung steht **vor** der Fenstersperre (K8): Er gilt auch, solange das Fenster offen ist.
        enforceArchiveMute()
        // Im offenen Fenster setzen Spurmerken und neue Standbildaufnahmen aus; das Fenster schließt nur `.releasePicture`.
        if seamlessSwitch != nil { return }
        observeArchiveTransfer(nowUptime: ProcessInfo.processInfo.systemUptime)
        guard state == .playing, let player, player.isPlaying else { return }
        archiveTrackChoice = StallRestore(
            rate: playbackRate, audio: currentAudioSelection, subtitle: currentSubtitleSelection
        )
        let due = ArchiveFreezeFramePolicy.capturesDue(
            positionFraction: player.position, promisedDuration: currentMedia?.archiveSegmentDuration,
            hasVideoOutput: gate.rawPlaying, isPlaying: player.isPlaying
        )
        guard due > archiveFreezeFrame.capturesTaken else { return }
        archiveFreezeFrame.capturesTaken = due
        captureArchiveFreezeFrame()
    }

    /// Der Player wird abgebaut oder neu geladen: nichts vom Anschluss überlebt ihn.
    func resetArchiveSeamlessState() {
        seamlessSwitch = nil
        activeVLCMedia = nil
        archiveTrackChoice = nil
        resetArchiveFreezeFrame()
        resetArchiveStandbyPlayers()
    }
}

// MARK: - Standbild (B-891 PR 3b, Plan 13, Nutzerentscheid R3)

extension VLCPlaybackEngine {
    /// Hält das aktuelle Bild der Zeichenfläche als UIKit-Momentaufnahme fest
    /// (`snapshotView(afterScreenUpdates: false)`). **Bewusst nicht VLCs `saveVideoSnapshot`:** Der
    /// wirft eine Objective-C-Ausnahme, sobald VLC die Bildausgabe abgebaut hat, und dieses Rennen
    /// mit dem VLC-Thread lässt sich von Swift aus weder verhindern noch fangen (Absturz in M0).
    /// UIKit wirft hier nicht; schlimmstenfalls kommt `nil` oder ein schwarzes Bild zurück.
    ///
    /// **Ungemessen (Messpunkt Geräteabnahme M2):** ob die Momentaufnahme den Bildinhalt von VLCs
    /// OpenGL-/Metal-Ebene wirklich enthält oder nur Schwarz zeigt — auf iPhone und Apple TV.
    func captureArchiveFreezeFrame() {
        guard let canvas = drawable, canvas.window != nil, !canvas.bounds.isEmpty else { return }
        archiveFreezeFrame.snapshot = canvas.snapshotView(afterScreenUpdates: false)
    }

    /// Zeigt das Standbild über der Fläche — keine Bedienung, nicht fokussierbar.
    func showArchiveFreezeFrame() {
        guard let snapshot = archiveFreezeFrame.snapshot, let canvas = drawable else { return }
        let view = archiveFreezeFrame.view ?? VLCFreezeFrameView(frame: canvas.bounds)
        view.show(snapshot)
        if view.superview !== canvas {
            view.removeFromSuperview()
            canvas.addSubview(view)
        }
        canvas.bringSubviewToFront(view)
        archiveFreezeFrame.view = view
    }

    func hideArchiveFreezeFrame() {
        archiveFreezeFrame.view?.removeFromSuperview()
        archiveFreezeFrame.view = nil
        archiveFreezeFrame.snapshot = nil
    }

    /// Ein Sprung, ein neues Medium oder der Abbau: Ein vorhandenes Standbild gilt nicht mehr.
    func resetArchiveFreezeFrame() {
        hideArchiveFreezeFrame()
        archiveFreezeFrame.capturesTaken = 0
    }
}
