import Foundation
import Testing
@testable import IPTVPlayback

/// B-930 D2-3b (Neuentwurf N2, K1, K4, K7): Die **Übernahmephase** an jeder Schreibstelle des Gates. Je Test eine
/// Schreibstelle bzw. eine Zeile der Übergangstabelle (`PlaybackRunGate+Handoff.swift`); das Alphabet
/// (`PlaybackRunGateHandoffAlphabetTests`) prüft die Kombinationen, diese Tests die benannten Fälle.
@Suite("Lauf-Gate – Übernahmephase")
struct PlaybackRunGateHandoffTests {
    typealias Gate = PlaybackRunGate

    private struct Rig {
        var gate: Gate
        var run: Gate.RunID
        var ticket: Gate.HandoffTicket
        var orders: [Gate.Order]
    }

    /// Übernahme bis zum ersten eigenen Bild (die Anfrage ist ausgegeben, noch nicht beantwortet).
    private func takeoverAtFirstPicture(wishBeforePicture: Bool = false) -> Rig {
        var gate = Gate()
        let started = gate.begin(.takeover, generation: 1)!
        _ = gate.receive(.playing, stamp: GateRig.stamp(gate))
        if wishBeforePicture { _ = gate.requestPause() }
        let orders = gate.noteEvidence(GateRig.picture, for: started.runID)
        return Rig(gate: gate, run: started.runID, ticket: gate.ticketOrIssue, orders: orders)
    }

    private func consent(_ rig: inout Rig, _ answer: Gate.AudioConsent) -> [Gate.Order] {
        rig.gate.audioConsent(answer, ticket: rig.ticket, for: rig.run)
    }

    // MARK: Übergangstabelle N2

    @Test("none → awaitingPicture: die Übernahme öffnet stumm; das Ticket entsteht mit der Phase")
    func takeoverOpensTheHandoff() {
        var gate = Gate()
        let started = gate.begin(.takeover, generation: 1)!
        #expect(started.orders.contains(.openMedia(muted: true)))
        #expect(gate.handoff == .open(gate.ticketOrIssue, .awaitingPicture))
        #expect(gate.audioHeld)
        #expect(!gate.permits(.publishPlaying, for: started.runID) && !gate.permits(.anchorWallClock, for: started.runID))
        // Die nächste Übernahme bekommt ein neues Ticket.
        let first = gate.handoffTicket
        _ = gate.begin(.takeover, generation: 2)
        #expect(gate.handoffTicket != first)
    }

    @Test("awaitingPicture → awaitingConsent: das erste eigene Bild gibt das Bild frei, die Anfrage ist der letzte Auftrag")
    func sequenceHasNoStartEffects() {
        let rig = takeoverAtFirstPicture()
        #expect(rig.orders == [.releasePicture, .rememberConfirmedState, .requestAudioConsent(rig.ticket)])
        #expect(rig.gate.handoff == .open(rig.ticket, .awaitingConsent))
        #expect(rig.gate.consentOpen)
        #expect(!rig.orders.contains(.publish(.playing)) && !rig.orders.contains(.startWallClock))
    }

    @Test("Ton und Uhr ohne Bild bestätigen den Lauf, geben aber weder Bild frei noch fragen sie")
    func audioAndClockWithoutPictureDoNotAsk() {
        var gate = Gate()
        let run = gate.begin(.takeover, generation: 1)!.runID
        _ = gate.receive(.playing, stamp: GateRig.stamp(gate))
        let byAudio = gate.noteEvidence(.init(evidence: .init(audioGain: 4), outputGrew: true), for: run)
        #expect(gate.phase == .confirmed)
        #expect(!byAudio.contains(.releasePicture) && !byAudio.contains(.publish(.playing)) && !byAudio.contains(.startWallClock))
        #expect(!byAudio.contains { if case .requestAudioConsent = $0 { true } else { false } })
        #expect(gate.handoff == .open(gate.ticketOrIssue, .awaitingPicture))
    }

