import Foundation
import Testing
@testable import IPTVPlayback

/// B-930 D2-3b: Die Haltezustände der Übernahmephase — Pausenwunsch und Selbstanhalten
/// (die Abdeckung entscheidet die Sitzung; ihr Nein wird als `denied` zum Pausenwunsch) — gegen jeden Weg, der die
/// Phase beendet oder entstummt.
@Suite("Lauf-Gate – Übernahmephase: Haltezustände")
struct PlaybackRunGateHandoffHoldTests {
    typealias Gate = PlaybackRunGate

    /// Roh-Paused ohne Befehl, VLC **bleibt** angehalten, erstes Bild. (Mit unaufgefordertem
    /// Roh-Playing dazwischen — der Fall der Runde — gilt seit Entscheid 6 der nächste Test.)
    @Test("R5-P1: Selbstanhalten vor dem ersten Bild, VLC bleibt angehalten — keine Anfrage, kein Entstummen, kein „spielt“ bis Play")
    func selfHaltBeforeThePictureAsksNothing() {
        var gate = Gate()
        let run = gate.begin(.takeover, generation: 1)!.runID
        let ticket = gate.handoffTicket!
        _ = gate.receive(.playing, stamp: GateRig.stamp(gate))
        _ = gate.receive(.paused, stamp: GateRig.stamp(gate))
        #expect(gate.selfHalted)
        let atPicture = gate.noteEvidence(GateRig.picture, for: run)
        #expect(atPicture.contains(.releasePicture))
        #expect(!atPicture.contains { if case .requestAudioConsent = $0 { true } else { false } }, "keine Anfrage bei Selbsthalt")
        #expect(!atPicture.contains(.setAudioMuted(false)) && !atPicture.contains(.publish(.playing)) && !atPicture.contains(.startWallClock))
        #expect(gate.handoff == .open(ticket, .awaitingConsent) && gate.audioHeld && !gate.consentOpen)
        #expect(gate.requestPlay().plain == [.requestAudioConsent(ticket)])
        let granted = gate.audioConsent(.granted, ticket: ticket, for: run)
        #expect(granted.contains(.setAudioMuted(false)) && granted.contains(.sendPlay))
        #expect(!gate.selfHalted && gate.handoff == .none)
        #expect(gate.receive(.playing, stamp: GateRig.stamp(gate)).contains(.publish(.playing)))
    }

    /// Die Folge unter Entscheid 6: Selbstanhalten → unaufgefordertes Roh-Playing → erstes Bild. Der Halt ist
    /// weg, die Phase läuft normal: Bild → Anfrage → Ja → Ton und „spielt“. Vor dem Ja bleibt B stumm.
    @Test("Entscheid 6: Selbstanhalten, unaufgefordertes Roh-Playing, Bild — die Phase fragt, vor dem Ja kein Ton, mit dem Ja „spielt“")
    func unpromptedPlayingBeforeThePictureRunsThePhaseNormally() {
        var gate = Gate()
        let run = gate.begin(.takeover, generation: 1)!.runID
        let ticket = gate.handoffTicket!
        _ = gate.receive(.playing, stamp: GateRig.stamp(gate))
        _ = gate.receive(.paused, stamp: GateRig.stamp(gate))
        let resumed = gate.receive(.playing, stamp: GateRig.stamp(gate))
        #expect(!gate.selfHalted && !resumed.contains(where: { $0 == .publish(.playing) || $0 == .setAudioMuted(false) }))
        let atPicture = gate.noteEvidence(GateRig.picture, for: run)
        #expect(atPicture.last == .requestAudioConsent(ticket))
        #expect(!atPicture.contains(.setAudioMuted(false)) && !atPicture.contains(.publish(.playing)), "vor dem Ja stumm")
        #expect(gate.audioHeld)
        let granted = gate.audioConsent(.granted, ticket: ticket, for: run)
        #expect(granted.contains(.setAudioMuted(false)) && granted.contains(.publish(.playing)) && granted.contains(.startWallClock))
    }

