import Foundation
import Testing
@testable import IPTVPlayback

/// B-930 D2-3b: Pause (Abschnitt 7, M1), Takeover (G6) und Synthese (G9) im Lauf-Gate.
@Suite("Lauf-Gate: Pause, Takeover, Synthese")
struct PlaybackRunGatePauseTakeoverTests {
    typealias Gate = PlaybackRunGate

    private func stamp(_ gate: Gate) -> VLC4SignalTranslator.Stamp { GateRig.stamp(gate) }

    private func started(_ reason: Gate.StartReason = .load) -> (Gate, Gate.RunID) {
        var gate = Gate()
        let run = gate.begin(reason, generation: 1)!.runID
        return (gate, run)
    }

    // MARK: - Pause (Abschnitt 7, M1)

    @Test("Pause vor dem ersten Roh-Playing: nur Wunsch und stumm; pause() erst beim Playing, wiederholt bei jedem")
    func pauseWishBeforeRawPlaying() {
        var (gate, _) = started()
        _ = gate.receive(.opening, stamp: stamp(gate))
        #expect(gate.requestPause().plain == [.freezeWallClock, .setAudioMuted(true)])
        #expect(gate.pauseStand == .wanted)
        let first = gate.receive(.playing, stamp: stamp(gate))
        #expect(first.plain == [.restoreTrackPlan, .sendPause])
        #expect(gate.pauseStand == .sent)
        // Zwei Playing vor Paused: wieder pause(), nie .playing (L9).
        let second = gate.receive(.playing, stamp: stamp(gate))
        #expect(second.plain == [.restoreTrackPlan, .sendPause])
        #expect(gate.receive(.paused, stamp: stamp(gate)).plain == [.freezeWallClock, .publish(.paused)])
        #expect(gate.pauseStand == .paused)
    }

    @Test("N5: Der Uhrstopp ist ein Auftrag des Gates und führt die Pausenfolge an — in jeder Pausenform")
    func wallClockFreezeLeadsEveryPauseSequence() {
        var opening = started().0
        _ = opening.receive(.opening, stamp: stamp(opening))
        #expect(opening.requestPause().first == .freezeWallClock, "vor dem ersten Roh-Playing")
        var (running, _) = GateRig.confirmedRun()
        #expect(running.requestPause().first == .freezeWallClock, "laufend")
        var (held, _) = GateRig.confirmedRun()
        #expect(held.requestPause(holdMute: true).first == .freezeWallClock, "mit Stummhalten")
        // Ohne laufenden Lauf gibt es keinen Pausenwunsch und damit keinen Auftrag.
        var idle = Gate()
        #expect(idle.requestPause().isEmpty)
    }

    @Test("Pause mit laufendem Bild: pause() sofort; Sprung in der Pause ruft kein play(); Wiedergabe hebt auf")
    func pauseAndSeekWhilePaused() {
        var (gate, run) = GateRig.confirmedRun()
        #expect(gate.requestPause().plain == [.freezeWallClock, .sendPause])
        // Ab dem Befehl: kein Stillstandsurteil, kein play() durch Sprünge (L10, L11).
        #expect(!gate.permits(.stallJudgement, for: run))
        #expect(!gate.permits(.publishPlaying, for: run))
        #expect(!gate.requestSeek().mayCallPlay)
        #expect(gate.requestPlay().plain == [.sendPlay])
        #expect(gate.permits(.stallJudgement, for: run) == false) // Sprung offen
        #expect(gate.requestSeek().mayCallPlay)
    }

