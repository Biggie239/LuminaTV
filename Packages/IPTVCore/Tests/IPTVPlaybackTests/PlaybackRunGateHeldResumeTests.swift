import Foundation
import Testing
@testable import IPTVPlayback

/// B-930 D2-4b (Plan 7): **Die Wege des Gegenmittels (D1–D12) und die Invarianten B1–B8**, je mit benanntem Test. Jeder Test stellt
/// seinen Zustand nur über öffentliche Befehle her. Die Alphabet-Läufe (`PlaybackRunGateHeldResumeAlphabetTests`) prüfen dieselben
/// Invarianten über alle Folgen am Referenzmodell; hier stehen die gezielten Fälle, an denen je ein Mutant rot werden muss.
@Suite("Lauf-Gate – Gegenmittel nach frühem Halt (D1–D12, B1–B8)")
struct PlaybackRunGateHeldResumeTests {
    typealias Gate = PlaybackRunGate

    // MARK: - Wege D1–D12

    @Test("D1: Play nach früher Pause springt vor sendPlay an die Haltestelle; die Pause friert die Stelle vorher ein")
    func d1PlayAfterEarlyPause() {
        var (gate, run) = HeldRig.immature()
        #expect(gate.requestPause() == [.freezeWallClock, .captureHeldLocation, .sendPause])
        _ = gate.receive(.paused, stamp: HeldRig.stamp(gate))
        #expect(gate.needsHeldRemedy)
        #expect(gate.requestPlay() == [.resyncHeldPosition, .sendPlay])
        let answer = HeldRig.executeResync(&gate)
        #expect(answer.allowed)
        #expect(gate.seek.stand == .pending)
        // Genau eine Erlaubnis je Auftrag (K5, D8): Ein zweiter Sprung dieser Art ist abgelehnt.
        #expect(!HeldRig.executeResync(&gate).allowed)
        _ = run
    }

    @Test("D1: Mit Stummhalten steht das Entstummen vor dem Gegenmittel, nie dahinter (B4)")
    func d1UnmuteKeepsItsPlace() {
        var (gate, _) = HeldRig.immature()
        _ = gate.requestPause(holdMute: true)
        _ = gate.receive(.paused, stamp: HeldRig.stamp(gate))
        #expect(gate.requestPlay() == [.setAudioMuted(false), .resyncHeldPosition, .sendPlay])
    }

    @Test("D1: Profil „neu öffnen“ ersetzt genau das sendPlay durch .reopenHeld")
    func d1ReopenReplacesSendPlay() {
        var (gate, _) = HeldRig.immature(.reopen)
        HeldRig.hold(&gate)
        #expect(gate.requestPlay() == [.reopenHeld])
        #expect(gate.reopenGrants == 1)
        #expect(gate.heldResyncGrants == 0)
    }

    @Test("D1: Pause vor dem ersten Roh-Playing und Play davor (W1) — es ging kein pause() an VLC, also kein Gegenmittel")
    func d1NoPauseSentMeansNoRemedy() {
        var gate = Gate()
        _ = gate.begin(.load, generation: 1, profile: HeldRig.profile(.seekBack))
        _ = gate.receive(.opening, stamp: HeldRig.stamp(gate))
        _ = gate.requestPause()
        #expect(!gate.needsHeldRemedy)
        #expect(gate.requestPlay().contains(.sendPlay))
        #expect(!gate.requestPlay().contains(.resyncHeldPosition))
    }

    @Test("D2: Das Ja im Neuansatz-Lauf (kein Übernahmelauf) bekommt das Gegenmittel; im Übernahmelauf bleibt es R-B1")
    func d2ConsentGrantedInRetryRun() throws {
        // Übernahmelauf: Ablehnung, Play, Ja → Rücksprung (R-B1), nie das Gegenmittel (D12).
        var takeover = Gate()
        let started = takeover.beginTakeover(generation: 1, profile: HeldRig.profile(.seekBack))
        takeover.consentDeniedPath(run: started.started.runID)
        let inTakeover = takeover.playThenGrant()
        #expect(inTakeover.contains(.rewindToStart))
        #expect(!inTakeover.contains(.resyncHeldPosition))
        // Neuansatz der offenen Phase (F7): derselbe Weg liefert das Gegenmittel statt des Rücksprungs.
        var retry = Gate()
        let first = retry.beginTakeover(generation: 1, profile: HeldRig.profile(.seekBack))
        _ = retry.receive(.opening, stamp: HeldRig.stamp(retry))
        _ = retry.receive(.playing, stamp: HeldRig.stamp(retry))
        _ = retry.noteEvidence(GateRig.picture, for: first.started.runID)
        guard case .go(let next, _) = retry.requestRetry(
            cause: .stalled(.stalled), snapshot: .init(), for: first.started.runID
        ) else {
            Issue.record("Neuansatz nicht möglich")
            return
        }
        #expect(!retry.takeoverRun)
        retry.consentDeniedPath(run: next.runID)
        let inRetry = retry.playThenGrant()
        #expect(inRetry == [.setAudioMuted(false), .resyncHeldPosition, .sendPlay])
        #expect(!inRetry.contains(.rewindToStart))
    }

