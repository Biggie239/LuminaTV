import Foundation
import Testing
@testable import IPTVPlayback

/// B-930 D2-3b (Fehlerklasse): **Wächter, Zeitgeber und Nebenwege gegen den Haltezustand.**
/// Haltezustand heißt Pausenwunsch oder `selfHalted` (die Abdeckung wird in der Sitzung zum Pausenwunsch). Jede Zeile
/// der Wächter-Tabelle (siehe PR-Body) steht hier mit Phase offen (Übernahme) und zu (gewöhnlicher Lauf); die Zeilen der
/// Sitzung stehen in `PlayerSessionArchiveHandoffTests`.
@Suite("Lauf-Gate – Wächter und Haltezustand")
struct PlaybackRunGateWatchdogHoldTests {
    typealias Gate = PlaybackRunGate

    enum Hold: String, CaseIterable { case pausenwunsch, selbstanhalten }

    /// Bestätigter Lauf im Haltezustand — mit offener Übernahmephase (`open`) oder ohne.
    private func heldRun(_ hold: Hold, open: Bool) -> (gate: Gate, run: Gate.RunID) {
        var gate = Gate()
        let run = gate.begin(open ? .takeover : .load, generation: 1)!.runID
        _ = gate.receive(.playing, stamp: GateRig.stamp(gate))
        _ = gate.noteEvidence(open ? GateRig.picture : .init(evidence: .init(displayedPicturesGain: 1), outputGrew: true), for: run)
        switch hold {
        case .pausenwunsch: _ = gate.requestPause()
        case .selbstanhalten: _ = gate.receive(.paused, stamp: GateRig.stamp(gate))
        }
        // Pausenwunsch: Roh-Paused als Antwort, dann ein weiteres Roh-Playing (wird mit `pause()` beantwortet, der Wunsch
        // bleibt). Selbstanhalten: VLC **bleibt** angehalten — ein unaufgefordertes Roh-Playing beendete den Halt
        // (Entscheid 6, eigener Test unten).
        if hold == .pausenwunsch {
            _ = gate.receive(.paused, stamp: GateRig.stamp(gate))
            _ = gate.receive(.playing, stamp: GateRig.stamp(gate))
        }
        return (gate, run)
    }

    private func isStart(_ order: Gate.Order) -> Bool {
        order == .publish(.playing) || order == .startWallClock || order == .setAudioMuted(false)
    }

    // MARK: Stillstandswache (R6-P2b)

    @Test("Stillstandswache: im Haltezustand gibt es kein Stillstandsurteil und keinen Neuansatz, nach ausdrücklichem Play wieder",
          arguments: Hold.allCases, [true, false])
    func stallJudgementRespectsTheHold(hold: Hold, open: Bool) {
        var (gate, run) = heldRun(hold, open: open)
        let before = gate
        #expect(!gate.permits(.stallJudgement, for: run), "\(hold)/open=\(open)")
        #expect(gate.requestRetry(cause: .stalled(.stalled), snapshot: .init(), for: run) == .refused)
        #expect(gate == before, "kein Budget verbraucht, nichts geschrieben")
        // Ausdrückliches Play hebt den Haltezustand auf; in einem gewöhnlichen Lauf ist ein neuer Stillstand wieder zulässig.
        if !open {
            _ = gate.requestPlay()
            _ = gate.receive(.playing, stamp: GateRig.stamp(gate))
            #expect(gate.permits(.stallJudgement, for: run), "\(hold): nach Play wieder zulässig")
        }
    }

    @Test("Stillstandswache nach Entscheid 6: Ein unaufgefordertes Roh-Playing beendet das Selbstanhalten — VLC spielt, das Urteil ist wieder zulässig")
    func stallJudgementAfterAnUnpromptedResume() {
        var (gate, run) = heldRun(.selbstanhalten, open: false)
        #expect(!gate.permits(.stallJudgement, for: run))
        let orders = gate.receive(.playing, stamp: GateRig.stamp(gate))
        #expect(orders.contains(.publish(.playing)) && orders.contains(.startWallClock))
        #expect(!gate.selfHalted && gate.permits(.stallJudgement, for: run))
    }