    @Test("awaitingPicture mit Pausenwunsch: Bildfreigabe, keine Anfrage, die Phase bleibt offen (K1)")
    func pictureWithWishDoesNotAsk() {
        let rig = takeoverAtFirstPicture(wishBeforePicture: true)
        #expect(rig.orders == [.releasePicture, .rememberConfirmedState])
        #expect(rig.gate.handoff == .open(rig.ticket, .awaitingConsent))
        #expect(!rig.gate.consentOpen)
        #expect(rig.gate.audioHeld)
    }

    @Test("awaitingConsent → none: Ja gibt Ton, „spielt“ und Uhrstart frei — genau einmal")
    func grantedStartsOnce() {
        var rig = takeoverAtFirstPicture()
        #expect(consent(&rig, .granted) == [.setAudioMuted(false), .publish(.playing), .startWallClock])
        #expect(rig.gate.handoff == .none)
        #expect(consent(&rig, .granted).isEmpty)
        #expect(rig.gate.noteEvidence(GateRig.picture, for: rig.run).filter { $0 == .publish(.playing) }.isEmpty)
        #expect(rig.gate.permits(.anchorWallClock, for: rig.run))
    }

    @Test("Nein: B bleibt stumm und pausiert, die Uhr steht, die Phase bleibt offen (K1)")
    func deniedPausesWithoutStart() {
        var rig = takeoverAtFirstPicture()
        #expect(consent(&rig, .denied) == [.setAudioMuted(true), .sendPause, .freezeWallClock])
        #expect(rig.gate.handoff == .open(rig.ticket, .awaitingConsent))
        #expect(rig.gate.pauseWished && rig.gate.audioHeld)
        let more = rig.gate.receive(.playing, stamp: GateRig.stamp(rig.gate)) + rig.gate.noteEvidence(GateRig.picture, for: rig.run)
        #expect(!more.contains(.publish(.playing)) && !more.contains(.startWallClock))
        #expect(!rig.gate.permits(.anchorWallClock, for: rig.run))
    }

    @Test("Ein Roh-Paused bei offener Anfrage und aufgehobenem Wunsch ist ohne überholten Befehl ein Selbstanhalten (K2)")
    func pausedWhileConsentIsOpenIsASelfHalt() {
        var rig = takeoverAtFirstPicture()
        _ = consent(&rig, .denied)
        #expect(rig.gate.requestPlay() == [.requestAudioConsent(rig.ticket)])
        #expect(rig.gate.ledger.openPause?.overtaken == false, "ein Play in der Phase überholt die Pause nicht: es sendet keins")
        #expect(rig.gate.receive(.paused, stamp: GateRig.stamp(rig.gate)) == [.freezeWallClock, .publish(.paused)])
        #expect(rig.gate.selfHalted)
    }

    @Test("Ja bei Pausenwunsch zwischen Anfrage und Antwort: B bleibt stumm, die Uhr steht, die Phase bleibt")
    func pauseWishBeforeAnswerWins() {
        var rig = takeoverAtFirstPicture()
        _ = rig.gate.requestPause()
        #expect(consent(&rig, .granted) == [.freezeWallClock])
        #expect(rig.gate.handoff == .open(rig.ticket, .awaitingConsent))
    }

    // MARK: K1 — Play fragt neu (Nutzerentscheid 3)

    @Test("K1: Bild bei Pausenwunsch → Play → Anfrage → Nein → stumm und angehalten")
    func wishThenPlayAsksThenDenied() {
        var rig = takeoverAtFirstPicture(wishBeforePicture: true)
        #expect(rig.gate.requestPlay() == [.requestAudioConsent(rig.ticket)], "Play entstummt nie von selbst")
        #expect(!rig.gate.pauseWished)
        #expect(consent(&rig, .denied).contains(.setAudioMuted(true)))
        #expect(rig.gate.pauseWished && rig.gate.audioHeld)
        #expect(!rig.gate.permits(.publishPlaying, for: rig.run))
    }

