import Foundation
import OSLog
import IPTVModels
import IPTVPlayback
import VLCKit

// Ausgelagert aus `VLCPlaybackEngine.swift` (Datei- und Typlängen-Gate): alles, was mit der
// Zeitrechnung zu tun hat — die Ersatzuhr aus B-509 und das Wiedergabetempo aus B-669. Beide
// hängen zusammen, seit die Uhr mit dem Tempo skaliert; getrennt von der Player-Steuerung
// lassen sie sich als ein Thema lesen.

extension VLCPlaybackEngine {
    // MARK: - Wanduhr (B-509)

    var wallClockPosition: TimeInterval {
        PlaybackTime.wallClockPosition(
            base: wallClockBase, elapsedRealTime: elapsedRealTimeSinceAnchor,
            rateFactor: playbackRate.factor
        )
    }

    /// Verstrichene **Echtzeit** seit dem Anker — die Umrechnung in Medienzeit macht
    /// `PlaybackTime.wallClockPosition` (B-669: sie hängt am eingestellten Tempo).
    private var elapsedRealTimeSinceAnchor: TimeInterval {
        wallClockAnchor.map { Date().timeIntervalSince($0) } ?? 0
    }

    func resetWallClock() {
        wallClockAnchor = nil
        wallClockBase = 0
        pendingSeek = nil
    }

    func freezeWallClock() {
        guard wallClockAnchor != nil else { return }
        // Mit dem AKTUELLEN Tempo verbuchen — beim Tempowechsel ist das noch das alte, und genau
        // darauf beruht die Neuverankerung in `setPlaybackRate` (B-669).
        wallClockBase = PlaybackTime.wallClockPosition(
            base: wallClockBase, elapsedRealTime: elapsedRealTimeSinceAnchor,
            rateFactor: playbackRate.factor
        )
        wallClockAnchor = nil
    }

    /// Darf die Ersatzuhr jetzt verankert werden? Das Gate sagt nein, solange beim Takeover die Tonentscheidung
    /// aussteht — **jede** Schreibstelle der Verankerung fragt hier.
    var wallClockMayAnchor: Bool {
        guard let run = gate.current else { return false }
        return gate.permits(.anchorWallClock, for: run)
    }

    func resumeWallClock() {
        if wallClockAnchor == nil, wallClockMayAnchor { wallClockAnchor = Date() }
    }

    // MARK: - VLC-Uhr lesen

    /// EINE Probe der VLC-Uhr samt Lebendigkeitsurteil (B-509) — **ohne Nebenwirkung** (Weg 20). Dass die Uhr
    /// für das Medium je brauchbar war, hält `CrediblePlaybackClock.everUsable`, gespeist aus dem Takt.
    func readVLCClock() -> (time: PlaybackTime, usable: Bool)? {
        peekVLCClock()
    }

    /// Die Probe **ohne Nebenwirkung**: liest die Uhr, übernimmt aber nichts.
    func peekVLCClock() -> (time: PlaybackTime, usable: Bool)? {
        guard let player else { return nil }
        let mapped = PlaybackTime.fromVLCClock(
            timeMs: Int(player.time.intValue),
            lengthMs: Int(player.media?.length.intValue ?? 0),
            positionFraction: player.position
        )
        let usable = mapped.position > 0.25 || player.time.intValue > 250
        return (mapped, usable)
    }

    // MARK: - Belege für Fortschritt und Ende-Gate

    /// Begründung am Protokoll und an `SeekSettlementPolicy.progressEvidence`: Während eines
    /// anhängigen Sprungs wird nichts gespeichert — außer die VLC-Uhr war für dieses Medium
    /// noch nie brauchbar (B-509).
    public var progressEvidenceTime: PlaybackTime? {
        // Kein Schreiben mehr im Getter: Der bestätigte Stand liegt im Gate. Ein offener oder unbestätigter
        // Sprung entzieht den Beleg (Plan Abschnitt 3); die Ausnahme tote Uhr (B-509) hängt an `everUsable`.
        SeekSettlementPolicy.progressEvidence(
            displayed: playbackTime, clockEverUsable: run.clock.everUsable,
            seekPending: !gate.seek.hasConfirmedLocation
        )
    }

    public var isAwaitingSeekLanding: Bool { gate.seek.stand == .pending && run.clock.everUsable }

    // MARK: - Archiv-Abschnitt (B-891, Plan K3/13)

