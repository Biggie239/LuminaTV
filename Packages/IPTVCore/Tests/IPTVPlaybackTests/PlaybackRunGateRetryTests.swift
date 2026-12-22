import Foundation
import Testing
@testable import IPTVPlayback

/// B-930 D2-3b (G8): Neuansatz, Budget und Ansatzstelle im Gate; Sprung und Ortsbeleg (G5).
@Suite("Lauf-Gate: Neuansatz, Budget, Sprung")
struct PlaybackRunGateRetryTests {
    typealias Gate = PlaybackRunGate

    private func stamp(_ gate: Gate) -> VLC4SignalTranslator.Stamp { GateRig.stamp(gate) }

    private func retry(_ gate: inout Gate, _ cause: Gate.RetryCause, _ snapshot: RestartPoint.Snapshot = .init()) -> Gate.RetryAnswer {
        gate.requestRetry(cause: cause, snapshot: snapshot, for: gate.current ?? .init(epoch: -1, generation: -1))
    }

    /// Bringt einen neuen Lauf (nach Neuansatz) wieder bis zur Bestätigung.
    private func confirmAgain(_ gate: inout Gate, _ run: Gate.RunID) {
        _ = gate.receive(.opening, stamp: stamp(gate))
        _ = gate.receive(.playing, stamp: stamp(gate))
        _ = gate.noteEvidence(GateRig.picture, for: run)
    }

    @Test("G8-Budgetfolge: undecided und progressing verbrauchen nichts; stalled dreimal, dann Aufgabe")
    func onlyStalledConsumes() {
        var (gate, _) = GateRig.confirmedRun()
        #expect(retry(&gate, .stalled(.undecided)) == .refused)
        #expect(retry(&gate, .stalled(.progressing)) == .refused)
        #expect(gate.budget.used == 0)
        for attempt in 1...3 {
            guard case .go(let started, _) = retry(&gate, .stalled(.stalled)) else {
                Issue.record("Versuch \(attempt) ohne Neuansatz")
                return
            }
            #expect(gate.budget.used == attempt)
            confirmAgain(&gate, started.runID)
        }
        // Vierter Stillstand: Deckel erreicht — Aufgabe, terminal failed, stop() danach.
        guard case .giveUp(let orders) = retry(&gate, .stalled(.stalled)) else {
            Issue.record("keine Aufgabe")
            return
        }
        #expect(orders == [.publish(.failed), .sendStop, .endRun(includesStallWatch: true)])
        #expect(gate.phase == .terminal(.failed))
        #expect(gate.budget.used == 3)
    }

    @Test("G8: Uhr läuft bei stehenden Zählern — kein Zurücksetzen; erst Ort und Ausgabe zusammen")
    func clockAloneDoesNotReset() {
        var (gate, run) = GateRig.confirmedRun()
        guard case .go(let started, _) = retry(&gate, .stalled(.stalled)) else { return }
        confirmAgain(&gate, started.runID)
        _ = run
        func reading(_ seconds: TimeInterval, output: Bool) -> Gate.Reading {
            .init(evidence: .init(displayedPicturesGain: 1), location: .seconds(seconds), outputGrew: output)
        }
        let current = started.runID
        _ = gate.noteEvidence(reading(100, output: true), for: current)
        for second in stride(from: 110.0, through: 150.0, by: 10) {
            _ = gate.noteEvidence(reading(second, output: false), for: current)
        }
        #expect(gate.budget.used == 1)
        _ = gate.noteEvidence(reading(160, output: true), for: current)
        #expect(gate.budget.used == 0)
    }

    @Test("G8: ein Nutzersprung setzt das Budget nicht zurück — erst bestätigter Fortschritt danach")
    func userSeekKeepsBudget() {
        var (gate, run) = GateRig.confirmedRun()
        guard case .go(let started, _) = retry(&gate, .stalled(.stalled)) else { return }
        confirmAgain(&gate, started.runID)
        _ = run
        let current = started.runID
        let answer = gate.requestSeek(target: .seconds(3_000))
        #expect(answer.allowed)
        #expect(gate.budget.used == 1)
        _ = gate.settleSeek(.init(rule: .landed), seekID: gate.seek.id, for: current)
        let progress = Gate.Reading(evidence: .init(displayedPicturesGain: 1), location: .seconds(3_010), outputGrew: true)
        _ = gate.noteEvidence(progress, for: current)
        #expect(gate.budget.used == 0)
    }

    @Test("G8: scheitert das Öffnen des Neuansatzes, gilt der Versuch als verbraucht — nächster Versuch, dann Fehler")
    func openFailureConsumesAttempt() {
        var (gate, _) = GateRig.confirmedRun()
        var attempts = 0
        var answer = retry(&gate, .stalled(.stalled))
        // Begrenzt: Ein Fehler im Gate darf den Test nicht in einer Endlosschleife hängen lassen.
        for _ in 0..<10 {
            guard case .go = answer else { break }
            attempts += 1
            answer = retry(&gate, .openFailed)
        }
        #expect(attempts == 3)
        guard case .giveUp(let orders) = answer else {
            Issue.record("kein Fehler")
            return
        }
        #expect(orders.contains(.publish(.failed)))
        #expect(gate.phase == .terminal(.failed))
        #expect(gate.budget.used == 3)
    }