    @Test("D3: Spontanes Roh-Playing nach Selbstanhalten vor der Reife: Gegenmittel vor jedem publish(.playing)")
    func d3SpontaneousPlayingResyncsFirst() {
        var (gate, _) = HeldRig.immature()
        #expect(gate.receive(.paused, stamp: HeldRig.stamp(gate)) == [.freezeWallClock, .captureHeldLocation, .publish(.paused)])
        #expect(gate.selfHalted)
        #expect(gate.receive(.playing, stamp: HeldRig.stamp(gate)) == [.restoreTrackPlan, .resyncHeldPosition, .publish(.playing), .startWallClock])
        #expect(HeldRig.executeResync(&gate).allowed)
    }

    @Test("D3 (K3b): Profil „neu öffnen“ ergibt nur .reopenHeld — kein „spielt“, keine Ersatzuhr")
    func d3ReopenProfileEmitsOnlyReopen() {
        var (gate, _) = HeldRig.immature(.reopen)
        _ = gate.receive(.paused, stamp: HeldRig.stamp(gate))
        #expect(gate.receive(.playing, stamp: HeldRig.stamp(gate)) == [.reopenHeld])
    }

    @Test("D3 (K3a): Selbstanhalten, dann Pausenwunsch, dann spontanes Playing — kein Gegenmittel, pause() wie bisher (B8)")
    func d3SelfHaltThenPauseWishHasNoRemedy() {
        var (gate, _) = HeldRig.immature()
        _ = gate.receive(.paused, stamp: HeldRig.stamp(gate))
        _ = gate.requestPause()
        #expect(gate.receive(.playing, stamp: HeldRig.stamp(gate)) == [.restoreTrackPlan, .captureHeldLocation, .sendPause])
        #expect(gate.heldResyncGrants == 0)
    }

    @Test("D3 (K3): Gereifte Läufe, offene Phase und Übernahmelauf bekommen beim spontanen Playing nichts")
    func d3NoRemedyAfterMaturityOrInPhase() {
        var (gate, run) = HeldRig.immature()
        var flow = HeldRig.Flow()
        HeldRig.mature(&gate, run, &flow)
        _ = gate.receive(.paused, stamp: HeldRig.stamp(gate))
        #expect(gate.receive(.playing, stamp: HeldRig.stamp(gate)).contains(.resyncHeldPosition) == false)
        var takeover = Gate()
        _ = takeover.beginTakeover(generation: 1, profile: HeldRig.profile(.seekBack))
        _ = takeover.receive(.playing, stamp: HeldRig.stamp(takeover))
        _ = takeover.receive(.paused, stamp: HeldRig.stamp(takeover))
        #expect(!takeover.receive(.playing, stamp: HeldRig.stamp(takeover)).contains(.resyncHeldPosition))
    }

    @Test("D3 (K3): Im Neuansatz-Lauf einer offenen Phase (kein Übernahmelauf) gibt das spontane Playing kein Gegenmittel")
    func d3NoRemedyInAnOpenPhaseOfARetryRun() {
        var gate = Gate()
        let first = gate.beginTakeover(generation: 1, profile: HeldRig.profile(.seekBack))
        _ = gate.receive(.playing, stamp: HeldRig.stamp(gate))
        _ = gate.noteEvidence(GateRig.picture, for: first.started.runID)
        guard case .go(let next, _) = gate.requestRetry(cause: .stalled(.stalled), snapshot: .init(), for: first.started.runID) else {
            Issue.record("Neuansatz nicht möglich")
            return
        }
        _ = gate.receive(.playing, stamp: HeldRig.stamp(gate))
        _ = gate.noteEvidence(GateRig.picture, for: next.runID)
        #expect(gate.handoffTicket != nil && !gate.takeoverRun)
        _ = gate.receive(.paused, stamp: HeldRig.stamp(gate))
        #expect(gate.selfHalted)
        let orders = gate.receive(.playing, stamp: HeldRig.stamp(gate))
        #expect(!orders.contains(.resyncHeldPosition) && !orders.contains(.reopenHeld), "offene Phase: \(orders)")
    }

