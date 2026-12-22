import Foundation
import Testing
@testable import IPTVPlayback

/// B-930 D2-3b, Invarianten I1–I6 über das volle Produkt (Zustände × Eingaben).
@Suite("Lauf-Gate: Invarianten I1–I6")
struct PlaybackRunGateInvariantTests {
    typealias Gate = PlaybackRunGate

    // MARK: - Eingaben für die Invarianten

    private enum Input {
        case event(GateRig.Event, GateRig.Seek?, stale: Bool, standby: Bool)
        case evidence(stale: Bool)
        case synthesis(stale: Bool)
        case pause, pauseHold, play, seek, settleLanded, settleTimedOut
        case giveUp, fail, end, ownStop, abandon
        case begin(Gate.StartReason)
        case retry(Gate.RetryCause)

        static var all: [Input] {
            let events: [GateRig.Event] = [
                .nothingSpecial, .opening, .playing, .paused, .stopping, .stopped, .error, .buffering(0.5), .trackAdded
            ]
            var inputs: [Input] = []
            for event in events {
                inputs.append(.event(event, nil, stale: false, standby: false))
                inputs.append(.event(event, nil, stale: true, standby: false))
                inputs.append(.event(event, nil, stale: false, standby: true))
            }
            inputs += [.evidence(stale: false), .evidence(stale: true), .synthesis(stale: false), .synthesis(stale: true)]
            inputs += [.pause, .pauseHold, .play, .seek, .settleLanded, .settleTimedOut]
            inputs += [.giveUp, .fail, .end, .ownStop, .abandon]
            inputs += Gate.StartReason.allCases.map { .begin($0) }
            inputs += [
                .retry(.stalled(.stalled)), .retry(.stalled(.undecided)), .retry(.stalled(.progressing)),
                .retry(.runEnded), .retry(.openFailed)
            ]
            return inputs
        }
    }

    private func apply(_ input: Input, to gate: inout Gate, run: Gate.RunID) -> [Gate.Order] {
        let old = Gate.RunID(epoch: run.epoch - 1, generation: run.generation)
        switch input {
        case let .event(event, _, stale, standby):
            let stamp = GateRig.stamp(gate, epochOffset: stale ? -1 : 0, role: standby ? .standby : .active)
            return gate.receive(event, stamp: stamp)
        case .evidence(let stale): return gate.noteEvidence(GateRig.picture, for: stale ? old : run)
        case .synthesis(let stale):
            let finding = Gate.SynthesisFinding(playerState: .playing, mediaIsBound: true, readBytesGain: 10, displayedPicturesGain: 1)
            return gate.synthesizeOpening(finding, for: stale ? old : run)
        case .settleLanded: return gate.settleSeek(.init(rule: .landed), seekID: gate.seek.id, for: run)
        case .settleTimedOut: return gate.settleSeek(.init(rule: .timedOut), seekID: gate.seek.id, for: run)
        case .begin(let reason): return gate.begin(reason, generation: run.generation)?.orders ?? []
        case .retry(let cause): return orders(of: gate.requestRetry(cause: cause, snapshot: .init(), for: gate.current ?? .init(epoch: -1, generation: -1)))
        default: return applyCommand(input, to: &gate)
        }
    }

    private func orders(of answer: Gate.RetryAnswer) -> [Gate.Order] {
        switch answer {
        case .go(let started, _): started.orders
        case .giveUp(let orders): orders
        case .refused: []
        }
    }

    private func applyCommand(_ input: Input, to gate: inout Gate) -> [Gate.Order] {
        switch input {
        case .pause: gate.requestPause()
        case .pauseHold: gate.requestPause(holdMute: true)
        case .play: gate.requestPlay()
        case .seek: gate.requestSeek().orders
        case .giveUp: gate.giveUp()
        case .fail: gate.fail()
        case .end: gate.end()
        case .ownStop: gate.ownStop()
        case .abandon: gate.abandon()
        default: []
        }
    }

    private func isStart(_ input: Input) -> Bool {
        switch input {
        case .begin(let reason): reason != .retry
        case .abandon, .retry: true
        default: false
        }
    }

    // MARK: - Invarianten I1–I6 über das volle Produkt

