import Foundation
import Testing
@testable import IPTVPlayback

/// Prüfstand: dasselbe Symbol am Gate und am Modell, Vergleich nach jedem Schritt.
struct RefHarness {
    var gate = PlaybackRunGate()
    var model: RefModel
    var run: PlaybackRunGate.RunID
    var gainCounter = 0
    var clock = 100.0
    var shown = 0
    var lost = 0
    var decoded = 0
    /// Die Aufträge des Starts (`begin`), für die Prüfung von A1.
    private(set) var startOrders: [PlaybackRunGate.Order] = []
    var rewindCount = 0
    var releaseCount = 0
    let isTakeover: Bool
    private(set) var problems: [String] = []
    /// Die Aufträge des letzten Schritts (ungefiltert).
    private(set) var lastOrders: [PlaybackRunGate.Order] = []
    var trace: [RefSymbol] = []
    /// H9 (modellunabhängig, Entscheid 6): Zwei Halte, getrennt geführt. Der **Pausenwunsch** gilt, sobald das Gate ihn
    /// zeigt, bis `play`, Aufgabe oder Fehler — auch über einen Neuansatz (Entscheid 5) und nie durch ein Roh-`Playing`.
    /// Das **Selbstanhalten** gilt bis `play`, Aufgabe, Fehler oder ein unaufgefordertes Roh-`Playing` („einfach
    /// weiterspielen“); über ein tatsächliches Lauf-Ende hinaus wird es zum Pausenwunsch.
    var heldByWish = false
    var heldBySelfHalt = false
    /// D2-4b: Das Profil des Mediums und die Buchführung der Invarianten B1–B8 (am Gate gemessen, nicht aus dem Modell).
    let resume: HeldResumeProfile
    /// Das ausgegebene `.reopenHeld` wartet auf seine Ausführung (der Lauf, für den es ausgegeben wurde).
    var pendingReopen: PlaybackRunGate.RunID?
    /// B2: Ein Halt hat sein Gegenmittel noch nicht bekommen (gesetzt, wenn ein Pausenbefehl an VLC geht oder VLC selbst anhält).
    var haltEligible = false
    /// B6: Stufe 3 im aktuellen Lauf.
    var stuckRestarts = 0
    var remedyCount = 0

    /// `confirmedLoad` und `retryRun` laufen bis zum bestätigten Bild (`retryRun` danach in einen Neuansatz); `load` und `mediaChange`
    /// bleiben im Start, bevor etwas gemeldet wurde.
    enum Start { case takeover, confirmedLoad, load, retryRun, mediaChange }

    init(_ start: Start, resume: HeldResumeProfile = .seekBack) {
        let live = true
        let profile = StartEvidence.MediaProfile(isLive: live, heldResume: resume)
        self.resume = resume
        let takeover = start == .takeover
        isTakeover = takeover
        let reason: PlaybackRunGate.StartReason = switch start {
        case .takeover: .takeover
        case .mediaChange: .mediaChange
        default: .load
        }
        let started = gate.begin(reason, generation: 1, profile: profile)
        run = started!.runID
        startOrders = started!.orders
        model = RefModel(takeover: takeover, liveProfile: live, reopen: resume == .reopen, mediaChange: start == .mediaChange)
        performRewindSeekIfOrdered(startOrders) // der Start-Rücksprung geht wie jeder andere über den Sprungweg des Gates
        if start == .confirmedLoad || start == .retryRun {
            step(.rawPlaying)
            step(.evPicture)
        }
        if start == .retryRun { step(.retryEnd) }
    }

    var stamp: PlaybackRunGate.Stamp { PlaybackRunGate.Stamp(epoch: gate.current?.epoch ?? 0, role: .active) }

    // Führt ein Symbol am Gate aus und liefert die Aufträge (ungefiltert).
    // swiftlint:disable:next cyclomatic_complexity
    private mutating func perform(_ symbol: RefSymbol) -> (orders: [PlaybackRunGate.Order], mayCallPlay: Bool?) {
        guard let current = gate.current else { return ([], nil) }
        switch symbol {
        case .rawPlaying: return (gate.receive(.playing, stamp: stamp), nil)
        case .rawPaused: return (gate.receive(.paused, stamp: stamp), nil)
        case .bufferEdge: return (gate.receive(.buffering(1), stamp: stamp), nil)
        case .rawError: return (gate.receive(.error, stamp: stamp), nil)
        case .evAudio, .evClock, .evData, .evPicture, .evPictureNoGrowth, .evAudioNoVideo:
            return (performEvidence(symbol, run: current), nil)
        case .evFlow, .evStuck, .evFlowNoVideo: return (flowSample(symbol, run: current), nil)
        case .evGap:
            clock += 2.0
            return ([], nil)
        case .seekLanded:
            return (gate.settleSeek(.init(rule: .landed), seekID: gate.seek.id, for: current), nil)
        case .seekTimedOut:
            return (gate.settleSeek(.init(rule: .timedOut), seekID: gate.seek.id, for: current), nil)
        case .reopenAnswer: return (reopenAnswer(), nil)
        case .pause: return (gate.requestPause(), nil)
        case .play: return (gate.requestPlay(), nil)
        case .seek:
            let answer = gate.requestSeek()
            return (answer.orders, answer.mayCallPlay)
        case .retryEnd, .retryStall: return (retry(symbol), nil)
        case .giveUp: return (gate.giveUp(), nil)
        case .abandon: return (gate.abandon(), nil)
        case .consentGranted, .consentDenied, .foreignRun, .foreignTicket: return (performAnswer(symbol, run: current), nil)
        }
    }