    /// Relative Stelle 0…1 — im Archiv die verlässliche Größe (VLCs Zeit stimmt nach einem
    /// Positionssprung nicht, M0). `nil`, solange VLC keine Stelle meldet — und im
    /// Anschlussfenster (PR 3b): Bis zum ersten Bild kann die Stelle noch die des alten Mediums sein.
    public var mediaPositionFraction: Double? {
        guard seamlessSwitch == nil, let position = player?.position, position.isFinite, position > 0 else { return nil }
        return position
    }

    /// Sprung in einem Archiv-Abschnitt: Ohne `parse` kennt VLC keine Länge, ein Zeitsprung
    /// scheitert (gemessen). Dann setzt die Engine die Position aus der zugesagten Länge und
    /// keinen Zeitsprung. Kein `pendingSeek`: Dessen Landungsprüfung liest VLCs Zeit, die nach
    /// einem Positionssprung nicht stimmt; die Sitzung zeigt die Stelle aus der Position.
    /// - Returns: `false`, wenn der gewohnte Weg gilt (bekannte Länge, kein Archiv, kein Player).
    func seekByArchivePromise(to seconds: TimeInterval) -> Bool {
        let lengthMs = player?.media?.length.intValue ?? 0
        guard player != nil, let fraction = ArchiveTimeline.enginePosition(
            forSeconds: seconds, knownLengthSeconds: TimeInterval(lengthMs) / 1_000,
            promisedDuration: currentMedia?.archiveSegmentDuration
        ) else { return false }
        // Dieselbe Frage wie `seek` (Weg 5): das Gate erlaubt den Sprung und sagt, ob er `play()` rufen darf.
        let answer = gate.requestSeek()
        guard answer.allowed, let seekID = answer.seekID, let current = gate.current else { return true }
        noteSeekDuringHold(to: .fraction(fraction)) // ein Sprung im Halt hat Vorrang vor der eingefrorenen Stelle (K6c)
        execute(answer.orders)
        command(.position(fraction))
        // Kein offener Sprung der Engine-Seite: Dessen Landungsprüfung liest VLCs Zeit, die nach einem Positionssprung nicht
        // stimmt; die Sitzung zeigt die Stelle aus der Position. Das Gate führt ihn deshalb sofort als gelandet (wie bisher).
        execute(gate.settleSeek(SeekStand.Reading(rule: .landed), seekID: seekID, for: current))
        // Ein Standbild von vor dem Sprung zeigte am Dateiende das falsche Bild.
        resetArchiveFreezeFrame()
        // Eine vorhandene Bildausgabe ist kein Spielwunsch: Pausiert bleibt pausiert.
        if answer.mayCallPlay { command(.play) }
        wallClockBase = seconds
        wallClockAnchor = wallClockMayAnchor ? Date() : nil
        return true
    }

    // MARK: - Wiedergabetempo (B-669)

    /// Setzt das Tempo am laufenden Player. Ohne Player wird der Wunsch nur gemerkt; der nächste
    /// `load()` setzt ihn ohnehin zurück, sodass daraus kein Zustand entstehen kann, der Bedienung
    /// und Engine auseinanderlaufen lässt.
    public func setPlaybackRate(_ choice: PlaybackRateChoice) {
        // **Erst verbuchen, dann umstellen** (B-509): Die Ersatzuhr schreibt die bisherige Zeit mit dem alten Tempo fest.
        // Sonst sprängen beim Wechsel die Position und der gespeicherte Weiterschauen-Punkt.
        let clockWasRunning = wallClockAnchor != nil
        freezeWallClock()
        noteChoiceBeforeTrackRestore(rate: choice)
        run.rememberedChoice?.rate = choice
        playbackRate = choice
        if clockWasRunning { resumeWallClock() }
        // Das Tempo erreicht den Player nur, wenn der Lauf läuft; sonst wird es beim ersten Roh-`Playing`
        // des Spurplans gesetzt (`restoreTrackPlan`).
        if let current = gate.current, gate.permits(.restoreTrackPlan, for: current) { player?.rate = choice.factor }
    }
}

// MARK: - VLC-Diagnoseprotokoll (B-819)

