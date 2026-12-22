import Foundation
@testable import IPTVPlayback

/// Hilfen für die Tests des Gegenmittels nach frühem Halt (B-930 D2-4b): Läufe über öffentliche Befehle herstellen, Proben mit Raten
/// speisen, Gegenmittel ausführen wie die Engine.
enum HeldRig {
    typealias Gate = PlaybackRunGate
    typealias Resume = HeldResumeProfile

    static func profile(_ resume: Resume) -> StartEvidence.MediaProfile {
        StartEvidence.MediaProfile(isLive: true, heldResume: resume)
    }

    /// Ein bestätigter, **unreifer** Lauf: Roh-`Playing` und ein Bild, aber noch kein Beweis „läuft“.
    static func immature(_ resume: Resume = .seekBack) -> (gate: Gate, run: Gate.RunID) {
        var gate = Gate()
        let run = gate.begin(.load, generation: 1, profile: profile(resume))!.runID
        _ = gate.receive(.opening, stamp: stamp(gate))
        _ = gate.receive(.playing, stamp: stamp(gate))
        _ = gate.noteEvidence(GateRig.picture, for: run)
        return (gate, run)
    }

    static func stamp(_ gate: Gate) -> VLC4SignalTranslator.Stamp { GateRig.stamp(gate) }

    /// Eine zeitgestempelte Probenreihe mit Raten (je Probe 0,5 s, 6 gezeigte Bilder, bei `stuck` dazu 13 verlorene). `clock` läuft weiter.
    struct Flow {
        var clock = 100.0
        var shown = 0
        var lost = 0
        var decoded = 0

        mutating func samples(_ count: Int, stuck: Bool, gate: inout Gate, run: Gate.RunID) -> [[Gate.Order]] {
            (0..<count).map { _ in
                clock += 0.5
                shown += 6
                lost += stuck ? 13 : 0
                decoded += 6 + (stuck ? 13 : 0)
                let reading = Gate.Reading(
                    evidence: .init(displayedPicturesGain: shown), outputGrew: true, picture: .expected, uptime: clock,
                    lostPicturesGain: lost, decodedVideoGain: decoded
                )
                return gate.noteEvidence(reading, for: run)
            }
        }
    }

    /// Bringt einen Lauf zur Reife: fünf laufende Proben (1 s Anlauf, 1 s Fenster).
    static func mature(_ gate: inout Gate, _ run: Gate.RunID, _ flow: inout Flow) {
        _ = flow.samples(5, stuck: false, gate: &gate, run: run)
    }

    /// Pause mit Roh-`Paused`: der Halt, wie ihn Abdeckung oder Hintergrund auslösen.
    @discardableResult
    static func hold(_ gate: inout Gate) -> [Gate.Order] {
        let orders = gate.requestPause()
        _ = gate.receive(.paused, stamp: stamp(gate))
        return orders
    }

    /// Führt `.resyncHeldPosition` wie die Engine aus (K5): erlaubt, Sprung offen.
    @discardableResult
    static func executeResync(_ gate: inout Gate) -> Gate.SeekAnswer {
        gate.requestSeek(resyncingHeld: true)
    }
}