    @Test("D4: Der Ausgleich einer späten Pause (.late) bekommt kein Gegenmittel")
    func d4LateCompensationHasNoRemedy() {
        var (gate, _) = HeldRig.immature()
        _ = gate.requestPause()
        #expect(gate.requestPlay() == [.resyncHeldPosition, .sendPlay]) // der eine Halt
        #expect(gate.receive(.paused, stamp: HeldRig.stamp(gate)) == [.sendPlay]) // späte Antwort: nur der Ausgleich
    }

    @Test("D5: Erneutes pause() unter gesetztem Wunsch friert nur ein, es gibt kein Gegenmittel")
    func d5RepeatedPauseUnderWish() {
        var (gate, _) = HeldRig.immature()
        _ = gate.requestPause()
        #expect(gate.receive(.playing, stamp: HeldRig.stamp(gate)) == [.restoreTrackPlan, .captureHeldLocation, .sendPause])
        #expect(gate.heldResyncGrants == 0 && gate.reopenGrants == 0)
    }

    @Test("D6: Jeder Start setzt Reife, Gegenmittel-Merker und Erlaubnisse zurück")
    func d6EveryStartResets() {
        for reason in Gate.StartReason.allCases {
            var (gate, run) = HeldRig.immature()
            var flow = HeldRig.Flow()
            _ = flow.samples(2, stuck: false, gate: &gate, run: run)
            HeldRig.hold(&gate)
            _ = gate.requestPlay() // Gegenmittel offen: Erlaubnis und Merker gesetzt
            #expect(gate.heldRemedyPending && gate.heldResyncGrants == 1)
            _ = gate.receive(.playing, stamp: HeldRig.stamp(gate))
            HeldRig.mature(&gate, run, &flow) // Reife (der Beweis läuft weiter)
            #expect(gate.runMatured, "Vorbedingung: der Lauf ist gereift")
            _ = gate.startRun(reason, generation: 2, profile: HeldRig.profile(.seekBack))
            #expect(!gate.runMatured && !gate.heldRemedyPending && !gate.stuckPictureRestartConsumed, "\(reason)")
            #expect(gate.heldResyncGrants == 0 && gate.reopenGrants == 0, "\(reason)")
            #expect(gate.pictureProof == HeldStartPictureProof(), "Der Beweis läuft in jedem Lauf: \(reason)")
        }
    }

    @Test("D7: Der Bildbeweis läuft in jedem Lauf: „läuft“ setzt die Reife; „läuft nicht“ ohne Gegenmittel ergibt nichts")
    func d7ProofOutsideTakeover() {
        var (gate, run) = HeldRig.immature()
        var flow = HeldRig.Flow()
        let stuck = flow.samples(6, stuck: true, gate: &gate, run: run)
        #expect(stuck.allSatisfy { !$0.contains(.restartStuckPicture) && !$0.contains(.rewindToStart) })
        #expect(!gate.runMatured, "ein steckendes Bild reift nicht")
        #expect(gate.pictureProof != nil, "der Beweis beginnt von selbst neu")
        _ = flow.samples(5, stuck: false, gate: &gate, run: run)
        #expect(gate.runMatured && gate.pictureProof == nil)
    }

    @Test("D7: Ein einzelnes Bild reift den Lauf nicht — erst der Beweis (Reife = „läuft“, nicht „erstes Bild“)")
    func d7OnePictureDoesNotMature() {
        let (gate, _) = HeldRig.immature()
        #expect(gate.pictureSeenThisRun)
        #expect(!gate.runMatured)
    }