/// Schreibt mit, **welcher Teil von VLC wann wie schwer etwas gemeldet hat** — nur, wenn der
/// Prozess mit `LUMINA_VLC_DIAGNOSE` gestartet wurde. Der Meldungstext selbst wird nie
/// geschrieben, auch nicht gekürzt oder gezählt (`PlaybackDiagnosticLog`): Er kann die
/// Stream-Adresse samt Zugang tragen. Ohne die Variable entsteht keine Instanz, und an VLCs
/// Protokollierung ändert sich nichts. Mit ihr ERSETZT dieser Logger VLCs Logger-Liste — ein
/// roher Konsolen-Logger daneben schriebe die Adressen im Klartext.
///
/// Liegt in dieser Datei, weil eine neue Datei in `Apple/Shared` einen Eingriff in die
/// eingecheckte Projektdatei verlangt (XcodeGen-Hazard).
///
/// VLC ruft `handleMessage` von eigenen Threads. Der einzige Zustand ist die Stufe, und die ist
/// unveränderlich: Das Protokoll verlangt `level` als schreibbar, der Setter verwirft den Wert.
final class VLCDiagnosticLogger: NSObject, VLCLogging, Sendable {
    private let fixedLevel: VLCLogLevel

    var level: VLCLogLevel {
        get { fixedLevel }
        // swiftlint:disable:next unused_setter_value
        set {}
    }

    private init(level: VLCLogLevel) {
        fixedLevel = level
    }

    func handleMessage(_ message: String, logLevel: VLCLogLevel, context: VLCLogContext?) {
        guard logLevel.rawValue <= fixedLevel.rawValue else { return }
        // `message` bleibt bewusst unberührt — siehe Typ-Doku.
        let module = PlaybackDiagnosticLog.moduleLabel(context?.module)
        Log.vlcDiagnostic.notice(
            "vlc-lib level=\(logLevel.rawValue, privacy: .public) module=\(module, privacy: .public)"
        )
    }

    /// Einmal je Prozess: hängt den Logger an VLCs gemeinsame Bibliothek, falls angefordert.
    /// Der Zugriff auf diese Konstante IST die Installation; `load` liest sie vor dem ersten
    /// Player.
    static let isInstalled: Bool = {
        guard let logger = makeIfRequested() else { return false }
        VLCLibrary.shared().loggers = [logger]
        Log.vlcDiagnostic.notice("vlc-lib diagnose=an level=\(logger.fixedLevel.rawValue, privacy: .public)")
        return true
    }()

    /// Ein Logger je Bibliothek, falls angefordert — auch für die eigenen Archiv-Bibliotheken
    /// (B-891 PR 3c, Plan 12.6), die sonst nichts protokollierten.
    static func makeIfRequested() -> VLCDiagnosticLogger? {
        guard let requested = PlaybackDiagnosticLog.level(environment: ProcessInfo.processInfo.environment),
              let level = VLCLogLevel(rawValue: Int32(requested.rawValue)) else { return nil }
        return VLCDiagnosticLogger(level: level)
    }
}
// MARK: - Vorausladen (B-891 PR 3c, Plan K4c, 11.2, 11.3, 12.1–12.6, 13)
//
// Liegt in dieser Datei neben dem Diagnoseprotokoll, weil eine neue Datei in `Apple/Shared` einen
// Eingriff in die eingecheckte Projektdatei verlangt (XcodeGen-Hazard), und weil der
// Mithörer denselben Vertrag erfüllt wie `VLCDiagnosticLogger`: nie Text, nie eine Adresse.

/// **Mithörer einer Archiv-Bibliothek** (Plan 11.2 Punkt 2, 12.1, 12.6): erkennt die
/// „end of stream"-Meldung der Stream-Filter-Kette (`ArchiveTransferSignal.objectType`) und gibt nur ein Ja/Nein an das Signal weiter —
/// der Text wird im Speicher verglichen und nie geschrieben, weil andere Meldungen Adressen samt
/// Zugang tragen. VLC ruft `handleMessage` auf eigenen Threads; das Signal ist dafür gebaut.
final class VLCArchiveTransferLogger: NSObject, VLCLogging, Sendable {
    private let signal: ArchiveTransferSignal

    /// Die Meldung ist eine Debug-Meldung; nur auf dieser Stufe kommt sie an (Kosten: Messpunkt V10).
    var level: VLCLogLevel {
        get { .debug }
        // swiftlint:disable:next unused_setter_value
        set {}
    }

    init(signal: ArchiveTransferSignal) {
        self.signal = signal
    }

    func handleMessage(_ message: String, logLevel: VLCLogLevel, context: VLCLogContext?) {
        signal.receive(objectType: context?.objectType, message: message, nowUptime: ProcessInfo.processInfo.systemUptime)
    }
}