    /// Die Klasse: jeder Weg, der die Phase beendet oder entstummt, gegen die Haltezustände
    /// Pausenwunsch und Selbstanhalten, vor und nach der Anfrage. (Die Abdeckung entscheidet die Sitzung; ihr Nein
    /// führt als `denied` in den Pausenwunsch und damit in diese Tabelle.)
    @Test("Klasse R5: Haltezustand × Weg — nie Entstummen oder Phasenende ohne ausdrückliches Play",
          arguments: ["pausenwunsch", "selbstanhalten"], ["vorDerAnfrage", "nachDerAnfrage", "nachNein", "nachNeuansatz"])
    func holdStatesNeverReleaseAudioWithoutPlay(hold: String, path: String) {
        var gate = Gate()
        let run = gate.begin(.takeover, generation: 1)!.runID
        let ticket = gate.handoffTicket!
        _ = gate.receive(.playing, stamp: GateRig.stamp(gate))
        var orders: [Gate.Order] = []
        var current = run
        func applyHold(_ gate: inout Gate) {
            if hold == "pausenwunsch" { orders += gate.requestPause() } else { orders += gate.receive(.paused, stamp: GateRig.stamp(gate)) }
        }
        switch path {
        case "vorDerAnfrage":
            applyHold(&gate)
            orders += gate.noteEvidence(GateRig.picture, for: run)
        case "nachDerAnfrage":
            orders += gate.noteEvidence(GateRig.picture, for: run)
            applyHold(&gate)
            orders += gate.audioConsent(.granted, ticket: ticket, for: run)
        case "nachNein":
            orders += gate.noteEvidence(GateRig.picture, for: run)
            orders += gate.audioConsent(.denied, ticket: ticket, for: run)
            applyHold(&gate)
            _ = gate.receive(.playing, stamp: GateRig.stamp(gate))
        default:
            // Ton bestätigt den Lauf (ohne Bild), dann der Haltezustand, dann Lauf-Ende und Neuansatz.
            _ = gate.noteEvidence(.init(evidence: .init(audioGain: 3), outputGrew: true), for: run)
            applyHold(&gate)
            _ = gate.receive(.stopping, stamp: GateRig.stamp(gate))
            if case .go(let started, _) = gate.requestRetry(cause: .runEnded, snapshot: .init(), for: run) {
                current = started.runID
                orders += started.orders
                _ = gate.receive(.playing, stamp: GateRig.stamp(gate))
                orders += gate.noteEvidence(GateRig.picture, for: current)
            }
        }
        #expect(!orders.contains(.setAudioMuted(false)), "\(hold)/\(path): entstummt")
        #expect(!orders.contains(.publish(.playing)) && !orders.contains(.startWallClock), "\(hold)/\(path): startet")
        #expect(gate.handoff != .none && gate.audioHeld, "\(hold)/\(path): Phase beendet")
        // Das ausdrückliche Play fragt neu; das Ja gibt frei. (Beim Neuansatz ist der Halt zum Pausenwunsch geworden,
        // Entscheid 5 — auch dort fragt erst das Play.)
        #expect(!gate.consentOpen, "\(hold)/\(path): keine offene Anfrage ohne Play")
        #expect(gate.requestPlay().plain == [.requestAudioConsent(ticket)], "\(hold)/\(path)")
        let granted = gate.audioConsent(.granted, ticket: ticket, for: current)
        #expect(granted.contains(.setAudioMuted(false)), "\(hold)/\(path): Ja gibt Ton frei")
        #expect(gate.handoff == .none)
    }

