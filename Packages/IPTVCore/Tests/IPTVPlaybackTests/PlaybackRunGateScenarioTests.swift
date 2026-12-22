import Foundation
import Testing
@testable import IPTVPlayback

/// B-930 D2-3b: Szenarien des Lauf-Gates — Start (G3, G4), Pause (Abschnitt 7), Aufgabe/Fehler (L1, L2),
/// Takeover (G6), Synthese (G9). Paketanteile der G-Tests.
@Suite("Lauf-Gate: Szenarien")
struct PlaybackRunGateScenarioTests {
    typealias Gate = PlaybackRunGate

    private func stamp(_ gate: Gate) -> VLC4SignalTranslator.Stamp { GateRig.stamp(gate) }

    private func started(_ reason: Gate.StartReason = .load, profile: StartEvidence.MediaProfile = .init(isLive: false)) -> (Gate, Gate.RunID) {
        var gate = Gate()
        let run = gate.begin(reason, generation: 1, profile: profile)!.runID
        return (gate, run)
    }

    // MARK: - 404 und der bestätigte Start (L2, L3, G4)

    @Test("404: opening → Roh-Playing → Error; .playing wird nie veröffentlicht, die Sitzung sieht loading → failed")
    func notFoundNeverPublishesPlaying() {
        var gate = Gate()
        let start = gate.begin(.load, generation: 1)!
        var orders = start.orders
        orders += gate.receive(.opening, stamp: stamp(gate))
        orders += gate.receive(.playing, stamp: stamp(gate))
        #expect(gate.phase == .startedRaw)
        #expect(!gate.permits(.publishPlaying, for: start.runID))
        orders += gate.receive(.error, stamp: stamp(gate))
        let published = orders.compactMap { order -> Gate.Publication? in
            if case .publish(let publication) = order { publication } else { nil }
        }
        #expect(published == [.loading, .failed])
        #expect(gate.phase == .terminal(.failed))
    }

    @Test("Startbeleg: erst ein Beleg macht den Lauf confirmed und veröffentlicht .playing; dasselbe Roh-Playing zweimal nicht")
    func evidenceConfirmsStart() {
        var (gate, run) = started()
        _ = gate.receive(.opening, stamp: stamp(gate))
        _ = gate.receive(.playing, stamp: stamp(gate))
        #expect(gate.noteEvidence(.init(evidence: .init()), for: run).isEmpty)
        #expect(gate.phase == .startedRaw)
        let orders = gate.noteEvidence(GateRig.picture, for: run)
        #expect(orders == [.releasePicture, .publish(.playing), .startWallClock, .rememberConfirmedState])
        #expect(gate.phase == .confirmed)
        // Ein weiteres Roh-Playing (z. B. nach Nachpuffern) veröffentlicht erneut, stellt Spuren wieder her.
        let again = gate.receive(.playing, stamp: stamp(gate))
        #expect(again == [.restoreTrackPlan, .publish(.playing), .startWallClock])
    }

    @Test("Startbeleg: Beleg unmittelbar vor und nach der Startfrist — die Frist selbst ist eine Aufgabe des Laufs")
    func evidenceBeforeAndAfterDeadline() {
        // Vor der Frist bestätigt; die Aufgabe endet erst mit endRun, nie durch das Gate.
        var (gate, run) = started()
        _ = gate.receive(.opening, stamp: stamp(gate))
        _ = gate.receive(.playing, stamp: stamp(gate))
        #expect(!gate.noteEvidence(GateRig.picture, for: run).isEmpty)
        // Nach der Frist (Sitzung hat aufgegeben, Engine ruft fail): ein später Beleg bestätigt nichts.
        var late = Gate()
        let lateRun = late.begin(.load, generation: 1)!.runID
        _ = late.receive(.opening, stamp: GateRig.stamp(late))
        _ = late.receive(.playing, stamp: GateRig.stamp(late))
        _ = late.fail()
        #expect(late.noteEvidence(GateRig.picture, for: lateRun).isEmpty)
        #expect(late.phase == .terminal(.failed))
    }

