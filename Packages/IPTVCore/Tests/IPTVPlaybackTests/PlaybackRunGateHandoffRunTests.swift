import Foundation
import Testing
@testable import IPTVPlayback

/// B-930 D2-3b (Neuentwurf N2, K4, K7), zweiter Teil: Neuansatz, fremde Antworten, Uhrsperre und Rückbau.
@Suite("Lauf-Gate – Übernahmephase: Läufe, Antworten, Uhr")
struct PlaybackRunGateHandoffRunTests {
    typealias Gate = PlaybackRunGate

    private struct Rig {
        var gate: Gate
        var run: Gate.RunID
        var ticket: Gate.HandoffTicket
        var orders: [Gate.Order]
    }

    private func takeoverAtFirstPicture(wishBeforePicture: Bool = false) -> Rig {
        var gate = Gate()
        let started = gate.begin(.takeover, generation: 1)!
        _ = gate.receive(.playing, stamp: GateRig.stamp(gate))
        if wishBeforePicture { _ = gate.requestPause() }
        let orders = gate.noteEvidence(GateRig.picture, for: started.runID)
        return Rig(gate: gate, run: started.runID, ticket: gate.ticketOrIssue, orders: orders)
    }

    private func consent(_ rig: inout Rig, _ answer: Gate.AudioConsent) -> [Gate.Order] {
        rig.gate.audioConsent(answer, ticket: rig.ticket, for: rig.run)
    }

    // MARK: Neuansatz erbt die Phase (G3)

    @Test("Neuansatz nach Ton vor Bild: dasselbe Ticket, neuer Lauf, stumm, die alte Antwort gilt nicht")
    func retryKeepsThePendingDecision() {
        var gate = Gate()
        let first = gate.begin(.takeover, generation: 1)!.runID
        let ticket = gate.ticketOrIssue
        _ = gate.receive(.playing, stamp: GateRig.stamp(gate))
        _ = gate.noteEvidence(.init(evidence: .init(audioGain: 3), outputGrew: true), for: first)
        #expect(gate.receive(.stopping, stamp: GateRig.stamp(gate)) == [.evaluateRunEnd])
        guard case .go(let started, _) = gate.requestRetry(cause: .runEnded, snapshot: .init(), for: first) else {
            Issue.record("Neuansatz erwartet")
            return
        }
        #expect(started.orders.contains(.openMedia(muted: true)))
        #expect(gate.handoff == .open(ticket, .awaitingPicture))
        #expect(!gate.permits(.publishPlaying, for: started.runID) && !gate.permits(.anchorWallClock, for: started.runID))
        // Alter Lauf mit geerbtem Ticket: nichts.
        #expect(gate.audioConsent(.granted, ticket: ticket, for: first).isEmpty)
    }

    @Test("Neuansatz nach Ablehnung: der neue Lauf fragt erst mit seinem eigenen Bild, nicht schon beim Öffnen")
    func retryAfterDenialAsksOnlyWithItsOwnPicture() {
        var rig = takeoverAtFirstPicture()
        _ = consent(&rig, .denied)
        _ = rig.gate.receive(.stopping, stamp: GateRig.stamp(rig.gate))
        guard case .go(let started, _) = rig.gate.requestRetry(cause: .runEnded, snapshot: .init(), for: rig.run) else {
            Issue.record("Neuansatz erwartet")
            return
        }
        #expect(started.orders.contains(.openMedia(muted: true)))
        #expect(!rig.gate.consentOpen)
        _ = rig.gate.receive(.playing, stamp: GateRig.stamp(rig.gate))
        let withPicture = rig.gate.noteEvidence(GateRig.picture, for: started.runID)
        #expect(withPicture.contains(.requestAudioConsent(rig.ticket)) == false, "Pausenwunsch bleibt: keine Anfrage")
        #expect(rig.gate.pauseWished)
    }

    @Test("Ein Start mit anderem Grund beendet die Phase, ohne zu entstummen")
    func otherStartReasonsEndThePhase() {
        for reason: Gate.StartReason in [.load, .replay, .mediaChange] {
            var rig = takeoverAtFirstPicture()
            _ = rig.gate.receive(.stopping, stamp: GateRig.stamp(rig.gate))
            let started = rig.gate.begin(reason, generation: 2)
            guard let started else {
                Issue.record("\(reason) erwartet")
                continue
            }
            #expect(rig.gate.handoff == .none, "\(reason)")
            #expect(!started.orders.contains(.setAudioMuted(false)), "\(reason)")
            #expect(started.orders.contains(.openMedia(muted: rig.gate.audioHeld)), "\(reason): H3")
        }
    }

    // MARK: Antworten mit fremdem Lauf, Ticket oder Stufe (G1)