/// Der vorausgeladene Player mit allem, was nur ihm gehört (Plan 12.8: vollständig getrennter
/// Vorbereitungszustand).
struct ArchiveStandbyPlayer {
    let player: VLCMediaPlayer
    let library: VLCLibrary
    let carrier: VLCArchiveCarrierView
    let media: VLCMedia
    let item: MediaItem
    /// Bs eigenes Relais (Rolle `standby`, V3.2) und sein Empfang: Bs Ereignisse erreichen den
    /// Zustandsstrom vor der Übernahme nie (Plan 11.3).
    let relay: VLCPlayerEventRelay
    let eventTask: Task<Void, Never>
    let signal: ArchiveTransferSignal
    /// Die Generation der Sitzung.
    let generation: Int
    var lifecycle = ArchiveStandbyLifecycle()
}

/// Der abgelöste Player A zwischen Übernahme und erstem Bild von B: Er bleibt sichtbar (bzw. das
/// Standbild über ihm), bis B ein eigenes Bild belegt (Plan 12.5).
struct ArchiveStandbyRetiree {
    let player: VLCMediaPlayer
    let library: VLCLibrary?
    let carrier: VLCArchiveCarrierView?
}

/// Archivzustand der Engine je Player. Gilt nur, solange ein Archiv-Abschnitt läuft; `teardownPlayer`
/// setzt alles zurück.
struct ArchiveStandbyEngineState {
    /// Bibliothek und Trägeransicht des aktiven Players; `nil` außerhalb des Archivs.
    var activeLibrary: VLCLibrary?
    var activeCarrier: VLCArchiveCarrierView?
    var activeSignal = ArchiveTransferSignal()
    var transferWatch = ArchiveTransferWatch()
    var lastTransferSampleUptime: TimeInterval?
    var lastSeekUptime: TimeInterval?
    /// Die Generation, für die alle drei Zeichen zusammenkamen.
    var transferCompleteGeneration: Int?
    /// Lesezähler von A, als die Freigabe erkannt wurde (K6): Wächst er danach, liest A erneut, und die Freigabe ist überholt.
    var transferCompleteReadBytes: UInt32?
    /// Die Position über 1,0 wurde für dieses Medium schon protokolliert.
    var loggedPositionOverrun = false
    var standby: ArchiveStandbyPlayer?
    var status: ArchiveStandbyStatus = .none
    var retiree: ArchiveStandbyRetiree?
}

extension VLCPlaybackEngine: ArchiveStandbyCapable {
    // MARK: Übertragungsende (Plan 11.2, 12.1)

    /// Restlaufzeit aus Position × zugesagter Länge — VLCs Zeit stimmt nach einem Positionssprung
    /// nicht (Plan 13).
    ///
    /// **Position über 1,0** (B-930 D2-4, M10a): Läuft VLCs Uhr der zugesagten Länge voraus (nach einem langen Halten) oder
    /// liefert der Anbieter mehr als zugesagt, liegt die Position über 1. Das ist **keine fehlende Stelle**, sondern „am oder
    /// hinter dem zugesagten Ende“: Die Restzeit ist 0. Sie fällt damit unter die untere Fenstergrenze (6 s) — kein Vorausladen,
    /// die sichere Richtung —, bleibt aber ein Messwert, den die Übertragungswache und die Sitzung sehen. Ein stilles `nil`
    /// ließe die Wache stumm und `isArchiveTransferComplete` ohne Begründung falsch. Nur eine nicht endliche oder negative
    /// Position bleibt `nil`; das Überschreiten wird einmal je Medium protokolliert.
    private var archiveRemainingTime: TimeInterval? {
        guard let player, let promised = currentMedia?.archiveSegmentDuration, promised > 0 else { return nil }
        let fraction = player.position
        guard fraction.isFinite, fraction >= 0 else { return nil }
        guard fraction <= 1 else {
            if !archiveStandby.loggedPositionOverrun {
                archiveStandby.loggedPositionOverrun = true
                Self.stateLogger.info("vlc-archive-position-over gen=\(self.loadGeneration, privacy: .public)")
            }
            return 0
        }
        return (1 - fraction) * promised
    }

    /// Hat A seit der erkannten Freigabe erneut gelesen (K6)? Dann ist die Freigabe überholt: Die „end of stream“-Zeile
    /// belegt nur die **beobachtete Leseruhe**, nicht eine allgemeine Exklusivität der Anbieterverbindung (M7, M10g).
    private var transferReleaseIsOvertaken: Bool {
        guard let recorded = archiveStandby.transferCompleteReadBytes, let media = activeVLCMedia else { return false }
        return UInt32(truncatingIfNeeded: media.statistics.readBytes) != recorded
    }

