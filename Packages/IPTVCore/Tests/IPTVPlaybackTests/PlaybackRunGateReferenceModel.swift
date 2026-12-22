import Foundation
import Testing
@testable import IPTVPlayback

/// B-930 D2-3b (Neuentwurf N8, K1, K2, K4, K7): **Unabhängiges Referenzmodell** des Lauf-Gates für die
/// Alphabet-Tests. Es ist aus den Tabellen des Plans geschrieben (Übernahmephase N2/K1, Befehlsbuch N4/K2,
/// Uhrsperre N5/K4), nicht aus dem Gate-Code: eigene Zustände, eigene Namen, kein Aufruf des Gates. Der Prüfstand
/// (`Harness`) führt dasselbe Symbol am Gate und am Modell aus und vergleicht Aufträge und Abfragen.
enum RefTok: Hashable, CustomStringConvertible {
    case sendPause, sendPlay, sendStop
    case pubPlaying, pubPaused
    case clockStart, clockFreeze
    case mute(Bool)
    case ask, decline
    case releasePicture
    case open(muted: Bool)
    /// D2-4: Rücksprung und der Fehlerweg nach erfolglosem Rücksprung (Testdarstellung, K10).
    case rewind, stuckRetry
    /// D2-4b: das Gegenmittel des frühen Halts (Einfrieren, Sprung an die Haltestelle, Neuöffnen).
    case capture, resync, reopen

    var description: String {
        switch self {
        case .sendPause: "sendPause"
        case .sendPlay: "sendPlay"
        case .sendStop: "sendStop"
        case .pubPlaying: "publish(.playing)"
        case .pubPaused: "publish(.paused)"
        case .clockStart: "startWallClock"
        case .clockFreeze: "freezeWallClock"
        case .mute(let flag): "mute(\(flag))"
        case .ask: "requestAudioConsent"
        case .decline: "declineHandoff"
        case .releasePicture: "releasePicture"
        case .open(let muted): "openMedia(muted: \(muted))"
        case .rewind: "rewindToStart"
        case .stuckRetry: "restartStuckPicture"
        case .capture: "captureHeldLocation"
        case .resync: "resyncHeldPosition"
        case .reopen: "reopenHeld"
        }
    }

    // Nur die Aufträge, die das Modell beschreibt; alles andere (Spurplan, Sprungaufgaben, Zählerbasis …) ist
    // für diese Tabellen ohne Belang.
    // swiftlint:disable:next cyclomatic_complexity
    init?(_ order: PlaybackRunGate.Order) {
        switch order {
        case .sendPause: self = .sendPause
        case .sendPlay: self = .sendPlay
        case .sendStop: self = .sendStop
        case .publish(.playing): self = .pubPlaying
        case .publish(.paused): self = .pubPaused
        case .startWallClock: self = .clockStart
        case .freezeWallClock: self = .clockFreeze
        case .setAudioMuted(let flag): self = .mute(flag)
        case .requestAudioConsent: self = .ask
        case .declineHandoff: self = .decline
        case .releasePicture: self = .releasePicture
        case .openMedia(let muted): self = .open(muted: muted)
        case .rewindToStart: self = .rewind
        case .restartStuckPicture: self = .stuckRetry
        case .captureHeldLocation: self = .capture
        case .resyncHeldPosition: self = .resync
        case .reopenHeld: self = .reopen
        default: return nil
        }
    }
}