    @Test("Falsche Stufe bei richtigem Ticket und fremde Tickets ändern nichts")
    func wrongStageAndForeignTickets() {
        var gate = Gate()
        let run = gate.begin(.takeover, generation: 1)!.runID
        let ticket = gate.ticketOrIssue
        let before = gate
        #expect(gate.audioConsent(.granted, ticket: ticket, for: run).isEmpty, "awaitingPicture")
        #expect(gate == before)
        _ = gate.receive(.playing, stamp: GateRig.stamp(gate))
        _ = gate.noteEvidence(GateRig.picture, for: run)
        let asked = gate
        #expect(gate.audioConsent(.granted, ticket: .init(id: ticket.id + 1), for: run).isEmpty)
        #expect(gate == asked, "fremdes Ticket bei frischem Lauf")
        #expect(gate.audioConsent(.denied, ticket: ticket, for: .init(epoch: run.epoch + 1, generation: run.generation)).isEmpty)
        #expect(gate == asked, "fremder Lauf bei richtigem Ticket")
    }

    @Test("Rückruf nach terminal, nach Aufgabe, Fehler und Abbau ergibt nichts")
    func staleAnswersAreIgnored() {
        for ending in ["giveUp", "error", "abandon", "replacedByLoad"] {
            var rig = takeoverAtFirstPicture()
            switch ending {
            case "giveUp": _ = rig.gate.giveUp()
            case "error": _ = rig.gate.receive(.error, stamp: GateRig.stamp(rig.gate))
            case "abandon": _ = rig.gate.abandon()
            default: _ = rig.gate.begin(.load, generation: 2)
            }
            #expect(consent(&rig, .granted).isEmpty, "\(ending)")
            #expect(consent(&rig, .denied).isEmpty, "\(ending)")
            #expect(rig.gate.handoff == .none, "\(ending)")
        }
    }

    @Test("terminal und Abbau beenden die Phase und das Buch und entstummen nie")
    func terminalEndsPhaseAndLedger() {
        for ending in ["giveUp", "fail", "end", "ownStop", "error", "stopped", "abandon"] {
            var rig = takeoverAtFirstPicture()
            var orders: [Gate.Order] = []
            switch ending {
            case "giveUp": orders = rig.gate.giveUp()
            case "fail": orders = rig.gate.fail()
            case "end": orders = rig.gate.end()
            case "ownStop": orders = rig.gate.ownStop()
            case "error": orders = rig.gate.receive(.error, stamp: GateRig.stamp(rig.gate))
            case "stopped":
                _ = rig.gate.ownStop()
                orders = rig.gate.receive(.stopped, stamp: GateRig.stamp(rig.gate))
            default: orders = rig.gate.abandon()
            }
            #expect(rig.gate.handoff == .none && !rig.gate.consentOpen, "\(ending)")
            #expect(rig.gate.ledger.openPause == nil, "\(ending)")
            #expect(!orders.contains(.setAudioMuted(false)), "\(ending)")
        }
    }

    // MARK: Uhrsperre (N5, K4) und Synthese

    @Test("Uhr: in jeder Stufe der Phase, bei Pausenwunsch und nach Ablehnung nie verankert")
    func wallClockAnchoringWaitsForTheDecision() {
        var rig = takeoverAtFirstPicture()
        #expect(!rig.gate.permits(.anchorWallClock, for: rig.run), "awaitingConsent")
        _ = consent(&rig, .denied)
        // Die Pause ist unterwegs, VLC meldet noch Playing, eine brauchbare Uhrprobe und ein Sprung kommen.
        _ = rig.gate.receive(.playing, stamp: GateRig.stamp(rig.gate))
        _ = rig.gate.noteEvidence(.init(evidence: .init(clockProven: true)), for: rig.run)
        _ = rig.gate.requestSeek()
        #expect(!rig.gate.permits(.anchorWallClock, for: rig.run), "nach Ablehnung, vor dem Roh-Paused")
        _ = rig.gate.receive(.paused, stamp: GateRig.stamp(rig.gate))
        #expect(!rig.gate.permits(.anchorWallClock, for: rig.run), "nach dem Roh-Paused")
        _ = rig.gate.requestPlay()
        _ = consent(&rig, .granted)
        #expect(rig.gate.permits(.anchorWallClock, for: rig.run), "erst nach Play und Ja")
    }

    @Test("K4: Selbstanhalten bei ausstehender Zustimmung — ein Ja öffnet nichts, die Phase bleibt bis Play offen")
    func selfHaltDuringPendingConsent() {
        var rig = takeoverAtFirstPicture()
        _ = rig.gate.receive(.paused, stamp: GateRig.stamp(rig.gate))
        let answer = consent(&rig, .granted)
        #expect(answer == [.freezeWallClock], "kein Entstummen, kein Start, keine Pause veröffentlicht")
        #expect(rig.gate.handoff == .open(rig.ticket, .awaitingConsent), "die Phase bleibt offen")
        #expect(rig.gate.audioHeld && rig.gate.selfHalted && !rig.gate.consentOpen)
        #expect(!rig.gate.permits(.anchorWallClock, for: rig.run))
        // Ausdrückliches Play fragt neu (Entscheid 3); erst das Ja gibt Ton, Start und Uhr frei.
        #expect(rig.gate.requestPlay() == [.requestAudioConsent(rig.ticket)])
        let granted = consent(&rig, .granted)
        #expect(granted.contains(.setAudioMuted(false)) && granted.contains(.sendPlay))
        #expect(rig.gate.handoff == .none)
    }