    @Test("G8: scheitert schon das Öffnen des ersten Laufs, folgt .failed ohne Neuansatz und ohne Budget")
    func firstOpenFailureFails() {
        var gate = Gate()
        _ = gate.begin(.load, generation: 1)
        guard case .giveUp(let orders) = retry(&gate, .openFailed) else {
            Issue.record("kein Fehler")
            return
        }
        #expect(orders == [.publish(.failed), .endRun(includesStallWatch: true)])
        #expect(gate.budget.used == 0)
    }

    @Test("G8: Das Lauf-Ende zählt gegen denselben Deckel; ohne anstehendes Urteil ist der Neuansatz verweigert")
    func runEndedCountsAgainstCap() {
        var (gate, run) = GateRig.confirmedRun()
        #expect(retry(&gate, .runEnded) == .refused)
        _ = run
        for attempt in 1...3 {
            #expect(gate.receive(.stopping, stamp: stamp(gate)) == [.evaluateRunEnd])
            guard case .go(let started, _) = retry(&gate, .runEnded) else {
                Issue.record("Versuch \(attempt)")
                return
            }
            confirmAgain(&gate, started.runID)
        }
        #expect(gate.receive(.stopping, stamp: stamp(gate)) == [.evaluateRunEnd])
        guard case .giveUp(let orders) = retry(&gate, .runEnded) else {
            Issue.record("keine Aufgabe")
            return
        }
        // Der Lauf ist schon zu Ende: kein stop() mehr, nur der Fehler.
        #expect(!orders.contains(.sendStop))
        #expect(orders.contains(.publish(.failed)))
    }

    @Test("G8: Die Ansatzstelle kommt aus dem Abbild des alten Laufs — auch mit offenem Sprung beim Retry")
    func restartPointFromSnapshotWithOpenSeek() {
        var (gate, _) = GateRig.confirmedRun()
        _ = gate.requestSeek(target: .seconds(4_000))
        #expect(gate.seek.stand == .pending)
        let snapshot = RestartPoint.Snapshot(
            confirmedSeconds: 100, openSeek: .init(location: .seconds(4_000)), ownLength: 6_000, expectedDuration: 6_000
        )
        // Pending Sprung: kein Stillstandsurteil (Sprung ist keine Stille) — der Weg über das Lauf-Ende gilt.
        #expect(retry(&gate, .stalled(.stalled), snapshot) == .refused)
        _ = gate.receive(.stopping, stamp: stamp(gate))
        guard case .go(let started, let restart) = retry(&gate, .runEnded, snapshot) else {
            Issue.record("kein Neuansatz")
            return
        }
        #expect(restart == .init(jump: .seconds(4_000), displaySeconds: 4_000))
        // Der neue Lauf übernimmt den alten Sprung nicht: Er hat einen **eigenen** offenen Sprung — den
        // automatischen Sekundensprung zur Ansatzstelle, mit neuer ID.
        #expect(gate.seek.stand == .pending)
        #expect(started.orders.first == .endRun(includesStallWatch: false))
    }

    // MARK: - Sprung (G5)

    @Test("Sprung: Aufträge, Landung setzt die Uhr auf das Ziel, unbestätigt ohne Erwartung — kein bestätigter Stand")
    func seekOrders() {
        var (gate, run) = GateRig.confirmedRun()
        let answer = gate.requestSeek()
        #expect(answer.orders == [.discardClockSamples, .beginSeekTask])
        #expect(answer.mayCallPlay)
        #expect(!gate.permits(.rememberConfirmedState, for: run))
        #expect(gate.settleSeek(.init(rule: .pending), seekID: gate.seek.id, for: run).isEmpty)
        var unconfirmed = gate
        #expect(unconfirmed.settleSeek(.init(rule: .timedOut), seekID: unconfirmed.seek.id, for: run) == [.rebaseClock(withExpectation: false), .endSeekTask])
        #expect(!unconfirmed.permits(.rememberConfirmedState, for: run))
        #expect(unconfirmed.noteEvidence(GateRig.picture, for: run).isEmpty)
        #expect(gate.settleSeek(.init(rule: .landed), seekID: gate.seek.id, for: run) == [.rebaseClock(withExpectation: true), .endSeekTask])
        #expect(gate.permits(.rememberConfirmedState, for: run))
    }

    @Test("Wiedergewinnung des Orts: erst mit Ausgabe und belegter Uhr gilt der Stand wieder")
    func recoverLocation() {
        var (gate, run) = GateRig.confirmedRun()
        _ = gate.requestSeek()
        _ = gate.settleSeek(.init(rule: .timedOut), seekID: gate.seek.id, for: run)
        #expect(gate.recoverLocation(.init(hasVideo: true, displayedPicturesGain: 0, audioGain: 5, clockProven: true), seekID: gate.seek.id, for: run).isEmpty)
        #expect(gate.seek.stand == .unconfirmed)
        let orders = gate.recoverLocation(.init(hasVideo: true, displayedPicturesGain: 2, audioGain: 0, clockProven: true), seekID: gate.seek.id, for: run)
        #expect(orders == [.rememberConfirmedState])
        #expect(gate.permits(.rememberConfirmedState, for: run))
    }

    @Test("Ein Sprung nach dem Ende oder Fehler wird nicht ausgeführt (L12)")
    func seekAfterTerminalRefused() {
        var (gate, _) = GateRig.confirmedRun()
        _ = gate.end()
        let answer = gate.requestSeek(target: .seconds(5))
        #expect(!answer.allowed && !answer.mayCallPlay && answer.orders.isEmpty)
    }
}