/// Das Eingabe-Alphabet. Jedes Symbol ist ein Aufruf am Gate (Rohereignis, Beleg, Befehl, Laufwechsel, Antwort).
enum RefSymbol: String, CaseIterable, CustomStringConvertible {
    // Rohereignisse
    case rawPlaying, rawPaused, bufferEdge
    // Belege
    case evAudio, evClock, evData, evPicture, evPictureNoGrowth, evAudioNoVideo
    // Zeitgestempelte Statistikproben (D2-4, K10): Sie tragen **Raten**, nie das erwartete Urteil. Je Probe vergehen 0,5 s.
    // `evFlow`: Bilder laufen (je Probe +6 gezeigt, 0 verloren); `evStuck`: das Bild steht (+6 gezeigt, +13 verloren);
    // `evFlowNoVideo`: dieselbe Probe, die Videospur ist noch unbekannt; `evGap`: eine lange Abtastlücke (2 s) ohne Probe.
    case evFlow, evStuck, evFlowNoVideo, evGap
    /// Der offene Sprung ist gelandet (erledigter Sprung, K10).
    case seekLanded
    /// D2-4b: Die Frist des offenen Sprungs ist ohne Landung abgelaufen (Sprung im Halt mit abgelaufener Frist, K6).
    case seekTimedOut
    // Befehle
    case pause, play, seek
    // Laufwechsel
    case retryEnd, retryStall, giveUp, rawError, abandon
    // Antworten der Sitzung
    case consentGranted, consentDenied, foreignRun, foreignTicket
    /// D2-4b: Die Engine führt das ausgegebene `.reopenHeld` aus (`requestRetry(.heldResume)`); ohne offenen Auftrag ist es ein
    /// fremder Aufruf, den das Gate ablehnen muss.
    case reopenAnswer

    var description: String { rawValue }
}

/// Das Modell. Zustandsnamen sind absichtlich andere als im Gate.
struct RefModel {
    enum Stage { case none, picture, consent }
    enum Entry { case none, open, overtaken }
    enum RunPhase { case opening, startedRaw, confirmed }

    var alive = true
    var ph = RunPhase.opening
    var vlcPlaying = false
    var vlcHalted = false
    var sawPlaying = false
    var wish = false
    var hold = false
    var entry = Entry.none
    var selfHalt = false
    var stage = Stage.none
    var asked = false
    var pictureSeen = false
    var released = false
    var everConfirmed = false
    var seekPending = false
    var retries = 0
    var dataSteps = 0
    var lastGain = 0
    var acceptsData = false
    // D2-4: Bildbeweis und Rücksprung — aus den Tabellen des Plans (3.2), nicht aus dem Gate-Code.
    var takeoverRun = false
    var proofLive = false
    var rewound = false
    var clock = 0.0
    var shown = 0
    var lostTotal = 0
    var decodedTotal = 0
    /// Die zusammenhängende Folge zählbarer Proben (Zeit, gezeigt, verloren, dekodiert).
    var stretch: [ProofPoint] = []
    // D2-4b: Reife, Gegenmittel und Neuöffnung — aus den Tabellen des Plans (4.2), nicht aus dem Gate-Code.
    /// Der Bildbeweis hat einmal „läuft“ gesagt: kein Gegenmittel mehr in diesem Lauf (B3).
    var matured = false
    /// Das Gegenmittel (Sprung) ist ausgegeben und der Beweis steht aus: nur dann gibt es Stufe 3 (B6).
    var remedyPending = false
    var stuckConsumed = false
    /// Das Profil „neu öffnen“ (echtes Live).
    var reopenProfile = false
    /// Ein `.reopenHeld` ist ausgegeben, seine Ausführung steht aus.
    var reopenGrant = false
    /// Neuöffnungen ohne Reife dazwischen (Deckel 2, K4a).
    var reopens = 0
    /// Die Bildfreigabe verlangt ein eigenes Bild (Medienwechsel).
    var needsOwnPicture = false

    var audioHeld: Bool { stage != .none || hold }
    var freeToPlay: Bool { !wish && !selfHalt && stage == .none }
    var canPublishPlaying: Bool { alive && ph == .confirmed && vlcPlaying && freeToPlay }
    var running: Bool { alive }
    var started: Bool { alive && ph != .opening }

    init(takeover: Bool, liveProfile: Bool, reopen: Bool = false, mediaChange: Bool = false) {
        stage = takeover ? .picture : .none
        acceptsData = liveProfile
        takeoverRun = takeover
        proofLive = true // D2-4b: der Beweis läuft in jedem Lauf
        reopenProfile = reopen
        needsOwnPicture = mediaChange
    }