    public var isArchiveTransferComplete: Bool {
        guard let complete = archiveStandby.transferCompleteGeneration,
              complete == archiveStandby.activeSignal.generation,
              state == .playing, pendingSeek == nil, seamlessSwitch == nil, archiveStandby.retiree == nil,
              !transferReleaseIsOvertaken,
              let remaining = archiveRemainingTime else { return false }
        return remaining >= ArchiveTransferWatch.windowLowerBound
    }

    public var archiveStandbyStatus: ArchiveStandbyStatus { archiveStandby.status }

    /// E1: Das Medium hat je ein Bild gezeigt (Gate-Merker, überlebt Neuansatz und Replay).
    public var mediumShowedPicture: Bool { gate.mediumShowedPicture }

    /// E3 (G5, K5): Erwartet das Medium ein Bild? Wird im Takt und bei jedem Ereignis des Laufs **neu abgelesen**; ein
    /// Spurereignis ist nur der Anlass, nie der Beleg. VLCKit 4 (4.0.0-a26, Quellen im SwiftPM-Checkout) kennt kein
    /// Ende der Spurerkennung — `mediaPlayerTrackAdded/Removed/Updated/Selected` melden einzelne Spuren (mit Typ), doch keines
    /// sagt „keine weitere Spur“. Eine leere Videoliste bleibt
    /// deshalb `unknown` (ohne Zeitschwelle); den Fall ohne Bild beendet der Wächter der Sitzung.
    public var pictureExpectation: PlaybackRunGate.PictureExpectation {
        guard let player else { return .unknown }
        return .derive(audioTracks: player.audioTracks.count, videoTracks: player.videoTracks.count, discoveryComplete: false)
    }

    /// Füttert `ArchiveTransferWatch` im Sekundentakt (aus dem Archiv-Takt). Auch pausiert, damit
    /// eine Pause die Zählerfolge sicher unterbricht.
    func observeArchiveTransfer(nowUptime: TimeInterval) {
        guard archiveStandby.activeCarrier != nil, seamlessSwitch == nil, archiveStandby.retiree == nil,
              let media = activeVLCMedia,
              let remaining = archiveRemainingTime else { return }
        if let last = archiveStandby.lastTransferSampleUptime, nowUptime - last < 0.95 { return }
        archiveStandby.lastTransferSampleUptime = nowUptime
        let statistics = media.statistics
        let sample = ArchiveTransferWatch.Sample(
            remaining: remaining,
            hasEndOfStreamMessage: archiveStandby.activeSignal.hasEndOfStreamForCurrentGeneration,
            readBytes: UInt32(truncatingIfNeeded: statistics.readBytes),
            demuxReadBytes: UInt32(truncatingIfNeeded: statistics.demuxReadBytes),
            // Aus dem veröffentlichten Zustand, nicht aus `player.isPlaying` (M7): Dessen Wert läuft dem Zustand nach. Den
            // unmittelbaren Pausenwunsch (`pauseWished`) behält die Probe, weil der veröffentlichte Zustand nachlaufen kann (K6).
            isPlaying: state == .playing && !pauseWished,
            hasPendingSeek: pendingSeek != nil,
            secondsSinceLastSeek: archiveStandby.lastSeekUptime.map { nowUptime - $0 }
        )
        let generation = archiveStandby.activeSignal.generation
        guard archiveStandby.transferWatch.observe(sample, nowUptime: nowUptime),
              archiveStandby.transferCompleteGeneration != generation else { return }
        archiveStandby.transferCompleteGeneration = generation
        archiveStandby.transferCompleteReadBytes = UInt32(truncatingIfNeeded: statistics.readBytes)
        Self.stateLogger.info("vlc-archive-transfer-complete gen=\(self.loadGeneration, privacy: .public)")
    }

    /// **Die eine Stelle, die eine Übertragungsfreigabe entwertet** (Plan 12.1):
    /// vor jedem Aufruf, nach dem A erneut lesen kann — jeder Sprung (gleich ob über die zugesagte
    /// oder eine bekannte Länge), Medienwechsel, Neustart nach dem Ende und Spurwechsel. Neue
    /// Generation, Sperrfrist, Zählerfolge und Freigabe verworfen; fertig ist die Übertragung erst
    /// wieder mit vollständig neuen Belegen; ein vorbereitetes oder bereites B wird zuerst verworfen.
    /// Außerhalb des Archivs ein No-op.
    func invalidateArchiveTransfer(isSeek: Bool = false) {
        guard archiveStandby.activeCarrier != nil else { return }
        // Erst B verwerfen, dann A mutieren: Ein schon geöffnetes B samt Verbindung darf nicht
        // weiterlaufen, während A erneut liest. Die Übernahme ruft diese
        // Stelle nicht — dort ist B schon zu A geworden.
        discardArchiveStandby()
        let now = ProcessInfo.processInfo.systemUptime
        archiveStandby.activeSignal.advanceGeneration(nowUptime: now)
        archiveStandby.transferWatch.reset()
        archiveStandby.transferCompleteGeneration = nil
        archiveStandby.transferCompleteReadBytes = nil
        archiveStandby.lastTransferSampleUptime = nil
        archiveStandby.lastSeekUptime = isSeek ? now : nil
    }

