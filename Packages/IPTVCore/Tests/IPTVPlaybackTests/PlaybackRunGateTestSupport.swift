import Foundation
@testable import IPTVPlayback

/// Hilfen für die Lauf-Gate-Tests (B-930 D2-3b): Zustände werden **nur über öffentliche Befehle**
/// hergestellt — es gibt keine Hintertür, die einen Zustand setzt, den kein Weg erreicht.
enum GateRig {
    typealias Gate = PlaybackRunGate
    typealias Event = VLC4SignalTranslator.Event

    enum Phase: CaseIterable { case idle, opening, startedRaw, confirmed, ended, failed, ownStop }
    enum Pause: CaseIterable { case none, wanted, sent, paused, earlySent, rawPausedNoWish }
    enum Origin: CaseIterable { case first, retry }
    enum Seek: CaseIterable { case none, pending, landed, unconfirmed }

    /// Ein Eintrag der Zustandsmatrix.
    struct Spec: CustomStringConvertible {
        var phase: Phase
        var pause: Pause
        var origin: Origin
        var seek: Seek

        var description: String { "\(phase)/\(pause)/\(origin)/\(seek)" }
        var running: Bool { phase == .opening || phase == .startedRaw || phase == .confirmed }
        var terminal: Bool { phase == .ended || phase == .failed || phase == .ownStop }
    }

    /// Alle erreichbaren Kombinationen: `wanted` gibt es nur vor dem ersten Roh-`Playing`, `sent`,
    /// `paused` und `earlySent` erst danach; für `idle` und `terminal` variieren Pause und Sprung nicht.
    static var matrix: [Spec] {
        var specs: [Spec] = []
        for origin in Origin.allCases {
            for seek in Seek.allCases {
                for pause in [Pause.none, .wanted] {
                    specs.append(Spec(phase: .opening, pause: pause, origin: origin, seek: seek))
                }
                for phase in [Phase.startedRaw, .confirmed] {
                    for pause in [Pause.none, .sent, .paused, .earlySent, .rawPausedNoWish] {
                        specs.append(Spec(phase: phase, pause: pause, origin: origin, seek: seek))
                    }
                }
            }
            for phase in [Phase.ended, .failed, .ownStop] {
                specs.append(Spec(phase: phase, pause: .none, origin: origin, seek: .none))
            }
        }
        specs.append(Spec(phase: .idle, pause: .none, origin: .first, seek: .none))
        return specs
    }

    static let picture = Gate.Reading(evidence: .init(displayedPicturesGain: 1), outputGrew: true)

    static func stamp(_ gate: Gate, epochOffset: Int = 0, role: VLC4SignalTranslator.Role = .active) -> VLC4SignalTranslator.Stamp {
        VLC4SignalTranslator.Stamp(epoch: (gate.current?.epoch ?? 0) + epochOffset, role: role)
    }

    /// Bringt einen Lauf bis zur bestätigten Wiedergabe.
    static func confirmedRun(profile: StartEvidence.MediaProfile = .init(isLive: false)) -> (Gate, Gate.RunID) {
        var gate = Gate()
        let started = gate.begin(.load, generation: 1, profile: profile)!
        _ = gate.receive(.opening, stamp: stamp(gate))
        _ = gate.receive(.playing, stamp: stamp(gate))
        _ = gate.noteEvidence(picture, for: started.runID)
        return (gate, started.runID)
    }

    /// Stellt den Zustand `spec` her und liefert den aktuellen Lauf (bei `idle`: einen ersetzten).
    static func make(_ spec: Spec) -> (gate: Gate, run: Gate.RunID) {
        var gate = Gate()
        var run = gate.begin(.load, generation: 1)!.runID
        if spec.origin == .retry { run = retried(&gate, first: run) }
        if spec.phase == .idle {
            _ = gate.abandon()
            return (gate, run)
        }
        reach(spec, in: &gate, run: run)
        applySeek(spec.seek, to: &gate, run: run)
        switch spec.phase {
        case .ended: _ = gate.end()
        case .failed: _ = gate.fail()
        case .ownStop: _ = gate.ownStop()
        default: break
        }
        return (gate, run)
    }

    /// Erster Lauf bis zur Bestätigung, dann ein Neuansatz nach Stillstand.
    private static func retried(_ gate: inout Gate, first: Gate.RunID) -> Gate.RunID {
        _ = gate.receive(.opening, stamp: stamp(gate))
        _ = gate.receive(.playing, stamp: stamp(gate))
        _ = gate.noteEvidence(picture, for: first)
        guard case .go(let started, _) = gate.requestRetry(
            cause: .stalled(.stalled), snapshot: .init(), for: gate.current ?? .init(epoch: -1, generation: -1)
        ) else {
            fatalError("Neuansatz nicht möglich")
        }
        return started.runID
    }

    /// Führt den Lauf bis zu Phase und Pausenstand der Spezifikation.
    private static func reach(_ spec: Spec, in gate: inout Gate, run: Gate.RunID) {
        _ = gate.receive(.opening, stamp: stamp(gate))
        if spec.pause == .wanted || spec.pause == .earlySent { _ = gate.requestPause() }
        if spec.phase != .opening {
            _ = gate.receive(.playing, stamp: stamp(gate))
            if spec.pause == .sent || spec.pause == .paused { _ = gate.requestPause() }
            if spec.pause == .paused || spec.pause == .rawPausedNoWish { _ = gate.receive(.paused, stamp: stamp(gate)) }
        }
        if spec.phase == .confirmed || spec.terminal { _ = gate.noteEvidence(picture, for: run) }
    }

    private static func applySeek(_ seek: Seek, to gate: inout Gate, run: Gate.RunID) {
        guard seek != .none, gate.allowsSeekForRig else { return }
        _ = gate.requestSeek()
        switch seek {
        case .landed: _ = gate.settleSeek(.init(rule: .landed), seekID: gate.seek.id, for: run)
        case .unconfirmed: _ = gate.settleSeek(.init(rule: .timedOut), seekID: gate.seek.id, for: run)
        case .none, .pending: break
        }
    }

    static func phaseMatches(_ gate: Gate, _ spec: Spec) -> Bool {
        switch (spec.phase, gate.phase) {
        case (.idle, .idle), (.opening, .opening), (.startedRaw, .startedRaw), (.confirmed, .confirmed): true
        case (.ended, .terminal(.ended)), (.failed, .terminal(.failed)), (.ownStop, .terminal(.ownStop)): true
        default: false
        }
    }
}

private extension PlaybackRunGate {
    /// Die Rig-Hilfe setzt Sprünge nur in laufenden Läufen ab.
    var allowsSeekForRig: Bool { !phase.isTerminal && phase != .idle }
}

extension Array where Element == PlaybackRunGate.Order {
    /// Ohne die Aufträge des Gegenmittels nach frühem Halt (B-930 D2-4b): Die Tests, die dies benutzen, prüfen den Befehlsweg von Pause und
    /// Play; das Einfrieren und der Sprung stehen in `PlaybackRunGateHeldResumeTests`.
    var plain: [Element] { filter { $0 != .captureHeldLocation && $0 != .resyncHeldPosition } }
}