    @Test("Neuansatz mit Pausenwunsch öffnet stumm; Tempo und Spuren stehen vor pause() (H-PauseNeuansatz)")
    func restartWithWishOpensMuted() {
        var (gate, _) = GateRig.confirmedRun()
        _ = gate.requestPause()
        #expect(gate.receive(.stopping, stamp: stamp(gate)) == [.evaluateRunEnd])
        guard case .go(let retry, _) = gate.requestRetry(cause: .runEnded, snapshot: .init(), for: gate.current ?? .init(epoch: -1, generation: -1)) else {
            Issue.record("kein Neuansatz")
            return
        }
        #expect(retry.orders.contains(.openMedia(muted: true)))
        #expect(gate.pauseStand == .wanted)
        _ = gate.receive(.opening, stamp: stamp(gate))
        #expect(gate.receive(.playing, stamp: stamp(gate)).plain == [.restoreTrackPlan, .sendPause])
    }

    @Test("Pausenwunsch ab dem Befehl: Stillstandsurteil verweigert, kein Budget verbraucht (H-StillstandPause)")
    func wishBlocksStallRetry() {
        var (gate, _) = GateRig.confirmedRun()
        _ = gate.requestPause()
        #expect(gate.requestRetry(cause: .stalled(.stalled), snapshot: .init(), for: gate.current ?? .init(epoch: -1, generation: -1)) == .refused)
        #expect(gate.budget.used == 0)
    }

    // MARK: - Takeover (G6)

    @Test("G6: Takeover — Rollenwechsel → neue Zählerbasis → stummes Öffnen → play(), danach die Aufgaben")
    func takeoverOrder() {
        // U3b (D2-4): Der Rücksprung auf den Anfang steht unmittelbar vor `play()`.
        var (gate, _) = GateRig.confirmedRun()
        let orders = gate.begin(.takeover, generation: 2)!.orders
        let expected: [Gate.Order] = [
            .endRun(includesStallWatch: true), .switchRole, .resetCounterBase, .publish(.loading),
            .openMedia(muted: true), .rewindToStart, .sendPlay, .beginTasks([.tick, .startDeadline, .stallWatch])
        ]
        #expect(orders == expected)
    }

    @Test("G6: B scheitert vor dem ersten neuen Bild, während ein Takt eingereiht ist — B bleibt stumm, Abbau möglich")
    func takeoverFailsBeforeFirstPicture() {
        var (gate, _) = GateRig.confirmedRun()
        let taken = gate.begin(.takeover, generation: 2)!.runID
        _ = gate.receive(.opening, stamp: stamp(gate))
        _ = gate.receive(.playing, stamp: stamp(gate))
        #expect(!gate.permits(.audible, for: taken))
        #expect(!gate.permits(.releasePicture, for: taken))
        // Eingereihter Takt: Beleg fehlt, dann Fehler, dann derselbe Takt noch einmal.
        #expect(gate.noteEvidence(.init(evidence: .init()), for: taken).isEmpty)
        _ = gate.receive(.error, stamp: stamp(gate))
        let late = gate.noteEvidence(GateRig.picture, for: taken)
        #expect(late.isEmpty)
        #expect(!late.contains(.setAudioMuted(false)) && !late.contains(.releasePicture))
        #expect(!gate.permits(.audible, for: taken) && !gate.permits(.releasePicture, for: taken))
        #expect(gate.permits(.teardownResources, for: taken))
        #expect(gate.abandon().isEmpty)
    }

    @Test("G6: Bildfreigabe erst mit dem Beleg; der Pausenwunsch behält die Stummschaltung, es gibt keinen Tonauftrag mehr")
    func releasesNeedConfirmation() {
        var (gate, run) = started(.takeover)
        _ = gate.receive(.opening, stamp: stamp(gate))
        _ = gate.requestPause(holdMute: true)
        _ = gate.receive(.playing, stamp: stamp(gate))
        let orders = gate.noteEvidence(GateRig.picture, for: run)
        #expect(orders.contains(.releasePicture))
        #expect(!orders.contains(.setAudioMuted(false)))
        #expect(!orders.contains(.publish(.playing)))
    }

    // MARK: - Synthese und frühes Stoppen (G9)