    // MARK: Bibliothek und Trägeransicht je Player (Plan 11.3, 12.1, 12.6)

    /// Eigene Bibliothek mit eigenem Mithörer. Ist die Diagnose angefordert, hängt ihr Logger in
    /// derselben Liste; der Mithörer verdrängt ihn nicht und hängt nicht an `VLCLibrary.shared()`.
    static func makeArchiveLibrary(signal: ArchiveTransferSignal) -> VLCLibrary {
        let library = VLCLibrary(options: [])
        var loggers: [any VLCLogging] = [VLCArchiveTransferLogger(signal: signal)]
        if let diagnostic = VLCDiagnosticLogger.makeIfRequested() { loggers.insert(diagnostic, at: 0) }
        library.loggers = loggers
        return library
    }

    /// Im Archiv: Player A an eigener Bibliothek, gezeichnet in eine eigene Trägeransicht.
    func makeArchivePlayerIfNeeded(for media: MediaItem) -> VLCMediaPlayer? {
        guard media.kind == .live, media.archiveSegmentDuration != nil else { return nil }
        let signal = ArchiveTransferSignal()
        let library = Self.makeArchiveLibrary(signal: signal)
        let newPlayer = VLCMediaPlayer(library: library)
        let carrier = VLCArchiveCarrierView()
        newPlayer.drawable = carrier
        archiveStandby.activeSignal = signal
        archiveStandby.activeLibrary = library
        archiveStandby.activeCarrier = carrier
        arrangeArchiveCarriers()
        return newPlayer
    }

    // MARK: Vorbereiten, Übernehmen, Verwerfen (Plan 11.3, 12.2, 12.5)

    public func prepareArchiveStandby(_ media: MediaItem, generation: Int) -> Bool {
        // K6: Eine überholte Freigabe (A liest wieder) wird **beim Öffnen** verworfen; fertig ist die Übertragung erst wieder
        // mit vollständig neuen Belegen.
        if transferReleaseIsOvertaken {
            archiveStandby.transferWatch.reset()
            archiveStandby.transferCompleteGeneration = nil
            archiveStandby.transferCompleteReadBytes = nil
            return false
        }
        guard archiveStandby.standby == nil, isArchiveTransferComplete, !pauseWished,
              media.kind == .live, media.archiveSegmentDuration != nil,
              currentMedia?.archiveSegmentDuration != nil else { return false }
        let signal = ArchiveTransferSignal()
        let library = Self.makeArchiveLibrary(signal: signal)
        let standbyPlayer = VLCMediaPlayer(library: library)
        // Dieselbe Medien-Funktion wie beim Laden (Plan 10.4), dazu pausierter Start.
        guard let (vlcMedia, configuration) = makeVLCMedia(for: media, startTime: nil) else { return false }
        // `:start-paused` läuft in 4.x mit weiterlaufender Uhr (D0b 4b, M8): Bei der Übernahme springt B
        // vor dem `play()` an den Anfang (`rewindToStart`, Gate, U3b).
        vlcMedia.addOption(":start-paused")
        let carrier = VLCArchiveCarrierView()
        carrier.isHidden = true
        standbyPlayer.drawable = carrier
        standbyPlayer.media = vlcMedia
        standbyPlayer.setDeinterlace(configuration.deinterlace, withFilter: configuration.deinterlaceFilter)
        reserveCommand(.mute(true), on: standbyPlayer)
        // Rolle `standby`: Ein Ereignis, das B so gestempelt hat, steuert nie den aktiven Zustand —
        // auch nicht, wenn es erst nach der Übernahme verarbeitet wird.
        let relay = VLCPlayerEventRelay(stamp: .init(epoch: gate.activeEpoch, role: .standby))
        standbyPlayer.delegate = relay
        archiveStandby.standby = ArchiveStandbyPlayer(
            player: standbyPlayer, library: library, carrier: carrier, media: vlcMedia, item: media,
            relay: relay, eventTask: Self.makeEventTask(for: relay, engine: self),
            signal: signal, generation: generation
        )
        archiveStandby.status = .preparing(generation: generation)
        arrangeArchiveCarriers()
        applyVideoGravity(on: standbyPlayer)
        Self.stateLogger.info("vlc-standby-prepare gen=\(self.loadGeneration, privacy: .public)")
        reserveCommand(.play, on: standbyPlayer)
        return true
    }

