import Foundation
import Testing
@testable import IPTVPlayback

/// B-930 D2-3b, Produkttabelle G: Phase × Pausenstand × Herkunft × Sprungstand gegen jede Wirkung.
/// Die Erwartung steht **nicht** als Spiegel von `allows(_:)` hier, sondern als Prosa-Tabelle je Wirkung
/// (Plan Abschnitt 1). Jeder Zustand wird über öffentliche Befehle hergestellt und gegen die Spezifikation
/// geprüft, bevor er verwendet wird.
@Suite("Lauf-Gate: Produkttabelle G")
struct PlaybackRunGateProductTests {
    typealias Gate = PlaybackRunGate
    typealias Spec = GateRig.Spec

    /// `rawPausedNoWish`: VLC meldete `Paused`, ohne dass jemand Pause wollte. Dann gilt die Wiedergabe als
    /// angehalten — kein `.playing`, kein `play()` aus dem Sprung, kein Stillstandsurteil.
    ///
    /// Die Wirkungstabelle als Erwartung. `everConfirmed`: ein bestätigter Lauf dieses Mediums gab es
    /// schon — im bestätigten Zustand und bei einem Neuansatz immer, beim ersten Lauf davor nicht.
    private func expectation(_ effect: Gate.Effect, _ spec: Spec) -> Bool {
        let started = spec.phase == .startedRaw || spec.phase == .confirmed
        let confirmed = spec.phase == .confirmed
        switch effect {
        case .publishLoading, .sendPlay: return spec.running
        // Verankern darf nur ein freigegebener Lauf: kein Pausenwunsch, kein Selbstanhalten (N5, K4).
        case .anchorWallClock: return spec.running && spec.pause == .none
        case .publishPaused, .clockSample, .sendPause, .restoreTrackPlan: return started
        case .endJudgement, .releasePicture: return confirmed
        case .publishPlaying: return confirmed && spec.pause == .none
        case .synthesizeOpening: return spec.phase == .opening
        case .teardownResources: return true
        default: return stateDependentExpectation(effect, spec)
        }
    }

    private func stateDependentExpectation(_ effect: Gate.Effect, _ spec: Spec) -> Bool {
        let confirmed = spec.phase == .confirmed
        let everConfirmed = confirmed || spec.origin == .retry
        switch effect {
        // Im frühen Halt (die Läufe der Matrix sind unreif) schreibt nichts mehr die bestätigte Lage.
        case .rememberConfirmedState:
            let held = [GateRig.Pause.sent, .paused, .earlySent, .rawPausedNoWish].contains(spec.pause)
            return confirmed && (spec.seek == .none || spec.seek == .landed) && !held
        // Ein Sprung ruft `play()` nur, wenn VLC läuft (Roh-`Playing` gesehen) und niemand Pause will (N2).
        case .seekMayCallPlay: return spec.running && spec.phase != .opening && spec.pause == .none
        case .stallJudgement: return spec.running && everConfirmed && spec.pause == .none && spec.seek != .pending
        // Entstummen nur ohne Stummhalten: Ein Pausenwunsch vor dem ersten Roh-`Playing` hält den Ton (`audioHeld`).
        case .audible: return spec.running && spec.pause != .wanted && spec.pause != .earlySent
        default: return false
        }
    }

    @Test("Die Matrix ist über öffentliche Befehle erreichbar: jeder Zustand ist, was er sein soll")
    func everyStateIsReachable() {
        for spec in GateRig.matrix {
            let (gate, _) = GateRig.make(spec)
            #expect(GateRig.phaseMatches(gate, spec), "\(spec): Phase \(gate.phase)")
            guard spec.running else { continue }
            #expect(gate.pauseStand == spec.expectedPauseStand, "\(spec)")
            #expect(gate.seek.stand == spec.expectedSeekStand, "\(spec)")
            if spec.origin == .retry { #expect(gate.origin == .retry(attempt: 1), "\(spec)") }
        }
    }

    @Test("Produkt G: jede Wirkung in jedem Zustand folgt der Tabelle (Zustände × 16 Wirkungen)")
    func effectsFollowTheTable() {
        for spec in GateRig.matrix where spec.phase != .idle {
            let (gate, run) = GateRig.make(spec)
            for effect in Gate.Effect.allCases {
                #expect(
                    gate.permits(effect, for: run) == expectation(effect, spec),
                    "\(effect) in \(spec)"
                )
            }
        }
    }

    @Test("Ein ersetzter oder nie begonnener Lauf darf nichts außer dem Abbau (idle, abandon, begin)")
    func replacedRunsPermitOnlyTeardown() {
        let (idle, idleRun) = GateRig.make(.init(phase: .idle, pause: .none, origin: .first, seek: .none))
        let foreign = Gate.RunID(epoch: 99, generation: 99)
        // Nach `abandon` ist der Lauf abgelöst: `replaced` ist die Antwort auf seine RunID, nicht ein Zustand.
        #expect(idle.current == nil)
        #expect(idle.standing(of: idleRun) == .replaced)
        for effect in Gate.Effect.allCases {
            let allowed = effect == .teardownResources
            #expect(idle.permits(effect, for: idleRun) == allowed, "idle/abandon \(effect)")
            #expect(idle.permits(effect, for: foreign) == allowed, "fremd \(effect)")
        }
        // Durch einen neuen Start ersetzt: der alte Lauf ist `replaced`, der neue erlaubt wieder.
        var (gate, old) = GateRig.confirmedRun()
        let fresh = gate.begin(.load, generation: 2)!.runID
        #expect(gate.standing(of: old) == .replaced)
        #expect(gate.standing(of: fresh) == .current(.opening))
        for effect in Gate.Effect.allCases {
            #expect(gate.permits(effect, for: old) == (effect == .teardownResources), "ersetzt \(effect)")
        }
        #expect(gate.permits(.sendPlay, for: fresh))
    }
}

private extension GateRig.Spec {
    var expectedPauseStand: PlaybackRunGate.PauseStand {
        switch pause {
        case .none, .rawPausedNoWish: .none
        case .wanted: .wanted
        case .sent, .earlySent: .sent
        case .paused: .paused
        }
    }

    var expectedSeekStand: SeekStand.Stand {
        switch seek {
        case .none: .none
        case .pending: .pending
        case .landed: .landed
        case .unconfirmed: .unconfirmed
        }
    }
}