    // MARK: Lauf-Ende (bewusst unabhängig)

    @Test("Lauf-Ende: ein tatsächliches Ende setzt auch im Haltezustand neu an — der Pausenwunsch bleibt, nichts startet",
          arguments: [true, false])
    func realRunEndRetriesButWishStaysSilent(open: Bool) {
        var (gate, run) = heldRun(.pausenwunsch, open: open)
        #expect(gate.receive(.stopping, stamp: GateRig.stamp(gate)) == [.evaluateRunEnd])
        guard case .go(let started, _) = gate.requestRetry(cause: .runEnded, snapshot: .init(), for: run) else {
            Issue.record("Neuansatz nach echtem Ende erwartet")
            return
        }
        #expect(started.orders.contains(.openMedia(muted: true)), "der neue Lauf öffnet stumm")
        let orders = gate.receive(.playing, stamp: GateRig.stamp(gate)) + gate.noteEvidence(GateRig.picture, for: started.runID)
        #expect(!orders.contains(where: isStart), "der Pausenwunsch hält den neuen Lauf an")
        #expect(gate.pauseWished)
    }

    /// Nutzerentscheid 5 (2026-11-30), eingeschränkt durch Entscheid 6: Selbstanhalten, VLC **bleibt** bis zum echten
    /// Laufende angehalten, kein Play: Der Neuansatz lädt neu, bleibt aber stumm und angehalten bis zum Play. (Film/Serie;
    /// Archiv und Live enden über `decideRunEnd` immer mit `.ended`.)
    @Test("Entscheid 5: Selbstanhalten bis zum echten Laufende — der Neuansatz bleibt stumm und angehalten bis zum Play")
    func realRunEndAfterSelfHaltStaysHeldUntilPlay() {
        var (gate, run) = heldRun(.selbstanhalten, open: false)
        #expect(gate.selfHalted)
        _ = gate.receive(.stopping, stamp: GateRig.stamp(gate))
        guard case .go(let started, _) = gate.requestRetry(cause: .runEnded, snapshot: .init(), for: run) else {
            Issue.record("Neuansatz nach echtem Ende erwartet")
            return
        }
        #expect(started.orders.contains(.openMedia(muted: true)), "der neue Lauf öffnet stumm")
        #expect(gate.pauseWished, "der Halt überlebt als Pausenstand")
        let orders = gate.receive(.playing, stamp: GateRig.stamp(gate)) + gate.noteEvidence(GateRig.picture, for: started.runID)
        #expect(!orders.contains(where: isStart), "kein „spielt“, keine Uhr, kein Ton")
        #expect(orders.contains(.sendPause), "der neue Player wird angehalten")
        #expect(!gate.permits(.anchorWallClock, for: started.runID) && !gate.permits(.publishPlaying, for: started.runID))
        // Erst das ausdrückliche Play löst den Halt.
        let play = gate.requestPlay()
        #expect(play.contains(.setAudioMuted(false)) && play.contains(.sendPlay))
        #expect(gate.receive(.playing, stamp: GateRig.stamp(gate)).contains(.publish(.playing)))
    }

    @Test("Entscheid 6 × 5: Lief VLC nach dem Selbstanhalten von selbst weiter, ist der Halt weg — ein späteres Laufende startet normal")
    func realRunEndAfterUnpromptedResumeRestartsNormally() {
        var (gate, run) = heldRun(.selbstanhalten, open: false)
        _ = gate.receive(.playing, stamp: GateRig.stamp(gate))
        #expect(!gate.selfHalted)
        _ = gate.receive(.stopping, stamp: GateRig.stamp(gate))
        guard case .go(let started, _) = gate.requestRetry(cause: .runEnded, snapshot: .init(), for: run) else {
            Issue.record("Neuansatz nach echtem Ende erwartet")
            return
        }
        #expect(started.orders.contains(.openMedia(muted: false)) && !gate.pauseWished)
        let orders = gate.receive(.playing, stamp: GateRig.stamp(gate)) + gate.noteEvidence(GateRig.picture, for: started.runID)
        #expect(orders.contains(.publish(.playing)))
    }