    private mutating func performEvidence(_ symbol: RefSymbol, run current: PlaybackRunGate.RunID) -> [PlaybackRunGate.Order] {
        switch symbol {
        case .evAudio: return evidence(audio: 3)
        case .evClock: return gate.noteEvidence(.init(evidence: .init(clockProven: true)), for: current)
        case .evData:
            gainCounter += 1_000
            return gate.noteEvidence(.init(evidence: .init(readBytesGain: gainCounter)), for: current)
        case .evPicture: return gate.noteEvidence(GateRig.picture, for: current)
        case .evPictureNoGrowth:
            return gate.noteEvidence(.init(evidence: .init(displayedPicturesGain: 1), outputGrew: false), for: current)
        default: return evidence(audio: 3, picture: .absent)
        }
    }

    /// Eine zeitgestempelte Probe mit **Raten**: je Probe 0,5 s, 6 gezeigte Bilder, bei `evStuck` dazu 13 verlorene.
    private mutating func flowSample(_ symbol: RefSymbol, run current: PlaybackRunGate.RunID) -> [PlaybackRunGate.Order] {
        clock += 0.5
        let lostStep = symbol == .evStuck ? 13 : 0
        shown += 6
        lost += lostStep
        decoded += 6 + lostStep
        let reading = PlaybackRunGate.Reading(
            evidence: .init(displayedPicturesGain: shown), outputGrew: true,
            picture: symbol == .evFlowNoVideo ? .unknown : .expected, uptime: clock,
            lostPicturesGain: lost, decodedVideoGain: decoded
        )
        return gate.noteEvidence(reading, for: current)
    }

    private mutating func performAnswer(_ symbol: RefSymbol, run current: PlaybackRunGate.RunID) -> [PlaybackRunGate.Order] {
        switch symbol {
        case .consentGranted: return consent(.granted, ticket: gate.handoffTicket, run: current)
        case .consentDenied: return consent(.denied, ticket: gate.handoffTicket, run: current)
        case .foreignRun:
            let old = PlaybackRunGate.RunID(epoch: current.epoch - 1, generation: current.generation)
            return consent(.granted, ticket: gate.handoffTicket, run: old)
        default:
            return consent(.granted, ticket: .init(id: (gate.handoffTicket?.id ?? 0) + 100), run: current)
        }
    }

    private mutating func evidence(audio: Int, picture: PlaybackRunGate.PictureExpectation = .unknown) -> [PlaybackRunGate.Order] {
        guard let current = gate.current else { return [] }
        return gate.noteEvidence(.init(evidence: .init(audioGain: audio), outputGrew: true, picture: picture), for: current)
    }

    private mutating func consent(
        _ value: PlaybackRunGate.AudioConsent, ticket: PlaybackRunGate.HandoffTicket?, run: PlaybackRunGate.RunID
    ) -> [PlaybackRunGate.Order] {
        // Ohne Phase gibt es kein Ticket; die Antwort mit einem erfundenen Ticket muss trotzdem nichts bewirken.
        gate.audioConsent(value, ticket: ticket ?? .init(id: 1), for: run)
    }

    private mutating func retry(_ symbol: RefSymbol) -> [PlaybackRunGate.Order] {
        guard let current = gate.current else { return [] }
        let cause: PlaybackRunGate.RetryCause
        if symbol == .retryEnd {
            guard gate.receive(.stopping, stamp: stamp) == [.evaluateRunEnd] else { return [] }
            cause = .runEnded
        } else {
            cause = .stalled(.stalled)
        }
        switch gate.requestRetry(cause: cause, snapshot: .init(), for: current) {
        case .go(let started, _):
            run = started.runID
            (shown, lost, decoded) = (0, 0, 0) // neue Zählerbasis des neuen Laufs
            releaseCount = 0
            return started.orders
        case .giveUp(let orders): return orders
        case .refused: return []
        }
    }

    /// Die Engine führt `.rewindToStart` über den Sprungweg des Gates aus (K5): Er ist erlaubt, beendet den Bildbeweis nicht und
    /// ist sofort gelandet. Der Prüfstand tut dasselbe und hält die Folgen fest.
    private mutating func performRewindSeekIfOrdered(_ orders: [PlaybackRunGate.Order]) {
        guard orders.contains(.rewindToStart), let current = gate.current else { return }
        let proofBefore = gate.pictureProof
        let answer = gate.requestSeek(rewindingToStart: true)
        check(answer.allowed && answer.seekID != nil, "K5: Rücksprung-Sprung abgelehnt")
        check(gate.pictureProof == proofBefore, "K5: Rücksprung beendet den Bildbeweis")
        if let id = answer.seekID { _ = gate.settleSeek(.init(rule: .landed), seekID: id, for: current) }
        check(gate.seek.stand == .landed, "K5: Rücksprung nicht gelandet")
    }