    @Test("D7/B6: Stufe 3 nur nach einem Gegenmittel desselben Laufs und höchstens einmal")
    func d7StageThreeOnlyAfterRemedy() {
        var (gate, run) = HeldRig.immature()
        var flow = HeldRig.Flow()
        HeldRig.hold(&gate)
        _ = gate.requestPlay()
        _ = HeldRig.executeResync(&gate)
        _ = gate.settleSeek(.init(rule: .landed), seekID: gate.seek.id, for: run)
        _ = gate.receive(.playing, stamp: HeldRig.stamp(gate))
        let first = flow.samples(5, stuck: true, gate: &gate, run: run)
        #expect(first.flatMap { $0 }.filter { $0 == .restartStuckPicture }.count == 1, "nach dem Gegenmittel genau einmal")
        let second = flow.samples(8, stuck: true, gate: &gate, run: run)
        #expect(second.flatMap { $0 }.stuckOrders.isEmpty, "ein zweites Mal gibt es nichts (B6)")
        #expect(gate.stuckPictureRestartConsumed)
    }

    @Test("D12: Im Übernahmelauf gilt unverändert R-B1/R-B2: nie Einfrieren, nie Gegenmittel, nie beide Gegenmittel zugleich")
    func d12TakeoverRunKeepsOnlyRBOne() {
        var gate = Gate()
        let started = gate.beginTakeover(generation: 1, profile: HeldRig.profile(.seekBack))
        #expect(started.started.orders.contains(.rewindToStart))
        _ = gate.receive(.playing, stamp: HeldRig.stamp(gate))
        var all: [Gate.Order] = []
        all += gate.requestPause()
        all += gate.receive(.paused, stamp: HeldRig.stamp(gate))
        all += gate.requestPlay()
        all += gate.receive(.playing, stamp: HeldRig.stamp(gate))
        #expect(gate.heldResyncGrants == 0 && gate.reopenGrants == 0, "auch keine Erlaubnis neben dem Rücksprung")
        // Ein zweiter Halt im Übernahmelauf: R-B1 ist verbraucht, und trotzdem gibt es kein Gegenmittel.
        all += gate.requestPause()
        all += gate.receive(.paused, stamp: HeldRig.stamp(gate))
        all += gate.requestPlay()
        #expect(!all.contains(.captureHeldLocation) && !all.contains(.resyncHeldPosition) && !all.contains(.reopenHeld))
        #expect(gate.heldResyncGrants == 0 && gate.reopenGrants == 0)
        #expect(!gate.needsHeldRemedy)
    }

    // MARK: - Schreibstellen D1/D2 gemeinsam

    @Test("K1: Die Hilfsfunktion resumeHeldPlayback setzt rawPaused zurück und überholt den Pausenbefehl — auch beim Neuöffnen")
    func resumeHelperUpdatesTheLedgerForBothRemedies() {
        for resume in HeldRig.Resume.allCases {
            var (gate, _) = HeldRig.immature(resume)
            HeldRig.hold(&gate)
            _ = gate.requestPlay()
            #expect(gate.ledger.openPause == nil || gate.ledger.openPause?.overtaken == true, "\(resume)")
            #expect(!gate.needsHeldRemedy, "\(resume)")
        }
    }
}

private extension PlaybackRunGate {
    /// Eine Ablehnung der Übernahme-Zustimmung bis zum Halt (Bild, Anfrage, Nein, Roh-`Paused`).
    mutating func consentDeniedPath(run: RunID) {
        _ = receive(.opening, stamp: GateRig.stamp(self))
        _ = receive(.playing, stamp: GateRig.stamp(self))
        _ = noteEvidence(GateRig.picture, for: run)
        _ = audioConsent(.denied, ticket: handoffTicketOrIssue, for: run)
        _ = receive(.paused, stamp: GateRig.stamp(self))
    }

    /// Play fragt neu, das Ja setzt fort.
    mutating func playThenGrant() -> [Order] {
        _ = requestPlay()
        guard let run = current, let ticket = handoffTicket else { return [] }
        return audioConsent(.granted, ticket: ticket, for: run)
    }

    var handoffTicketOrIssue: HandoffTicket { handoffTicket ?? HandoffTicket(id: -1) }
}

extension Array where Element == PlaybackRunGate.Order {
    /// Nur die Aufträge der Stufe 3 (die Proben liefern daneben `.rememberConfirmedState`).
    var stuckOrders: [Element] { filter { $0 == .restartStuckPicture || $0 == .rewindToStart } }
}