    @Test("Synthese (V3.4): auch ein synthetisiertes Öffnen mit Bildzuwachs meldet in der Phase kein „spielt“")
    func synthesisDoesNotStartBeforeTheDecision() {
        var gate = Gate()
        let run = gate.begin(.takeover, generation: 1)!.runID
        let finding = Gate.SynthesisFinding(
            playerState: .playing, mediaIsBound: true, readBytesGain: 5, displayedPicturesGain: 2, audioGain: 1
        )
        let orders = gate.synthesizeOpening(finding, for: run)
        #expect(!orders.contains(.publish(.playing)) && !orders.contains(.startWallClock))
        #expect(orders.last == .requestAudioConsent(gate.ticketOrIssue))
    }

    @Test("Ton ohne Bild, weiteres Roh-Playing, Pufferkante, Bild, Ablehnung — nie ein Start")
    func reviewCaseAudioWithoutPictureThenDenied() {
        var gate = Gate()
        let run = gate.begin(.takeover, generation: 1)!.runID
        var all: [Gate.Order] = []
        all += gate.receive(.playing, stamp: GateRig.stamp(gate))
        all += gate.noteEvidence(.init(evidence: .init(audioGain: 4), outputGrew: true), for: run)
        all += gate.receive(.playing, stamp: GateRig.stamp(gate))
        all += gate.receive(.buffering(1), stamp: GateRig.stamp(gate))
        all += gate.noteEvidence(GateRig.picture, for: run)
        all += gate.audioConsent(.denied, ticket: gate.ticketOrIssue, for: run)
        #expect(!all.contains(.publish(.playing)) && !all.contains(.startWallClock))
    }

    @Test("Pausenwunsch und Aufgabe an jeder Stelle: der Wunsch gewinnt, nach der Aufgabe antwortet nichts")
    func pauseWishAndGiveUpAtEveryPosition() {
        let events: [RefSymbol] = [.rawPlaying, .bufferEdge, .evAudio, .evClock, .evPicture]
        for position in 0...events.count {
            for disturbance in [RefSymbol.pause, .giveUp] {
                var harness = RefHarness(.takeover)
                var sequence = events
                sequence.insert(disturbance, at: position)
                for symbol in sequence { harness.step(symbol) }
                harness.step(.consentGranted)
                #expect(harness.problems.isEmpty, "\(disturbance) bei \(position): \(harness.problems)")
                #expect(!harness.lastOrders.contains(.publish(.playing)), "\(disturbance) bei \(position)")
            }
        }
    }

    // MARK: E1 — der Merker „dieses Medium hat ein Bild gezeigt“

    @Test("E1: gesetzt bei Bildzuwachs, gelöscht bei load, mediaChange und takeover, erhalten bei Neuansatz und Replay")
    func mediumShowedPictureLifetime() {
        var (gate, run) = GateRig.confirmedRun()
        #expect(gate.mediumShowedPicture)
        _ = gate.receive(.stopping, stamp: GateRig.stamp(gate))
        guard case .go = gate.requestRetry(cause: .runEnded, snapshot: .init(), for: run) else {
            Issue.record("Neuansatz erwartet")
            return
        }
        #expect(gate.mediumShowedPicture, "überlebt den Neuansatz")
        _ = gate.end()
        _ = gate.begin(.replay, generation: 3)
        #expect(gate.mediumShowedPicture, "überlebt den Replay")
        for reason: Gate.StartReason in [.load, .mediaChange, .takeover] {
            var fresh = Gate()
            _ = fresh.begin(.load, generation: 1)
            _ = fresh.receive(.playing, stamp: GateRig.stamp(fresh))
            _ = fresh.noteEvidence(GateRig.picture, for: fresh.currentOrIssue)
            #expect(fresh.mediumShowedPicture)
            _ = fresh.begin(reason, generation: 2)
            #expect(!fresh.mediumShowedPicture, "\(reason)")
        }
        var audioOnly = Gate()
        _ = audioOnly.begin(.load, generation: 1)
        _ = audioOnly.receive(.playing, stamp: GateRig.stamp(audioOnly))
        _ = audioOnly.noteEvidence(.init(evidence: .init(audioGain: 3)), for: audioOnly.currentOrIssue)
        #expect(!audioOnly.mediumShowedPicture, "Ton allein ist kein Bild")
    }

    @Test("Ohne Übernahme gibt es keine Anfrage: Bildfreigabe, „spielt“ und Uhrstart wie bisher in einer Folge")
    func noRequestOutsideTakeover() {
        var gate = Gate()
        let started = gate.begin(.mediaChange, generation: 1)!
        _ = gate.receive(.playing, stamp: GateRig.stamp(gate))
        let orders = gate.noteEvidence(GateRig.picture, for: started.runID)
        #expect(!orders.contains { if case .requestAudioConsent = $0 { true } else { false } })
        #expect(orders.contains(.publish(.playing)) && orders.contains(.startWallClock))
        #expect(gate.handoff == .none)
    }
}