    @Test("I1: ein ersetzter Lauf und idle ergeben nie einen Auftrag und ändern nichts")
    func i1ReplacedAndIdleDoNothing() {
        let (idle, run) = GateRig.make(.init(phase: .idle, pause: .none, origin: .first, seek: .none))
        for input in Input.all where !isStart(input) {
            var gate = idle
            let orders = apply(input, to: &gate, run: run)
            #expect(orders.isEmpty, "idle: \(input)")
            #expect(gate == idle, "idle: \(input)")
        }
        // Rückläufe des ersetzten Laufs gegen den neuen Lauf: Stempel und RunID des alten ändern nichts.
        for spec in GateRig.matrix where spec.running {
            let (running, run) = GateRig.make(spec)
            for input in Input.all {
                switch input {
                case .event(_, _, true, _), .event(_, _, _, true), .evidence(true), .synthesis(true):
                    var gate = running
                    #expect(apply(input, to: &gate, run: run).isEmpty, "\(spec) \(input)")
                    #expect(gate == running, "\(spec) \(input)")
                default: break
                }
            }
        }
    }

    @Test("I2: .playing erscheint nur aus confirmed, mit Roh-Playing und ohne Pausenwunsch")
    func i2PlayingOnlyFromConfirmedWithoutPauseWish() {
        for spec in GateRig.matrix {
            let (start, run) = GateRig.make(spec)
            for input in Input.all {
                var gate = start
                let orders = apply(input, to: &gate, run: run)
                guard orders.contains(.publish(.playing)) else { continue }
                if case .begin = input { continue }
                #expect(gate.phase == .confirmed && gate.rawPlaying && gate.pauseStand == .none, "\(spec) \(input)")
            }
        }
    }

    @Test("I3: nach terminal ändert nur ein Start (begin, Neuansatz) etwas")
    func i3TerminalStaysSilent() {
        for spec in GateRig.matrix where spec.terminal {
            let (start, run) = GateRig.make(spec)
            for input in Input.all where !isStart(input) {
                var gate = start
                let orders = apply(input, to: &gate, run: run)
                #expect(orders.isEmpty, "\(spec) \(input): \(orders)")
                #expect(gate == start, "\(spec) \(input)")
            }
        }
    }

    @Test("I4: der terminale Zustand wird genau einmal veröffentlicht, endRun genau einmal")
    func i4TerminalPublishedOnce() {
        let terminals: [(String, (inout Gate) -> [Gate.Order])] = [
            ("giveUp", { $0.giveUp() }), ("fail", { $0.fail() }), ("end", { $0.end() }), ("ownStop", { $0.ownStop() })
        ]
        for (name, first) in terminals {
            var (gate, run) = GateRig.confirmedRun()
            var all = first(&gate)
            for input in Input.all where !isStart(input) {
                all += apply(input, to: &gate, run: run)
            }
            let published = all.filter { $0 == .publish(.failed) || $0 == .publish(.ended) }
            #expect(published.count == (name == "ownStop" ? 0 : 1), "\(name): \(published)")
            #expect(all.filter { if case .endRun = $0 { true } else { false } }.count == 1, "\(name)")
        }
        // Rohfehler: einmal, auch wenn danach noch Fehler, Stopp und Aufgabe folgen.
        var (gate, _) = GateRig.confirmedRun()
        var orders = gate.receive(.error, stamp: GateRig.stamp(gate))
        orders += gate.receive(.error, stamp: GateRig.stamp(gate))
        orders += gate.receive(.stopping, stamp: GateRig.stamp(gate))
        orders += gate.giveUp() + gate.fail()
        #expect(orders.filter { $0 == .publish(.failed) }.count == 1)
    }

    @Test("I5: das Budget ändert sich nur bei gestartetem Neuansatz, bei bestätigtem Fortschritt und beim neuen Medium")
    func i5BudgetChangesOnlyOnRetryOrProgress() {
        for spec in GateRig.matrix {
            let (start, run) = GateRig.make(spec)
            for input in Input.all {
                var gate = start
                let orders = apply(input, to: &gate, run: run)
                guard gate.budget != start.budget else { continue }
                switch input {
                case .begin(let reason): #expect(reason != .retry && !orders.isEmpty, "\(spec) \(input)")
                case .retry: #expect(gate.budget.used == start.budget.used + 1, "\(spec) \(input)")
                default: Issue.record("\(spec) \(input): Budget \(start.budget) → \(gate.budget)")
                }
            }
        }
    }

    @Test("I6: pause() geht nur nach Roh-Playing an VLC")
    func i6PauseOnlyAfterRawPlaying() {
        for spec in GateRig.matrix {
            let (start, run) = GateRig.make(spec)
            for input in Input.all {
                var gate = start
                let orders = apply(input, to: &gate, run: run)
                guard orders.contains(.sendPause) else { continue }
                #expect(gate.phase == .startedRaw || gate.phase == .confirmed, "\(spec) \(input)")
                // Roh-Playing muss gesehen sein: entweder schon vor dem Befehl oder durch diese Eingabe.
                #expect(spec.phase != .opening || gate.rawPlaying, "\(spec) \(input): pause() ohne Roh-Playing")
            }
        }
    }
}