    /// Ein Schritt: Symbol ausführen, mit dem Modell vergleichen, Abfragen prüfen.
    mutating func step(_ symbol: RefSymbol) {
        trace.append(symbol)
        let before = gate
        let previousModel = model
        let result = perform(symbol)
        lastOrders = result.orders
        performRewindSeekIfOrdered(result.orders)
        performResyncIfOrdered(result.orders)
        var mayCallPlay: Bool?
        let expected = model.apply(symbol, mayCallPlay: &mayCallPlay)
        let observed = result.orders.compactMap(RefTok.init)
        check(observed == expected, "Aufträge \(observed) statt \(expected)")
        if let mayCallPlay { check(result.mayCallPlay == mayCallPlay, "Sprung darf play(): \(String(describing: result.mayCallPlay))") }
        // H7: eine fremde Antwort ändert nichts.
        if symbol == .foreignRun || symbol == .foreignTicket {
            check(gate == before && result.orders.isEmpty, "fremde Antwort hat etwas verändert")
        }
        checkInvariants(symbol: symbol, orders: result.orders, observed: observed, previous: previousModel)
        checkResumeInvariants(symbol: symbol, before: before, observed: observed)
        compareQueries()
        updateHeldFlag(after: symbol)
    }

    /// H9: Im Haltezustand ohne Play kein „spielt“, keine Uhr, kein Ton — auch nicht über einen Stillstands-Neuansatz.
    private mutating func updateHeldFlag(after symbol: RefSymbol) {
        switch symbol {
        case .play, .giveUp, .rawError, .abandon: (heldByWish, heldBySelfHalt) = (false, false)
        case .rawPlaying: heldBySelfHalt = false
        default: break
        }
        if gate.pauseWished { heldByWish = true }
        if gate.selfHalted { heldBySelfHalt = true }
    }

    mutating func check(_ condition: Bool, _ message: @autoclosure () -> String) {
        if !condition, problems.count < 3 {
            problems.append("\(trace.map(\.rawValue).joined(separator: " → ")): \(message())")
        }
    }

    private mutating func checkInvariants(
        symbol: RefSymbol, orders: [PlaybackRunGate.Order], observed: [RefTok], previous: RefModel
    ) {
        // Das unaufgeforderte Roh-`Playing` beendet nur das Selbstanhalten; „spielt“ darf es dann auslösen.
        let blocked = heldByWish || (heldBySelfHalt && symbol != .rawPlaying)
        if blocked, symbol != .play {
            check(!observed.contains(.pubPlaying) && !observed.contains(.clockStart) && !observed.contains(.mute(false)),
                  "H9: Start im Haltezustand")
        }
        let handoffOpen = previous.stage != .none && model.stage != .none
        // H1: bei offener Phase kein „spielt“, kein Uhrstart, kein Entstummen.
        if handoffOpen {
            check(!observed.contains(.pubPlaying) && !observed.contains(.clockStart) && !observed.contains(.mute(false)),
                  "H1: Start bei offener Phase")
        }
        // H8: Entstummen nie bei Pausenwunsch oder Selbstanhalten — unabhängig vom Modell, am
        // Gate gemessen. Die Fehlerklasse „Haltezustand an der Schreibstelle der Tonfreigabe vergessen“ hing am Modell,
        // das die Lücke des Gates teilte; diese Invariante hängt nicht an ihm.
        if observed.contains(.mute(false)) {
            check(!gate.selfHalted && !gate.pauseWished, "H8: Entstummen bei Haltezustand")
        }
        // H4: Die Anfrage ist der letzte Auftrag, kommt nur mit eigenem Bild und nie doppelt offen.
        if observed.contains(.ask) {
            check(orders.last.map(RefTok.init) == .some(.ask), "H4: Anfrage nicht letzter Auftrag")
            check(gate.pictureSeenThisRun, "H4: Anfrage ohne eigenes Bild")
            check(!previous.asked, "H4: zweite offene Anfrage")
        }
        checkHeldStartInvariants(symbol: symbol, orders: orders, observed: observed, previous: previous)
        // H6: Der Abbruch ist terminal und danach ruhig.
        if observed.contains(.decline) {
            check(gate.phase == .terminal(.ownStop) && gate.handoff == .none, "H6: Abbruch nicht terminal")
        }
        if !model.alive, let current = gate.current ?? Optional(run) {
            for effect in PlaybackRunGate.Effect.allCases where effect != .teardownResources {
                check(!gate.permits(effect, for: current), "H6/terminal: \(effect) erlaubt")
            }
        }
    }
}