    /// Das Prädikat der Tabelle 4.2: vor der Reife, kein Übernahmelauf, VLC angehalten oder ein Pausenbefehl ohne Überholung.
    var needsRemedy: Bool { !takeoverRun && !matured && (vlcHalted || entry == .open) }
    /// Ein Gegenmittel ist nur sinnvoll, solange der Deckel der Neuöffnungen nicht erreicht ist.
    var reopenAllowed: Bool { reopens < 2 }
    var captureToken: [RefTok] { !takeoverRun && !matured ? [.capture] : [] }

    // MARK: Schritte

    // swiftlint:disable:next cyclomatic_complexity
    mutating func apply(_ symbol: RefSymbol, mayCallPlay: inout Bool?) -> [RefTok] {
        mayCallPlay = nil
        guard alive else { return [] }
        switch symbol {
        case .rawPlaying: return rawPlayingStep()
        case .rawPaused: return rawPausedStep()
        case .bufferEdge, .foreignRun, .foreignTicket: return []
        case .evGap, .seekLanded, .seekTimedOut, .evFlow, .evStuck, .evFlowNoVideo: return applyProofSymbol(symbol)
        case .reopenAnswer: return reopenAnswerStep()
        case .evAudio, .evClock, .evData, .evPicture, .evPictureNoGrowth, .evAudioNoVideo: return applyEvidence(symbol)
        case .pause: return pauseStep()
        case .play: return playStep()
        case .seek:
            seekPending = true
            remedyPending = false // ein Nutzersprung ersetzt die eingefrorene Stelle (K7c)
            if takeoverRun { proofLive = false } else { stretch = [] } // im Übernahmelauf beendet er den Beweis, sonst unterbricht er ihn
            mayCallPlay = vlcPlaying && !wish
            return []
        case .retryEnd: return retry(viaStall: false)
        case .retryStall: return retry(viaStall: true)
        case .giveUp:
            end()
            return [.sendStop]
        case .rawError, .abandon:
            end()
            return []
        case .consentGranted: return answer(granted: true)
        case .consentDenied: return answer(granted: false)
        }
    }

    private mutating func applyEvidence(_ symbol: RefSymbol) -> [RefTok] {
        switch symbol {
        case .evAudio: reading(audio: 3, picture: 0, clock: false, data: false, absent: false)
        case .evClock: reading(audio: 0, picture: 0, clock: true, data: false, absent: false)
        case .evData: reading(audio: 0, picture: 0, clock: false, data: true, absent: false)
        case .evAudioNoVideo: reading(audio: 3, picture: 0, clock: false, data: false, absent: true)
        default: reading(audio: 0, picture: 1, clock: false, data: false, absent: false)
        }
    }

    mutating func end() {
        alive = false
        reopenGrant = false
        proofLive = false
        stretch = []
        stage = .none
        asked = false
        entry = .none
        selfHalt = false
    }

    private mutating func rawPlayingStep() -> [RefTok] {
        if vlcHalted { stretch = [] }
        vlcPlaying = true
        vlcHalted = false
        sawPlaying = true
        // Entscheid 6: Ein unaufgefordertes Roh-Playing beendet das Selbstanhalten (der Pausenwunsch bleibt).
        let wasSelfHalt = selfHalt
        selfHalt = false
        if ph == .opening { ph = .startedRaw }
        // D3 (K3): spontanes Weiterlaufen nach Selbstanhalten vor der Reife, ohne Pausenwunsch und ohne Phase.
        let spontaneous = wasSelfHalt && !wish && stage == .none && !takeoverRun && !matured
        if spontaneous, reopenProfile, reopenAllowed {
            reopenGrant = true
            return [.reopen] // nur das Neuöffnen: kein „spielt“, keine Ersatzuhr
        }
        if wish {
            entry = .open
            return captureToken + [.sendPause]
        }
        var tokens: [RefTok] = []
        if spontaneous, !reopenProfile {
            beginRemedySeek()
            tokens.append(.resync)
        }
        if canPublishPlaying { return tokens + [.pubPlaying, .clockStart] }
        if !tokens.isEmpty { return tokens }
        // Die Phase wartete wegen des Selbstanhaltens auf Play: Sie läuft jetzt normal weiter und fragt.
        if wasSelfHalt, stage == .consent, !asked {
            asked = true
            return [.ask]
        }
        return []
    }