    /// Bs Ereignisse vor der Übernahme — nur für B, nie für den Zustandsstrom. Das Ereignis trägt
    /// seinen Zustand vom Eingang mit (B-912: Nicht erst im Hauptaktor-Schritt danach lesen, sonst
    /// läse der spätere Schritt schon `buffering`, und „bereit“ ginge verloren).
    func handleArchiveStandbyEvent(_ stamped: VLCPlayerEventRelay.StampedEvent, generation: Int) {
        // Schreibstelle: Rolle und Generation. Ein aktiv gestempeltes Ereignis gehört nicht hierher.
        guard stamped.stamp.role == .standby,
              var standby = archiveStandby.standby, standby.generation == generation else { return }
        // Spuren und Puffer sind kein Zustand von B (Spurereignisse sind nie ein Beleg für die Spurlage, K5): Die Abbildung
        // und die Tabelle des Lebenslaufs stehen im Paket (`ArchiveStandbyLifecycle.note(event:)`).
        guard standby.lifecycle.note(event: stamped.event) else { return }
        switch standby.lifecycle.phase {
        case .preparing:
            archiveStandby.standby = standby
        case .ready:
            archiveStandby.standby = standby
            archiveStandby.status = .ready(generation: generation)
            standbyReadyUptime = ProcessInfo.processInfo.systemUptime
            applyArchiveSettings(to: standby.player)
            Self.stateLogger.info("vlc-standby-ready gen=\(self.loadGeneration, privacy: .public)")
        case .failed:
            // Abgelehnt oder gescheitert: Verbindung sofort schließen, die Sitzung erfährt es am Status.
            archiveStandby.standby = nil
            archiveStandby.status = .failed(generation: generation)
            release(standby)
            Self.stateLogger.info("vlc-standby-failed gen=\(self.loadGeneration, privacy: .public)")
        }
    }

    /// Die Übernahme (G6, K3): Alles wird **vor** dem ersten Eingriff geprüft; bei jeder Ablehnung bleibt A unverändert.
    /// Die Antwort ist typisiert, die Sitzung verwirft in dem Fall ihr neues Fenster und ruft einmal neu ab.
    public func takeOverArchiveStandby(
        generation: Int, mayStartAudio: @escaping @MainActor () -> Bool, declined: @escaping @MainActor () -> Void
    ) -> ArchiveTakeoverAnswer {
        guard gate.phase == .terminal(.ended), !gate.pauseWished, let previous = player,
              let standby = archiveStandby.standby, standby.generation == generation,
              standby.lifecycle.phase == .ready else { return .notReady }
        // E2 gibt es nur mit gesicherter Spurlage (K5); VLCKit 4 liefert keinen Abschlussbeleg (siehe
        // `pictureExpectation`). Ein Medium ohne Bild geht deshalb über die Übernahme und endet im Wächter der Sitzung.
        guard mayStartAudio() else { return .denied }
        // Generation der Übernahme VOR jedem Aufruf an B (Plan 12.1, 12.3).
        standby.signal.advanceGeneration(nowUptime: ProcessInfo.processInfo.systemUptime)
        // A: Ereigniskette schließen, Delegat lösen — alles, was A noch meldet, erreicht niemanden mehr.
        stopEventDelivery()
        previous.delegate = nil
        activeVLCMedia?.delegate = nil
        archiveStandby.retiree = ArchiveStandbyRetiree(
            player: previous, library: archiveStandby.activeLibrary, carrier: archiveStandby.activeCarrier
        )
        archiveStandby.standby = nil
        archiveStandby.status = .none
        archiveStandby.activeLibrary = standby.library
        archiveStandby.activeCarrier = standby.carrier
        archiveStandby.activeSignal = standby.signal
        archiveStandby.transferWatch.reset()
        archiveStandby.transferCompleteGeneration = nil
        archiveStandby.transferCompleteReadBytes = nil
        archiveStandby.loggedPositionOverrun = false
        archiveStandby.lastTransferSampleUptime = nil
        archiveStandby.lastSeekUptime = nil
        currentMedia = standby.item
        resetWallClock()
        run.resetForNewMedium()
        archiveFreezeFrame.capturesTaken = 0
        seamlessSwitch = ArchiveSeamlessSwitch(dropsStalePause: true)
        pendingStallRestore = nil
        loadGeneration += 1
        Self.stateLogger.info("vlc-standby-takeover gen=\(self.loadGeneration, privacy: .public)")
        // **Reihenfolge des Gates (G6):** Rollenwechsel → neue Zählerbasis → belegtes Öffnen (stumm) → Rücksprung auf 0 → `play()`.
        // Nie `.loading`: kein neuer Versuch, kein Zap-Zaun. B bleibt stumm, bis das Gate nach seinem eigenen Bild und
        // der Zustimmung der Sitzung den Ton freigibt.
        //
        // **K1/B11: Nach dem irreversiblen Umbau gibt es keine Ablehnung mehr.** `beginTakeover` ist total: Es liefert den Start
        // und das Ticket zusammen und kann weder `nil` noch ein fehlendes Ticket ergeben. Alles, was die Übernahme ablehnen
        // kann, steht oben vor dem ersten Eingriff.
        let takeover = gate.beginTakeover(generation: loadGeneration, profile: Self.profile(for: standby.item))
        // Die Zustimmung steht vor dem ersten Auftrag fest: Ein fehlender Eintrag hieße „abgelehnt".
        handoffConsent = HandoffConsent(ticket: takeover.ticket, ask: mayStartAudio, declined: declined)
        execute(takeover.started, reason: .takeover, open: .takeover(standby))
        startArchiveWatchIfNeeded()
        return .taken
    }

