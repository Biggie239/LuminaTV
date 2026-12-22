import Foundation
import Testing
@testable import IPTVPlayback

/// B-930 D2-4b (Plan 7): **Die Erlaubnisse des Gegenmittels (D8, D9)** — Sprung und Neuöffnen gelten für genau einen Auftrag und einen Lauf.
@Suite("Lauf-Gate – Erlaubnisse des Gegenmittels (D8, D9)")
struct PlaybackRunGateHeldGrantTests {
    typealias Gate = PlaybackRunGate

    @Test("D8: requestSeek(resyncingHeld:) braucht die Erlaubnis, gilt für den Lauf und verbraucht sie; der Beweis wird unterbrochen")
    func d8GrantAndRun() {
        var (gate, run) = HeldRig.immature()
        #expect(!gate.requestSeek(resyncingHeld: true).allowed, "ohne ausgegebenen Auftrag keine Erlaubnis")
        var flow = HeldRig.Flow()
        _ = flow.samples(2, stuck: false, gate: &gate, run: run)
        HeldRig.hold(&gate)
        _ = gate.requestPlay()
        #expect(!gate.requestSeek(rewindingToStart: true, resyncingHeld: true).allowed)
        let answer = gate.requestSeek(resyncingHeld: true)
        #expect(answer.allowed && answer.orders == [.discardClockSamples, .beginSeekTask])
        #expect(gate.pictureProof == HeldStartPictureProof(), "unterbrochen, nicht beendet")
        #expect(gate.heldRemedyPending, "der Sprung des Gegenmittels löscht den Merker nicht")
        #expect(!gate.requestSeek(resyncingHeld: true).allowed)
    }

    @Test("D8 (K7a): Hat die Engine keine Stelle, baut cancelHeldResync die Erlaubnis ab und löscht den Merker")
    func d8CancelWithoutLocation() {
        var (gate, run) = HeldRig.immature()
        HeldRig.hold(&gate)
        _ = gate.requestPlay()
        gate.cancelHeldResync(for: run)
        #expect(gate.heldResyncGrants == 0 && !gate.heldRemedyPending)
        #expect(!gate.requestSeek(resyncingHeld: true).allowed)
        // Fremder Lauf: nichts.
        var other = gate
        other.heldResyncGrants = 1
        other.heldRemedyPending = true
        other.cancelHeldResync(for: Gate.RunID(epoch: run.epoch - 1, generation: run.generation))
        #expect(other.heldResyncGrants == 1 && other.heldRemedyPending)
    }

    @Test("D8 (K7c): Ein Nutzersprung nach dem Gegenmittel löscht den Merker — Stufe 3 springt nie an die alte Stelle zurück")
    func d8UserSeekClearsPendingRemedy() {
        var (gate, run) = HeldRig.immature()
        var flow = HeldRig.Flow()
        HeldRig.hold(&gate)
        _ = gate.requestPlay()
        _ = HeldRig.executeResync(&gate)
        #expect(gate.heldRemedyPending)
        _ = gate.requestSeek(target: .seconds(30))
        #expect(!gate.heldRemedyPending)
        _ = gate.settleSeek(.init(rule: .landed), seekID: gate.seek.id, for: run)
        _ = gate.receive(.playing, stamp: HeldRig.stamp(gate))
        #expect(flow.samples(8, stuck: true, gate: &gate, run: run).flatMap { $0 }.stuckOrders.isEmpty)
        #expect(gate.pictureProof != nil, "der Nutzersprung unterbricht den Beweis, er beendet ihn nicht")
    }

    @Test("D9: .heldResume verbraucht kein Budget, braucht die Erlaubnis, und eine zweite Anfrage ist abgelehnt")
    func d9ReopenGrantNoBudget() throws {
        var (gate, run) = HeldRig.immature(.reopen)
        HeldRig.hold(&gate)
        _ = gate.requestPlay()
        let used = gate.budget.used
        guard case .go(let started, let plan) = gate.requestRetry(cause: .heldResume, snapshot: .init(), for: run) else {
            Issue.record("Neuöffnen abgelehnt")
            return
        }
        #expect(gate.budget.used == used)
        #expect(plan.jump == RestartPoint.Jump.none)
        #expect(started.runID != run)
        #expect(gate.reopenGrants == 0 && !gate.runMatured && gate.heldReopensWithoutMaturity == 1)
        // Der alte Lauf und fehlende Erlaubnis: abgelehnt, nichts geändert.
        let snapshot = gate
        #expect(gate.requestRetry(cause: .heldResume, snapshot: .init(), for: run) == .refused)
        #expect(gate.requestRetry(cause: .heldResume, snapshot: .init(), for: started.runID) == .refused)
        #expect(gate == snapshot)
    }

    @Test("D9 (K4a): Höchstens zwei Neuöffnungen je Medium ohne Reife, danach nacktes sendPlay; die Reife setzt den Deckel zurück")
    func d9ReopenCap() {
        var (gate, run) = HeldRig.immature(.reopen)
        var current = run
        for round in 1...2 {
            HeldRig.hold(&gate)
            #expect(gate.requestPlay() == [.reopenHeld], "Runde \(round)")
            guard case .go(let started, _) = gate.requestRetry(cause: .heldResume, snapshot: .init(), for: current) else {
                Issue.record("Neuöffnen abgelehnt, Runde \(round)")
                return
            }
            current = started.runID
            _ = gate.receive(.playing, stamp: HeldRig.stamp(gate))
            _ = gate.noteEvidence(GateRig.picture, for: current)
        }
        HeldRig.hold(&gate)
        #expect(gate.requestPlay() == [.sendPlay], "der Deckel: kein drittes Neuöffnen ohne Reife")
        _ = gate.receive(.playing, stamp: HeldRig.stamp(gate))
        var flow = HeldRig.Flow()
        HeldRig.mature(&gate, current, &flow)
        #expect(gate.runMatured && gate.heldReopensWithoutMaturity == 0)
    }

    @Test("D9 (K4b): Der Ausweg heldReopenFallback liefert [.sendPlay] nur für den aktuellen, laufenden Lauf ohne Wunsch, Fehler und Phase")
    func d9ReopenFallbackIsGuarded() {
        var (gate, run) = HeldRig.immature(.reopen)
        HeldRig.hold(&gate)
        _ = gate.requestPlay()
        var wished = gate
        _ = wished.requestPause()
        #expect(wished.heldReopenFallback(for: run).isEmpty, "unter Pausenwunsch nichts")
        #expect(gate.heldReopenFallback(for: Gate.RunID(epoch: run.epoch - 1, generation: run.generation)).isEmpty, "ersetzter Lauf")
        var failed = gate
        _ = failed.fail()
        #expect(failed.heldReopenFallback(for: run).isEmpty, "terminal")
        var pending = gate
        pending.verdictPending = true
        #expect(pending.heldReopenFallback(for: run).isEmpty, "im Urteil")
        #expect(gate.heldReopenFallback(for: run) == [.sendPlay])
        #expect(gate.reopenGrants == 0, "die offene Erlaubnis ist abgebaut")
        var inPhase = Gate()
        let takeover = inPhase.beginTakeover(generation: 1, profile: HeldRig.profile(.reopen))
        #expect(inPhase.heldReopenFallback(for: takeover.started.runID).isEmpty, "offene Phase")
    }
}