    private mutating func rawPausedStep() -> [RefTok] {
        guard started else { return [] }
        let before = entry
        entry = .none
        stretch = []
        if wish {
            vlcPlaying = false; vlcHalted = true
            return [.clockFreeze, .pubPaused]
        }
        if before == .overtaken { return [.sendPlay] }
        selfHalt = true
        vlcPlaying = false; vlcHalted = true
        return [.clockFreeze] + captureToken + [.pubPaused]
    }

    /// - Parameter proof: Aufträge des Bildbeweises dieser Probe. Sind sie nicht leer, **steht das Urteil allein**: Die Probe
    ///   bestätigt weder den Lauf noch gibt sie das Bild frei; die nächste Probe holt es nach.
    mutating func reading(audio: Int, picture: Int, clock: Bool, data: Bool, absent: Bool, proof: [RefTok] = []) -> [RefTok] {
        guard started else { return [] }
        let gain = data ? lastGain + 1_000 : 0
        dataSteps = gain > lastGain ? dataSteps + 1 : 0
        lastGain = gain
        if picture > 0 { pictureSeen = true }
        // Medium ohne Bild: Die Übernahme bricht ab (E3), bevor irgendetwas bestätigt wird.
        if stage == .picture, !pictureSeen, audio > 0, absent {
            end()
            return [.sendStop, .decline]
        }
        if !proof.isEmpty { return proof }
        var tokens: [RefTok] = []
        if ph == .startedRaw {
            let confirms = picture > 0 || audio > 0 || clock || (acceptsData && dataSteps >= 2)
            guard confirms else { return [] }
            ph = .confirmed
            everConfirmed = true
            tokens += releaseDue()
            if canPublishPlaying { tokens += [.pubPlaying, .clockStart] }
            return tokens
        }
        return releaseDue()
    }

    mutating func releaseDue() -> [RefTok] {
        guard !released, ph == .confirmed, stage != .picture || pictureSeen, !needsOwnPicture || pictureSeen else { return [] }
        released = true
        needsOwnPicture = false
        var tokens: [RefTok] = [.releasePicture]
        if stage == .picture {
            stage = .consent
            if !wish, !selfHalt, !asked {
                asked = true
                tokens.append(.ask)
            }
        }
        return tokens
    }

    private mutating func pauseStep() -> [RefTok] {
        wish = true
        stretch = []
        // N5: Der Uhrstopp ist ein Auftrag des Gates und führt jede Pausenfolge an.
        if sawPlaying {
            entry = .open
            return [.clockFreeze] + captureToken + [.sendPause]
        }
        hold = true
        return [.clockFreeze, .mute(true)]
    }

    private mutating func playStep() -> [RefTok] {
        let hadHold = hold
        wish = false
        hold = false
        selfHalt = false
        if stage == .consent {
            guard !asked else { return [] }
            asked = true
            return [.ask]
        }
        let remedy = takeRemedy() // vor der Änderung des Haltezustands, wie R-B1
        let rewinds = resumeNeedsRewind()
        vlcHalted = false
        if entry == .open { entry = .overtaken }
        var tokens: [RefTok] = []
        if hadHold, !audioHeld { tokens.append(.mute(false)) }
        if rewinds { tokens.append(.rewind) }
        tokens += remedy
        if !remedy.contains(.reopen) { tokens.append(.sendPlay) }
        return tokens
    }
}

extension PlaybackRunGate {
    /// Ticket der offenen Phase; fehlt es, meldet der Test einen Befund statt abzustürzen (ein Mutant darf die Phase löschen).
    var ticketOrIssue: HandoffTicket {
        if let handoffTicket { return handoffTicket }
        Issue.record("Die Übernahmephase fehlt")
        return HandoffTicket(id: -1)
    }

    /// Aktueller Lauf; fehlt er, meldet der Test einen Befund statt abzustürzen.
    var currentOrIssue: RunID {
        if let current { return current }
        Issue.record("Es gibt keinen aktuellen Lauf")
        return RunID(epoch: -1, generation: -1)
    }
}