    @Test("Entscheid 5: ein Laufende ohne Halt startet weiter normal")
    func realRunEndWithoutHoldRestartsNormally() {
        var (gate, run) = GateRig.confirmedRun()
        _ = gate.receive(.stopping, stamp: GateRig.stamp(gate))
        guard case .go(let started, _) = gate.requestRetry(cause: .runEnded, snapshot: .init(), for: run) else {
            Issue.record("Neuansatz erwartet")
            return
        }
        #expect(started.orders.contains(.openMedia(muted: false)) && !gate.pauseWished)
        let orders = gate.receive(.playing, stamp: GateRig.stamp(gate)) + gate.noteEvidence(GateRig.picture, for: started.runID)
        #expect(orders.contains(.publish(.playing)))
    }

    // MARK: Frist verlorener Ereignisse

    @Test("Frist verlorener Ereignisse: eine Synthese im Öffnen respektiert den Pausenwunsch", arguments: [true, false])
    func missingEventSynthesisRespectsTheWish(open: Bool) {
        var gate = Gate()
        let run = gate.begin(open ? .takeover : .load, generation: 1)!.runID
        _ = gate.requestPause()
        let finding = Gate.SynthesisFinding(
            playerState: .playing, mediaIsBound: true, readBytesGain: 5, displayedPicturesGain: 2, audioGain: 1
        )
        let orders = gate.synthesizeOpening(finding, for: run)
        #expect(!orders.contains(where: isStart), "open=\(open)")
        #expect(orders.contains(.sendPause) || orders.isEmpty)
    }

    // MARK: Sprungfrist, Pufferkante, Spurtakt

    @Test("Sprungfrist: Landung und Unbestätigt-Ablauf starten nichts; ein Sprung ruft im Haltezustand kein play()",
          arguments: Hold.allCases, [true, false])
    func seekDeadlineRespectsTheHold(hold: Hold, open: Bool) {
        var (gate, run) = heldRun(hold, open: open)
        let answer = gate.requestSeek()
        #expect(!answer.mayCallPlay, "\(hold)/open=\(open): kein play()")
        #expect(!answer.orders.contains(where: isStart))
        let landed = gate.settleSeek(.init(rule: .landed), seekID: gate.seek.id, for: run)
        #expect(!landed.contains(where: isStart) && !landed.contains(.sendPlay))
        var second = heldRun(hold, open: open)
        _ = second.gate.requestSeek()
        let timedOut = second.gate.settleSeek(.init(rule: .timedOut), seekID: second.gate.seek.id, for: second.run)
        #expect(!timedOut.contains(where: isStart) && !timedOut.contains(.sendPlay))
    }

    @Test("Pufferkante und Spurtakt: weder „spielt“ noch Uhr noch Ton im Haltezustand", arguments: Hold.allCases, [true, false])
    func bufferEdgeAndTrackTickRespectTheHold(hold: Hold, open: Bool) {
        var (gate, _) = heldRun(hold, open: open)
        let edge = gate.receive(.buffering(1), stamp: GateRig.stamp(gate)) + gate.receive(.buffering(0.4), stamp: GateRig.stamp(gate))
        let tracks = gate.receive(.trackAdded, stamp: GateRig.stamp(gate))
        #expect(!(edge + tracks).contains(where: isStart), "\(hold)/open=\(open)")
        #expect(!(edge + tracks).contains(.sendPlay))
    }
}