    @Test("K1: Abgelehnt → Play → Nein → stumm; abgelehnt → Play → Ja → genau ein Start")
    func deniedThenPlayAsksAgain() {
        var rig = takeoverAtFirstPicture()
        _ = consent(&rig, .denied)
        // VLC bestätigt die Pause.
        _ = rig.gate.receive(.paused, stamp: GateRig.stamp(rig.gate))
        #expect(rig.gate.requestPlay() == [.requestAudioConsent(rig.ticket)])
        #expect(consent(&rig, .denied) == [.setAudioMuted(true), .freezeWallClock])
        #expect(rig.gate.requestPlay() == [.requestAudioConsent(rig.ticket)], "nach jeder Antwort darf ein Play erneut fragen")
        // Ja: B wird fortgesetzt; „spielt“ und die Uhr kommen mit dem Roh-Playing, genau einmal. D2-4 (R-B1, K2): Ein vor dem
        // Bildbeweis angehaltenes B bekommt vor dem freigegebenen Fortsetzen den Rücksprung — er gibt selbst nichts frei.
        #expect(consent(&rig, .granted) == [.setAudioMuted(false), .rewindToStart, .sendPlay])
        #expect(rig.gate.handoff == .none)
        let playing = rig.gate.receive(.playing, stamp: GateRig.stamp(rig.gate))
        #expect(playing.filter { $0 == .publish(.playing) }.count == 1 && playing.contains(.startWallClock))
        #expect(consent(&rig, .granted).isEmpty)
    }

    @Test("K1: höchstens eine offene Anfrage — ein zweites Play fragt nicht noch einmal")
    func atMostOneOpenRequest() {
        var rig = takeoverAtFirstPicture()
        _ = consent(&rig, .denied)
        #expect(rig.gate.requestPlay() == [.requestAudioConsent(rig.ticket)])
        #expect(rig.gate.requestPlay().isEmpty)
        #expect(rig.gate.consentOpen)
    }

    @Test("Berechtigungsentzug zwischen Pause und erneutem Play (Entscheid 3): die Sitzung fragt frisch und lehnt ab")
    func revokedPermissionBetweenPauseAndPlay() {
        // Pausenwunsch bei der Übernahme, später Play: Die Prüfung läuft neu, nicht aus der Erinnerung.
        var rig = takeoverAtFirstPicture(wishBeforePicture: true)
        _ = rig.gate.receive(.paused, stamp: GateRig.stamp(rig.gate))
        #expect(rig.gate.requestPlay() == [.requestAudioConsent(rig.ticket)])
        #expect(consent(&rig, .denied).contains(.setAudioMuted(true)))
        #expect(rig.gate.audioHeld && !rig.gate.playbackReleased)
        _ = rig.gate.receive(.paused, stamp: GateRig.stamp(rig.gate))
        #expect(rig.gate.pauseStand == .paused)
    }

    // MARK: Abbruch ohne Bild (E3, K5)

    @Test("E3: Tonzuwachs, Bild abwesend, kein Bild → Stopp, Abbruch gemeldet, terminal und ruhig (H6)")
    func noPictureAbortsTheHandoff() {
        var gate = Gate()
        let run = gate.begin(.takeover, generation: 1)!.runID
        let ticket = gate.ticketOrIssue
        _ = gate.receive(.playing, stamp: GateRig.stamp(gate))
        let orders = gate.noteEvidence(.init(evidence: .init(audioGain: 3), outputGrew: true, picture: .absent), for: run)
        #expect(orders == [.sendStop, .endRun(includesStallWatch: true), .declineHandoff(ticket, .noPicture)])
        #expect(gate.phase == .terminal(.ownStop) && gate.handoff == .none)
        #expect(gate.noteEvidence(GateRig.picture, for: run).isEmpty)
        #expect(gate.audioConsent(.granted, ticket: ticket, for: run).isEmpty)
        for effect in Gate.Effect.allCases where effect != .teardownResources {
            #expect(!gate.permits(effect, for: run), "\(effect)")
        }
    }