    @Test("Live ohne Uhr und Radio: wachsender Datenzufluss (zwei Ablesungen) bestätigt, einmaliger Rumpf nicht")
    func liveAndRadioDataFlow() {
        for profile in [StartEvidence.MediaProfile(isLive: true), .init(isLive: false, expectsVideo: false)] {
            var (gate, run) = started(profile: profile)
            _ = gate.receive(.opening, stamp: stamp(gate))
            _ = gate.receive(.playing, stamp: stamp(gate))
            func reading(_ bytes: Int) -> Gate.Reading { .init(evidence: .init(readBytesGain: bytes)) }
            #expect(gate.noteEvidence(reading(900), for: run).isEmpty)
            // Steht der Zufluss, beginnt die Zählung neu: ein einmaliger Rumpf (Fehlerseite) bestätigt nie.
            #expect(gate.noteEvidence(reading(900), for: run).isEmpty)
            #expect(gate.noteEvidence(reading(1_800), for: run).isEmpty)
            #expect(!gate.noteEvidence(reading(2_700), for: run).isEmpty)
            #expect(gate.phase == .confirmed)
        }
        // Ein Film bestätigt nie allein über Daten.
        var (film, run) = started()
        _ = film.receive(.opening, stamp: stamp(film))
        _ = film.receive(.playing, stamp: stamp(film))
        for bytes in [100, 200, 300, 400] { #expect(film.noteEvidence(.init(evidence: .init(readBytesGain: bytes)), for: run).isEmpty) }
    }

    // MARK: - Aufgabenliste je Startgrund (G3)

    @Test("G3: je Startgrund enden und beginnen genau diese Aufgaben")
    func taskListPerReason() {
        let all: [Gate.RunTask] = [.tick, .startDeadline, .stallWatch, .trackPlan, .wallClock, .pendingSeek, .relativeSeek]
        let fresh: [Gate.RunTask] = [.tick, .startDeadline, .stallWatch]
        // Neuansatz: Die Stillstandswache läuft weiter, damit das Budget über den Neuansatz hinaus lebt.
        let table: [Gate.StartReason: Gate.TaskPlan] = [
            .load: .init(ends: all, begins: fresh), .replay: .init(ends: all, begins: fresh),
            .mediaChange: .init(ends: all, begins: fresh), .takeover: .init(ends: all, begins: fresh),
            .retry: .init(ends: all.filter { $0 != .stallWatch }, begins: [.tick, .startDeadline])
        ]
        for reason in Gate.StartReason.allCases {
            #expect(Gate.taskPlan(for: reason) == table[reason], "\(reason)")
        }
        #expect(table.count == Gate.StartReason.allCases.count)
    }

    @Test("G3: begin liefert die Aufgabenliste als Aufträge; ein laufender Lauf wird zuerst beendet")
    func beginReturnsTaskOrders() {
        var (gate, _) = GateRig.confirmedRun()
        let orders = gate.begin(.mediaChange, generation: 1)!.orders
        #expect(orders.first == .endRun(includesStallWatch: true))
        #expect(orders.last == .beginTasks([.tick, .startDeadline, .stallWatch]))
        // Aus einem beendeten Lauf kein zweites endRun.
        var ended = gate
        _ = ended.end()
        #expect(!ended.begin(.load, generation: 2)!.orders.contains(.endRun(includesStallWatch: true)))
    }

    @Test("G3: Film endet → Replay → Stillstand → genau ein Neuansatz (Wache beginnt mit dem Replay neu)")
    func replayRestartsStallWatchAndRetriesOnce() {
        var (gate, run) = GateRig.confirmedRun()
        _ = gate.receive(.opening, stamp: stamp(gate))
        let ended = gate.receive(.stopping, stamp: stamp(gate))
        #expect(ended == [.evaluateRunEnd])
        #expect(gate.end() == [.publish(.ended), .endRun(includesStallWatch: true)])
        #expect(gate.requestRetry(cause: .stalled(.stalled), snapshot: .init(), for: gate.current ?? .init(epoch: -1, generation: -1)) == .refused)
        let replay = gate.begin(.replay, generation: 1)!
        #expect(replay.orders.last == .beginTasks([.tick, .startDeadline, .stallWatch]))
        run = replay.runID
        _ = gate.receive(.opening, stamp: stamp(gate))
        _ = gate.receive(.playing, stamp: stamp(gate))
        _ = gate.noteEvidence(GateRig.picture, for: run)
        guard case .go(let retry, _) = gate.requestRetry(cause: .stalled(.stalled), snapshot: .init(), for: gate.current ?? .init(epoch: -1, generation: -1)) else {
            Issue.record("kein Neuansatz")
            return
        }
        #expect(gate.budget.used == 1)
        #expect(retry.orders.first == .endRun(includesStallWatch: false))
        #expect(gate.origin == .retry(attempt: 1))
    }

    @Test("Replay nach .failed ist verweigert; load beginnt neu")
    func replayAfterFailureRefused() {
        var (gate, _) = GateRig.confirmedRun()
        _ = gate.fail()
        #expect(gate.begin(.replay, generation: 1) == nil)
        #expect(gate.begin(.retry, generation: 1) == nil)
        #expect(gate.begin(.load, generation: 2) != nil)
    }

    // MARK: - Aufgabe und Fehler (L1, L15)

    @Test("L1: nach giveUp ergeben spätere Playing, Paused, Puffer und Spuren eines eingereihten Rücklaufs nichts")
    func giveUpIsImmediatelyTerminal() {
        var (gate, run) = GateRig.confirmedRun()
        let orders = gate.giveUp()
        #expect(orders == [.publish(.failed), .sendStop, .endRun(includesStallWatch: true)])
        for event: GateRig.Event in [.playing, .paused, .buffering(0.5), .trackAdded, .stopping, .error] {
            #expect(gate.receive(event, stamp: stamp(gate)).isEmpty, "\(event)")
        }
        #expect(gate.noteEvidence(GateRig.picture, for: run).isEmpty)
        #expect(gate.requestPlay().isEmpty)
        #expect(gate.requestPause().isEmpty)
        #expect(!gate.permits(.restoreTrackPlan, for: run))
        #expect(gate.permits(.teardownResources, for: run))
    }

    @Test("Rohfehler: terminal failed, einmal veröffentlicht, Takt und Frist enden (endRun)")
    func rawErrorEndsRun() {
        var (gate, _) = started()
        _ = gate.receive(.opening, stamp: stamp(gate))
        #expect(gate.receive(.error, stamp: stamp(gate)) == [.publish(.failed), .endRun(includesStallWatch: true)])
        #expect(gate.receive(.stopping, stamp: stamp(gate)).isEmpty)
    }
}