    @Test("K4/Entscheid 6: Selbstanhalten hält die Uhr, solange VLC angehalten bleibt — ein unaufgefordertes Roh-Playing beendet den Halt")
    func selfHaltHoldsTheClockWhileVLCStaysPaused() {
        var (gate, run) = GateRig.confirmedRun()
        _ = gate.receive(.paused, stamp: GateRig.stamp(gate))
        #expect(gate.selfHalted)
        _ = gate.noteEvidence(.init(evidence: .init(clockProven: true)), for: run)
        #expect(!gate.permits(.anchorWallClock, for: run) && !gate.permits(.publishPlaying, for: run), "VLC steht: keine Uhr")
        #expect(gate.selfHalted, "weder Zeit noch Belege löschen es")
        // Entscheid 6 („einfach weiterspielen“): Das unaufgeforderte Roh-Playing löscht den Halt und gilt als „spielt“.
        let orders = gate.receive(.playing, stamp: GateRig.stamp(gate))
        #expect(orders.contains(.publish(.playing)) && orders.contains(.startWallClock))
        #expect(!gate.selfHalted && gate.permits(.anchorWallClock, for: run))
    }

    @Test("Entscheid 6: Das Roh-Playing löscht nur das Selbstanhalten — ein Pausenwunsch bleibt und wird mit pause() beantwortet")
    func unpromptedPlayingNeverClearsAPauseWish() {
        var (gate, run) = GateRig.confirmedRun()
        _ = gate.receive(.paused, stamp: GateRig.stamp(gate))
        _ = gate.requestPause()
        #expect(gate.selfHalted && gate.pauseWished)
        let orders = gate.receive(.playing, stamp: GateRig.stamp(gate))
        #expect(orders.contains(.sendPause) && !orders.contains(.publish(.playing)) && !orders.contains(.startWallClock))
        #expect(!gate.selfHalted && gate.pauseWished, "der Wunsch bleibt, der Selbsthalt ist beendet")
        #expect(!gate.permits(.anchorWallClock, for: run))
    }

    @Test("R7-P2a: Selbstanhalten, VLC bleibt roh pausiert — Play sendet nur `play()`, „spielt“ kommt mit dem Roh-Playing")
    func playAfterSelfHaltWhileRawPausedWaitsForRawPlaying() {
        var (gate, _) = GateRig.confirmedRun()
        _ = gate.receive(.paused, stamp: GateRig.stamp(gate))
        #expect(gate.requestPlay().plain == [.sendPlay])
        let again = gate.receive(.playing, stamp: GateRig.stamp(gate))
        #expect(again.contains(.publish(.playing)) && again.contains(.startWallClock))
    }

    @Test("Entscheid 6: Selbstanhalten in der Übernahmephase — das Roh-Playing löscht nur den Halt, die Phase fragt, das Ja startet")
    func unpromptedPlayingInTheOpenPhaseRunsThePhaseNormally() {
        var gate = Gate()
        let run = gate.begin(.takeover, generation: 1)!.runID
        let ticket = gate.handoffTicket!
        _ = gate.receive(.playing, stamp: GateRig.stamp(gate))
        _ = gate.noteEvidence(GateRig.picture, for: run)
        _ = gate.receive(.paused, stamp: GateRig.stamp(gate))
        #expect(gate.audioConsent(.granted, ticket: ticket, for: run) == [.freezeWallClock], "Halt: Ja öffnet nichts")
        // VLC spielt von selbst weiter: kein „spielt“ und kein Ton vor der Zustimmung — die Phase fragt erneut.
        let resumed = gate.receive(.playing, stamp: GateRig.stamp(gate))
        #expect(!gate.selfHalted && gate.audioHeld)
        #expect(!resumed.contains(.publish(.playing)) && !resumed.contains(.startWallClock) && !resumed.contains(.setAudioMuted(false)))
        #expect(resumed.last == .requestAudioConsent(ticket))
        let granted = gate.audioConsent(.granted, ticket: ticket, for: run)
        #expect(granted.contains(.publish(.playing)) && granted.contains(.startWallClock) && granted.contains(.setAudioMuted(false)))
        #expect(!granted.contains(.sendPlay), "VLC spielt schon roh")
        #expect(gate.handoff == .none)
    }
}