    @Test("E3: ohne Befund (unknown, expected) oder mit Bild bricht nichts ab")
    func noAbortWithoutTheCondition() {
        for picture: Gate.PictureExpectation in [.unknown, .expected] {
            var gate = Gate()
            let run = gate.begin(.takeover, generation: 1)!.runID
            _ = gate.receive(.playing, stamp: GateRig.stamp(gate))
            let orders = gate.noteEvidence(.init(evidence: .init(audioGain: 3), outputGrew: true, picture: picture), for: run)
            #expect(!orders.contains { if case .declineHandoff = $0 { true } else { false } }, "\(picture)")
            #expect(gate.phase == .confirmed)
        }
        var gate = Gate()
        let run = gate.begin(.takeover, generation: 1)!.runID
        _ = gate.receive(.playing, stamp: GateRig.stamp(gate))
        let both = gate.noteEvidence(.init(evidence: .init(displayedPicturesGain: 1, audioGain: 3), picture: .absent), for: run)
        #expect(!both.contains { if case .declineHandoff = $0 { true } else { false } }, "mit Bild kein Abbruch")
    }

    @Test("K5: verspätete Spurerkennung — erst `unknown`, später `absent`: der Abbruch folgt der späteren Ablesung")
    func lateTrackDetectionAbortsAtTheLaterReading() {
        var gate = Gate()
        let run = gate.begin(.takeover, generation: 1)!.runID
        _ = gate.receive(.playing, stamp: GateRig.stamp(gate))
        let early = gate.noteEvidence(.init(evidence: .init(audioGain: 3), picture: .unknown), for: run)
        #expect(!early.contains { if case .declineHandoff = $0 { true } else { false } })
        let later = gate.noteEvidence(.init(evidence: .init(audioGain: 5), picture: .absent), for: run)
        #expect(later.contains { if case .declineHandoff = $0 { true } else { false } })
    }

    @Test("E3 gilt nur in awaitingPicture: nach dem ersten Bild bricht ein Befund `absent` nichts mehr ab")
    func noAbortAfterThePictureStage() {
        var rig = takeoverAtFirstPicture()
        let orders = rig.gate.noteEvidence(.init(evidence: .init(displayedPicturesGain: 1, audioGain: 3), picture: .absent), for: rig.run)
        #expect(!orders.contains { if case .declineHandoff = $0 { true } else { false } })
        #expect(rig.gate.phase == .confirmed)
    }

    @Test("Ton, Tonzuwachs, verspätete Videospur, erstes Bild — kein Abbruch, die Phase geht regulär zur Zustimmung")
    func audioFirstThenLateVideoTrackThenPictureKeepsTheTakeover() {
        var gate = Gate()
        let run = gate.begin(.takeover, generation: 1)!.runID
        let ticket = gate.ticketOrIssue
        _ = gate.receive(.playing, stamp: GateRig.stamp(gate))
        // Spurereignis „Ton“: Die Videoliste ist noch leer — die Engine liest `unknown` (kein Abschlussbeleg).
        let audio = PlaybackRunGate.PictureExpectation.derive(audioTracks: 1, videoTracks: 0, discoveryComplete: false)
        #expect(audio == .unknown)
        for gain in [2, 4, 6] {
            let orders = gate.noteEvidence(.init(evidence: .init(audioGain: gain), picture: audio), for: run)
            #expect(!orders.contains { if case .declineHandoff = $0 { true } else { false } }, "Tonzuwachs \(gain)")
            #expect(!orders.contains(.sendStop))
        }
        #expect(gate.phase != .terminal(.ownStop))
        // Die Videospur erscheint, dann das erste Bild.
        let video = PlaybackRunGate.PictureExpectation.derive(audioTracks: 1, videoTracks: 1, discoveryComplete: false)
        #expect(video == .expected)
        let withPicture = gate.noteEvidence(
            .init(evidence: .init(displayedPicturesGain: 1, audioGain: 8), outputGrew: true, picture: video), for: run
        )
        #expect(withPicture.contains(.releasePicture))
        #expect(withPicture.last == .requestAudioConsent(ticket))
        #expect(gate.handoff == .open(ticket, .awaitingConsent))
    }
}