    /// `.switchRole`: B wird aktiv (Hauptaktor, VOR dem Abspielen von B): neue Epoche (das Gate hat sie begonnen), neuer
    /// Stempel am Relais. Bereits eingereihte Ereignisse behalten den Stempel `standby` und steuern nichts.
    func switchRoleForTakeover(_ context: VLCOrderContext) {
        guard case .takeover(let standby)? = context.open else { return }
        player = standby.player
        eventRelay = standby.relay
        eventTask = standby.eventTask
        if let stamp = gate.activeStamp { standby.relay.restamp(stamp) }
    }

    /// `.openMedia` bei der Übernahme: B hat schon geöffnet (er stand pausiert bereit, `.ready`); es kommt kein
    /// neues `Opening`. Das Gate belegt das Öffnen bei der Bestätigung (`openingSynthesized`).
    func adoptStandby(_ standby: ArchiveStandbyPlayer) {
        activeVLCMedia = standby.media
        // Einstellungen direkt bei der Übernahme noch einmal abgleichen (Plan 12.5) — nur Spuren, die B kennt.
        applyArchiveSettings(to: standby.player)
        standby.carrier.isHidden = false
        arrangeArchiveCarriers()
    }

    public func discardArchiveStandby() {
        archiveStandby.status = .none
        guard let standby = archiveStandby.standby else { return }
        archiveStandby.standby = nil
        release(standby)
        Self.stateLogger.info("vlc-standby-discard gen=\(self.loadGeneration, privacy: .public)")
    }

    /// Synchron: Beobachter lösen, stoppen, Trägeransicht entfernen. B war pausiert und stumm.
    private func release(_ standby: ArchiveStandbyPlayer) {
        standby.eventTask.cancel()
        standby.relay.finish()
        standby.player.delegate = nil
        standby.media.delegate = nil
        mediaParserStorage?.cancelParsing(for: standby.media) // Parser-Abbruch beim Abbau
        reserveCommand(.stop, on: standby.player)
        standby.player.drawable = nil
        standby.carrier.removeFromSuperview()
        DeferredPlayerRelease.release(standby.player) // B-914: frisch geöffnetes B hinge sonst im Abbau
    }

    /// Gibt den abgelösten Player A frei und holt B nach vorn.
    func retireArchiveStandbyReveal() {
        guard let retiree = archiveStandby.retiree else { return }
        archiveStandby.retiree = nil
        reserveCommand(.stop, on: retiree.player)
        retiree.player.drawable = nil
        retiree.carrier?.removeFromSuperview()
        DeferredPlayerRelease.release(retiree.player) // B-914
        arrangeArchiveCarriers()
    }

    /// Aus `teardownPlayer` (nach dem Stopp des aktiven Players): nichts vom Archiv überlebt ihn.
    func resetArchiveStandbyPlayers() {
        discardArchiveStandby()
        retireArchiveStandbyReveal()
        archiveStandby.activeCarrier?.removeFromSuperview()
        archiveStandby = ArchiveStandbyEngineState()
    }
}