    @Test("G9: Synthese ist ein geordneter Übergang — ohne Bindung, Zustand oder Zuwachs nichts")
    func synthesisNeedsFinding() {
        func finding(_ state: MissingEventRecovery.ObservedState = .playing, bound: Bool = true, bytes: Int = 10, pictures: Int = 0)
            -> Gate.SynthesisFinding {
            .init(playerState: state, mediaIsBound: bound, readBytesGain: bytes, displayedPicturesGain: pictures)
        }
        for bad in [finding(.opening), finding(bound: false), finding(bytes: 0), finding(.paused)] {
            var (gate, run) = started()
            #expect(gate.synthesizeOpening(bad, for: run).isEmpty)
            #expect(gate.phase == .opening)
        }
        // Bytes allein: Opening synthetisiert, Roh-Playing gilt, aber kein Ausgabebeleg → startedRaw.
        var (gate, run) = started()
        #expect(gate.synthesizeOpening(finding(), for: run) == [.restoreTrackPlan])
        #expect(gate.phase == .startedRaw)
        // Mit Bildzuwachs aus genau diesem Befund → confirmed.
        var (second, secondRun) = started()
        let orders = second.synthesizeOpening(finding(pictures: 2), for: secondRun)
        #expect(orders.contains(.publish(.playing)))
        #expect(second.phase == .confirmed)
    }

    @Test("G9: Fristtest — alle Rohereignisse unterdrückt, die Synthese bestätigt den Lauf, ein späteres Stopping endet ihn")
    func suppressedEventsThenSynthesis() {
        var (gate, run) = started()
        let finding = Gate.SynthesisFinding(playerState: .playing, mediaIsBound: true, readBytesGain: 5_000, displayedPicturesGain: 3)
        _ = gate.synthesizeOpening(finding, for: run)
        #expect(gate.phase == .confirmed)
        // Zweiter Aufruf der Frist (eingereihte Doppelung): nichts mehr.
        #expect(gate.synthesizeOpening(finding, for: run).isEmpty)
        // Die Synthese gilt als Öffnen: Ein echtes Stopping gilt nach dem Beleg als Lauf-Ende.
        #expect(gate.receive(.stopping, stamp: stamp(gate)) == [.evaluateRunEnd])
    }

    @Test("G9: Ein vor der Bestätigung verworfenes Stopping verriegelt nicht; ein folgendes Error wird verarbeitet")
    func droppedStoppingDoesNotLock() {
        var (gate, _) = started()
        _ = gate.receive(.opening, stamp: stamp(gate))
        #expect(gate.receive(.stopping, stamp: stamp(gate)).isEmpty)
        #expect(gate.receive(.stopped, stamp: stamp(gate)).isEmpty)
        #expect(gate.phase == .opening)
        #expect(gate.receive(.error, stamp: stamp(gate)) == [.publish(.failed), .endRun(includesStallWatch: true)])
    }

    @Test("G9: Takeover ohne zweites Opening — die Synthese ersetzt das fehlende Ereignis")
    func takeoverWithoutSecondOpening() {
        var (gate, _) = GateRig.confirmedRun()
        let taken = gate.begin(.takeover, generation: 2)!.runID
        // Es kommt nichts; Befund nach der Frist.
        let finding = Gate.SynthesisFinding(playerState: .playing, mediaIsBound: true, readBytesGain: 1, displayedPicturesGain: 1)
        #expect(!gate.synthesizeOpening(finding, for: taken).isEmpty)
        #expect(gate.phase == .confirmed)
        #expect(gate.receive(.stopping, stamp: stamp(gate)) == [.evaluateRunEnd])
    }

    @Test("G9: Abbau unmittelbar vor Fristablauf — die Synthese ergibt nichts")
    func teardownBeforeDeadline() {
        var (gate, run) = started()
        _ = gate.abandon()
        let finding = Gate.SynthesisFinding(playerState: .playing, mediaIsBound: true, readBytesGain: 1, displayedPicturesGain: 1)
        #expect(gate.synthesizeOpening(finding, for: run).isEmpty)
        #expect(gate.phase == .idle)
        #expect(gate.permits(.teardownResources, for: run))
    }
}
