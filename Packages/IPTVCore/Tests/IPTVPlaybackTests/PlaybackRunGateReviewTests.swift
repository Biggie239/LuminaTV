import Foundation
import Testing
import IPTVModels
@testable import IPTVPlayback

/// B-930 D2-3b: Rückläufe gehören zum **Lauf und zum einzelnen Sprung bzw. Neuansatz**.
/// Jeder Test hält eine Fehlerwirkung fest.
@Suite("Lauf-Gate: Bindung an Sprung, Neuansatz und Urteil")
struct PlaybackRunGateReviewTests {
    typealias Gate = PlaybackRunGate
    static let pictureRecovery = SeekStand.RecoveryEvidence(hasVideo: true, displayedPicturesGain: 3, audioGain: 0, clockProven: true)

    // MARK: alte Rückläufe

    @Test("Die Frist von Sprung A verändert Sprung B nicht; Aufträge nur beim Übergang")
    func staleSeekTimerChangesNothing() {
        var (gate, run) = GateRig.confirmedRun()
        let first = gate.requestSeek().seekID!
        let second = gate.requestSeek().seekID!
        #expect(first != second)
        #expect(gate.settleSeek(.init(rule: .timedOut), seekID: first, for: run).isEmpty)
        #expect(gate.seek.stand == .pending)
        #expect(gate.settleSeek(.init(rule: .landed), seekID: second, for: run) == [.rebaseClock(withExpectation: true), .endSeekTask])
        // Ein zweiter Aufruf nach der Landung liefert keine Umsetz- und Abbauaufträge mehr.
        #expect(gate.settleSeek(.init(rule: .landed), seekID: second, for: run).isEmpty)
        #expect(gate.settleSeek(.init(rule: .timedOut), seekID: second, for: run).isEmpty)
    }

    @Test("Ortswiedergewinnung eines ersetzten Sprungs wirkt nicht")
    func staleRecoverChangesNothing() {
        var (gate, run) = GateRig.confirmedRun()
        let first = gate.requestSeek().seekID!
        _ = gate.settleSeek(.init(rule: .timedOut), seekID: first, for: run)
        let second = gate.requestSeek().seekID!
        _ = gate.settleSeek(.init(rule: .timedOut), seekID: second, for: run)
        #expect(gate.recoverLocation(Self.pictureRecovery, seekID: first, for: run).isEmpty)
        #expect(gate.seek.stand == .unconfirmed)
        #expect(gate.recoverLocation(Self.pictureRecovery, seekID: second, for: run) == [.rememberConfirmedState])
        #expect(gate.recoverLocation(Self.pictureRecovery, seekID: second, for: run).isEmpty)
    }

    @Test("Altbefunde eines ersetzten Laufs (Stillstand, Öffnungsfehler, Lauf-Ende) ergeben keinen Neuansatz")
    func staleRetryFindingsAreRefused() {
        var (gate, old) = GateRig.confirmedRun()
        guard case .go(let started, _) = gate.requestRetry(cause: .stalled(.stalled), snapshot: .init(), for: old) else {
            Issue.record("Neuansatz erwartet")
            return
        }
        let used = gate.budget.used
        #expect(gate.requestRetry(cause: .stalled(.stalled), snapshot: .init(), for: old) == .refused)
        #expect(gate.requestRetry(cause: .openFailed, snapshot: .init(), for: old) == .refused)
        #expect(gate.requestRetry(cause: .runEnded, snapshot: .init(), for: old) == .refused)
        #expect(gate.budget.used == used)
        #expect(gate.current == started.runID)
    }

    @Test("Das Ende-Urteil wird nur für seinen eigenen Lauf abgeschlossen")
    func runEndVerdictIsBoundToItsRun() {
        var (gate, run) = GateRig.confirmedRun()
        #expect(gate.receive(.stopping, stamp: GateRig.stamp(gate)) == [.evaluateRunEnd])
        let fresh = gate.begin(.load, generation: 2)!.runID
        #expect(gate.concludeRunEnd(.ended, for: run).isEmpty)
        #expect(gate.concludeRunEnd(.failed, for: run).isEmpty)
        #expect(gate.phase == .opening)
        #expect(gate.current == fresh)
    }

    @Test("Ein spätes Urteil des alten Laufs schließt nicht das offene Urteil des Neuansatzes ab")
    func staleVerdictDoesNotConcludeTheRetry() {
        var (gate, old) = GateRig.confirmedRun()
        _ = gate.receive(.stopping, stamp: GateRig.stamp(gate))
        guard case .go(let retry, _) = gate.requestRetry(cause: .runEnded, snapshot: .init(), for: old) else {
            Issue.record("Neuansatz erwartet")
            return
        }
        _ = gate.receive(.opening, stamp: GateRig.stamp(gate))
        _ = gate.receive(.playing, stamp: GateRig.stamp(gate))
        _ = gate.noteEvidence(GateRig.picture, for: retry.runID)
        #expect(gate.receive(.stopping, stamp: GateRig.stamp(gate)) == [.evaluateRunEnd])
        // Das Urteil des alten Laufs kommt spät an: Es darf den neuen Lauf nicht beenden.
        #expect(gate.concludeRunEnd(.ended, for: old).isEmpty)
        #expect(gate.phase == .confirmed)
        #expect(gate.concludeRunEnd(.ended, for: retry.runID).first == .publish(.ended))
    }

    @Test("Ein abgeschlossenes Urteil wirkt genau einmal")
    func runEndVerdictConcludesOnce() {
        var (gate, run) = GateRig.confirmedRun()
        _ = gate.receive(.stopping, stamp: GateRig.stamp(gate))
        #expect(gate.concludeRunEnd(.ended, for: run).first == .publish(.ended))
        #expect(gate.concludeRunEnd(.ended, for: run).isEmpty)
    }

    // MARK: Takeover

    @Test("Takeover öffnet stumm und gibt Bild und Ton erst mit einem eigenen Bild frei")
    func takeoverReleasesOnlyWithOwnPicture() {
        var gate = Gate()
        let started = gate.begin(.takeover, generation: 1)!
        #expect(started.orders.contains(.openMedia(muted: true)))
        _ = gate.receive(.opening, stamp: GateRig.stamp(gate))
        _ = gate.receive(.playing, stamp: GateRig.stamp(gate))
        // Bestätigt über Ton allein: veröffentlicht, aber weder Bild- noch Tonfreigabe.
        let byAudio = gate.noteEvidence(.init(evidence: .init(audioGain: 4)), for: started.runID)
        #expect(gate.phase == .confirmed)
        #expect(!byAudio.contains(.releasePicture))
        #expect(!byAudio.contains(.setAudioMuted(false)))
        #expect(!gate.permits(.audible, for: started.runID))
        // Das erste eigene Bild gibt beides frei, genau einmal.
        let byPicture = gate.noteEvidence(GateRig.picture, for: started.runID)
        let ticket = gate.ticketOrIssue
        #expect(byPicture == [.releasePicture, .rememberConfirmedState, .requestAudioConsent(ticket)])
        #expect(!byPicture.contains(.setAudioMuted(false)), "Der Ton kommt erst nach der Zustimmung")
        #expect(gate.audioConsent(.granted, ticket: ticket, for: started.runID).first == .setAudioMuted(false))
        let again = gate.noteEvidence(GateRig.picture, for: started.runID)
        #expect(!again.contains(.releasePicture))
        #expect(!again.contains(.setAudioMuted(false)))
        #expect(!again.contains(.requestAudioConsent(ticket)))
    }

    @Test("Takeover scheitert vor dem ersten Bild: B bleibt stumm, der Abbau bleibt möglich")
    func takeoverFailsBeforePictureStaysMuted() {
        var gate = Gate()
        let run = gate.begin(.takeover, generation: 1)!.runID
        _ = gate.receive(.opening, stamp: GateRig.stamp(gate))
        _ = gate.receive(.playing, stamp: GateRig.stamp(gate))
        _ = gate.noteEvidence(.init(evidence: .init(audioGain: 2)), for: run)
        let failed = gate.receive(.error, stamp: GateRig.stamp(gate))
        #expect(!failed.contains(.setAudioMuted(false)))
        // Ein noch eingereihter Takt mit Bild ändert nach dem Fehler nichts mehr.
        #expect(gate.noteEvidence(GateRig.picture, for: run).isEmpty)
        #expect(gate.permits(.teardownResources, for: run))
    }

    // MARK: entwerteter Ortsbeleg

    @Test("Ein alter später Landebeleg zählt nicht, wenn ein jüngerer Sprung offen oder unbestätigt ist")
    func revokedLateLandingNeverEnds() {
        let expected: TimeInterval = 6_000
        let late = RunEndFacts.FollowUp(anchorTime: 5_900, landingProven: true, landingSeekID: 7)
        func decide(_ facts: RunEndFacts) -> RunEndVerdict { PlaybackEndDecision.decideRunEnd(facts, maxRetries: 3) }
        // Ohne jüngeren Sprung: die Ausnahme greift.
        #expect(decide(.init(kind: .onDemand, expectedDuration: expected, retriesWithoutProgress: 1, followUp: late, currentSeekID: 7)) == .ended)
        // Jüngerer, offener Sprung: kein Ende, Neuansatz an seinem Ziel.
        #expect(decide(.init(kind: .onDemand, expectedDuration: expected, retriesWithoutProgress: 1, followUp: late, openSeek: .seconds(600), currentSeekID: 7))
            == .retry(at: .fraction(0.1)))
        // Jüngerer, unbestätigter Sprung: kein Ende.
        #expect(decide(.init(kind: .onDemand, expectedDuration: expected, retriesWithoutProgress: 1, followUp: late, seekUnconfirmed: true, currentSeekID: 7))
            == .retry(at: .startWithoutSeek))
        // Budget erschöpft: Fehler, nie „gesehen".
        #expect(decide(.init(
            kind: .onDemand, expectedDuration: expected, retriesWithoutProgress: 3, followUp: late, seekUnconfirmed: true, currentSeekID: 7
        )) == .failed)
        // Auch eine Zeit nahe dem Ende zählt nicht, solange ein jüngerer Sprung offen ist.
        #expect(decide(.init(kind: .onDemand, expectedDuration: expected, lastCredibleTime: 5_990, openSeek: .seconds(600))) != .ended)
    }

    @Test("Ohne Soll-Laufzeit: ein entwerteter Ort belegt kein Ende im Folgelauf")
    func revokedLocationWithoutExpectedDuration() {
        let follow = RunEndFacts.FollowUp(anchorTime: 100)
        let base = RunEndFacts(kind: .onDemand, lastCredibleTime: 101, retriesWithoutProgress: 1, followUp: follow)
        #expect(PlaybackEndDecision.decideRunEnd(base, maxRetries: 3) == .ended)
        var revoked = base
        revoked.openSeek = .fraction(0.4)
        #expect(PlaybackEndDecision.decideRunEnd(revoked, maxRetries: 3) == .retry(at: .fraction(0.4)))
    }

    // MARK: Roh-Playing ohne Opening

    @Test("Roh-Playing ohne Opening: Lauf bestätigt, späterer belegter Stopp ergibt genau ein Urteil")
    func rawPlayingWithoutOpeningStillJudgesTheEnd() {
        var gate = Gate()
        let run = gate.begin(.load, generation: 1)!.runID
        _ = gate.receive(.playing, stamp: GateRig.stamp(gate))
        _ = gate.noteEvidence(GateRig.picture, for: run)
        #expect(gate.phase == .confirmed)
        #expect(gate.receive(.stopping, stamp: GateRig.stamp(gate)) == [.evaluateRunEnd])
        #expect(gate.receive(.stopped, stamp: GateRig.stamp(gate)).isEmpty)
    }

    @Test("Roh-Playing, spätes Opening: ebenfalls genau ein Urteil")
    func lateOpeningAfterRawPlaying() {
        var gate = Gate()
        let run = gate.begin(.load, generation: 1)!.runID
        _ = gate.receive(.playing, stamp: GateRig.stamp(gate))
        _ = gate.noteEvidence(GateRig.picture, for: run)
        _ = gate.receive(.opening, stamp: GateRig.stamp(gate))
        #expect(gate.receive(.stopping, stamp: GateRig.stamp(gate)) == [.evaluateRunEnd])
    }

    @Test("Früher Stopp ohne Öffnungsbeleg wird weiterhin verworfen")
    func earlyStopIsStillDropped() {
        var gate = Gate()
        _ = gate.begin(.load, generation: 1)
        _ = gate.receive(.playing, stamp: GateRig.stamp(gate))
        #expect(gate.receive(.stopping, stamp: GateRig.stamp(gate)).isEmpty)
        #expect(gate.phase == .startedRaw)
    }

    // MARK: Pause und Wiederherstellung

    @Test("Roh-Paused ohne Wunsch: ein Sprung ruft kein play(), kein Stillstandsurteil")
    func rawPauseWithoutWishBlocksSeekPlay() {
        var (gate, run) = GateRig.confirmedRun()
        _ = gate.receive(.paused, stamp: GateRig.stamp(gate))
        #expect(!gate.requestSeek().mayCallPlay)
        #expect(!gate.permits(.stallJudgement, for: run))
    }

    @Test("Stummwunsch nach dem ersten Roh-Playing: Stummauftrag vor dem Pausenbefehl")
    func lateHoldMuteMutes() {
        var (gate, _) = GateRig.confirmedRun()
        #expect(gate.requestPause(holdMute: true).plain == [.freezeWallClock, .setAudioMuted(true), .sendPause])
    }

    @Test("Stummer Anteilssprung-Neuansatz: Relativsprung, dann Spuren, dann Pause — der Sprung nur einmal")
    func mutedFractionRetryOrdersOnce() {
        var (gate, old) = GateRig.confirmedRun()
        _ = gate.requestPause()
        // Lauf-Ende bei gesetztem Pausenwunsch (ein Stillstandsurteil gibt es mit Wunsch nicht).
        #expect(gate.receive(.stopping, stamp: GateRig.stamp(gate)) == [.evaluateRunEnd])
        guard case .go(let started, let plan) = gate.requestRetry(
            cause: .runEnded, snapshot: .init(confirmedFraction: 0.3), for: old
        ) else {
            Issue.record("Neuansatz erwartet")
            return
        }
        #expect(plan.jump == .fraction(0.3))
        #expect(started.orders.contains(.openMedia(muted: true)))
        _ = gate.receive(.opening, stamp: GateRig.stamp(gate))
        let first = gate.receive(.playing, stamp: GateRig.stamp(gate))
        #expect(first.plain == [.applyRelativeJump(fraction: 0.3, seekID: gate.seek.id), .beginSeekTask, .restoreTrackPlan, .sendPause])
        let second = gate.receive(.playing, stamp: GateRig.stamp(gate))
        #expect(!second.contains { if case .applyRelativeJump = $0 { true } else { false } })
        #expect(second.last == .sendPause)
    }

    // MARK: eine Ansatzregel

    @Test("Ende-Urteil und Stillstand liefern bei denselben Fakten dieselbe Ansatzstelle")
    func bothTriggersShareTheRestartPoint() {
        let facts = RunEndFacts(kind: .onDemand, expectedDuration: 600, lastCredibleTime: 300, lastPosition: 0.2)
        let snapshot = RestartPoint.Snapshot(confirmedSeconds: 300, confirmedFraction: 0.2, expectedDuration: 600)
        #expect(PlaybackEndDecision.decideRunEnd(facts, maxRetries: 3) == .retry(at: .fraction(0.5)))
        #expect(RestartPoint.plan(from: snapshot).jump == .fraction(0.5))
        let open = RunEndFacts(kind: .onDemand, expectedDuration: 600, lastCredibleTime: 300, openSeek: .fraction(0.8))
        #expect(PlaybackEndDecision.decideRunEnd(open, maxRetries: 3) == .retry(at: .fraction(0.8)))
        #expect(RestartPoint.plan(from: .init(confirmedSeconds: 300, openSeek: .init(location: .fraction(0.8)), expectedDuration: 600)).jump
            == .fraction(0.8))
    }
}

/// Ausstehendes Urteil, automatischer Sprung, alter Endbeleg.
@Suite("Lauf-Gate: Urteil, automatischer Sprung, Endbeleg")
struct PlaybackRunGateReviewRound2Tests {
    typealias Gate = PlaybackRunGate

    @Test("Zwischen Lauf-Ende und Urteil: keine Wirkung außer dem Abbau, bis genau ein Abschluss kommt")
    func pendingVerdictFreezesTheRun() {
        var (gate, run) = GateRig.confirmedRun()
        #expect(gate.receive(.stopping, stamp: GateRig.stamp(gate)) == [.evaluateRunEnd])
        #expect(gate.noteEvidence(GateRig.picture, for: run).isEmpty)
        #expect(!gate.requestSeek().allowed)
        #expect(gate.requestPlay().isEmpty)
        #expect(gate.requestPause().isEmpty)
        #expect(gate.requestRetry(cause: .stalled(.stalled), snapshot: .init(), for: run) == .refused)
        for effect in Gate.Effect.allCases {
            #expect(gate.permits(effect, for: run) == (effect == .teardownResources), "\(effect)")
        }
        #expect(gate.concludeRunEnd(.ended, for: run).first == .publish(.ended))
    }

    @Test("Ausstehendes Urteil: Sprungrückläufe ändern den eingefrorenen Stand nicht")
    func pendingVerdictFreezesSeekRecalls() {
        var (gate, run) = GateRig.confirmedRun()
        let open = gate.requestSeek().seekID!
        _ = gate.receive(.stopping, stamp: GateRig.stamp(gate))
        #expect(gate.settleSeek(.init(rule: .landed), seekID: open, for: run).isEmpty)
        #expect(gate.settleSeek(.init(rule: .timedOut), seekID: open, for: run).isEmpty)
        #expect(gate.seek.stand == .pending)
        var (other, otherRun) = GateRig.confirmedRun()
        let lost = other.requestSeek().seekID!
        _ = other.settleSeek(.init(rule: .timedOut), seekID: lost, for: otherRun)
        _ = other.receive(.stopping, stamp: GateRig.stamp(other))
        #expect(other.recoverLocation(PlaybackRunGateReviewTests.pictureRecovery, seekID: lost, for: otherRun).isEmpty)
        #expect(other.seek.stand == .unconfirmed)
    }

    @Test("Takeover-Lauf: das ausstehende Urteil gibt Bild und Ton nicht frei")
    func pendingVerdictBlocksTakeoverRelease() {
        var gate = Gate()
        let run = gate.begin(.takeover, generation: 1)!.runID
        _ = gate.receive(.opening, stamp: GateRig.stamp(gate))
        _ = gate.receive(.playing, stamp: GateRig.stamp(gate))
        _ = gate.noteEvidence(.init(evidence: .init(audioGain: 4)), for: run)
        _ = gate.receive(.stopping, stamp: GateRig.stamp(gate))
        let late = gate.noteEvidence(GateRig.picture, for: run)
        #expect(!late.contains(.releasePicture))
        #expect(!late.contains(.setAudioMuted(false)))
    }

    @Test("Der automatische Sprung eines Neuansatzes ist ein Sprung: eigene ID, Ort erst nach Landung")
    func automaticRetryJumpOwnsASeek() {
        var (gate, old) = GateRig.confirmedRun()
        _ = gate.receive(.stopping, stamp: GateRig.stamp(gate))
        guard case .go(let started, _) = gate.requestRetry(cause: .runEnded, snapshot: .init(confirmedFraction: 0.4), for: old) else {
            Issue.record("Neuansatz erwartet")
            return
        }
        // Reserviert, nicht aktiv: keine Sprungaufgabe vor der Ausführung, und ein Rücklauf für die
        // reservierte ID ändert nichts.
        #expect(!started.orders.contains(.beginSeekTask))
        #expect(gate.seek.stand == .pending)
        let retrySeek = gate.seek.id
        _ = gate.receive(.opening, stamp: GateRig.stamp(gate))
        #expect(gate.settleSeek(.init(rule: .landed), seekID: retrySeek, for: started.runID).isEmpty)
        #expect(gate.seek.stand == .pending)
        let first = gate.receive(.playing, stamp: GateRig.stamp(gate))
        #expect(first.prefix(2) == [.applyRelativeJump(fraction: 0.4, seekID: retrySeek), .beginSeekTask])
        _ = gate.noteEvidence(GateRig.picture, for: started.runID)
        // Bestätigt, aber der Ort gilt erst nach der Landung des automatischen Sprungs.
        #expect(!gate.permits(.rememberConfirmedState, for: started.runID))
        _ = gate.settleSeek(.init(rule: .landed), seekID: retrySeek, for: started.runID)
        #expect(gate.permits(.rememberConfirmedState, for: started.runID))
    }

    @Test("Ein jüngerer Nutzersprung vor dem ersten Playing entwertet den automatischen Sprung")
    func userSeekOverridesAutomaticJump() {
        var (gate, old) = GateRig.confirmedRun()
        _ = gate.receive(.stopping, stamp: GateRig.stamp(gate))
        guard case .go = gate.requestRetry(cause: .runEnded, snapshot: .init(confirmedFraction: 0.4), for: old) else {
            Issue.record("Neuansatz erwartet")
            return
        }
        _ = gate.receive(.opening, stamp: GateRig.stamp(gate))
        _ = gate.requestSeek(target: .fraction(0.8))
        let first = gate.receive(.playing, stamp: GateRig.stamp(gate))
        #expect(!first.contains { if case .applyRelativeJump = $0 { true } else { false } })
    }

    @Test("Sekunden-Neuansatz (eigene Länge): ebenfalls ein eigener offener Sprung")
    func secondsRetryOwnsASeek() {
        var (gate, old) = GateRig.confirmedRun()
        _ = gate.receive(.stopping, stamp: GateRig.stamp(gate))
        guard case .go(let started, let plan) = gate.requestRetry(
            cause: .runEnded, snapshot: .init(confirmedSeconds: 900, ownLength: 6_000), for: old
        ) else {
            Issue.record("Neuansatz erwartet")
            return
        }
        #expect(plan.jump == .seconds(900))
        #expect(started.orders.last == .beginSeekTask)
        #expect(gate.seek.stand == .pending)
    }

    @Test("Ein jüngerer, später gelandeter Sprung entwertet den alten Endbeleg dauerhaft")
    func olderLandingProofStaysRevokedAfterNewerLanding() {
        let late = RunEndFacts.FollowUp(anchorTime: 5_900, landingProven: true, landingSeekID: 3)
        // Sprung 4 ist gelandet (weder offen noch unbestätigt), aber noch kein neuer Ort gemerkt.
        let facts = RunEndFacts(kind: .onDemand, expectedDuration: 6_000, retriesWithoutProgress: 1, followUp: late, currentSeekID: 4)
        #expect(PlaybackEndDecision.decideRunEnd(facts, maxRetries: 3) != .ended)
        var exhausted = facts
        exhausted.retriesWithoutProgress = 3
        #expect(PlaybackEndDecision.decideRunEnd(exhausted, maxRetries: 3) == .failed)
        // Ohne Sprung-ID gilt der Beleg ebenfalls nicht.
        let unbound = RunEndFacts.FollowUp(anchorTime: 5_900, landingProven: true)
        #expect(PlaybackEndDecision.decideRunEnd(
            .init(kind: .onDemand, expectedDuration: 6_000, retriesWithoutProgress: 1, followUp: unbound, currentSeekID: 4), maxRetries: 3
        ) != .ended)
    }

}

/// Landebeleg für Anteilssprung (TS) und Medien ohne Videospur — über echte Melde-Folgen.
@Suite("Sprunglandung: Anteil und Ton")
struct SeekLandingKindsTests {
    private typealias Sample = SeekLandingRule.FractionSample

    private func samples(_ positions: [Double], from start: TimeInterval = 2.5) -> [Sample] {
        positions.enumerated().map { Sample(elapsed: start + Double($0.offset), position: $0.element) }
    }

    @Test("TS: ein unverändert gemeldeter Zielwert landet nie, auch mit Bildzuwachs")
    func unchangedFractionTargetNeverLands() {
        for elapsed in stride(from: 0.0, through: 4.5, by: 0.5) {
            #expect(SeekLandingRule.evaluateFraction(
                target: 0.5, positionAtIssue: 0.1, samples: samples([0.5, 0.5]), displayedPicturesGain: 10, elapsed: elapsed
            ) == .pending)
        }
        #expect(SeekLandingRule.evaluateFraction(
            target: 0.5, positionAtIssue: 0.1, samples: samples([0.5, 0.5]), displayedPicturesGain: 10, elapsed: 5
        ) == .timedOut)
    }

    @Test("TS: zwei vorangehende Proben im Fenster, gelöst vom Zielwert, nicht durch Weiterspielen erklärbar")
    func fractionLandsOnAPlausibleSequence() {
        func verdict(_ positions: [Double], pictures: Int = 3, from issue: Double = 0.1, rate: Double? = nil) -> SeekLandingRule.Verdict {
            SeekLandingRule.evaluateFraction(
                target: 0.5, positionAtIssue: issue, oldRate: rate, samples: samples(positions), displayedPicturesGain: pictures, elapsed: 4
            )
        }
        #expect(verdict([0.503, 0.505]) == .landed)
        #expect(verdict([0.503, 0.505], pictures: 0) == .pending)
        // Eine einzelne Probe reicht nicht, ein wiederholter Wert auch nicht.
        #expect(verdict([0.505]) == .pending)
        #expect(verdict([0.505, 0.505]) == .pending)
        // Weit entfernter Messwert: kein Beleg (0,99 bei Ziel 0,5).
        #expect(verdict([0.98, 0.99]) == .pending)
        // Die alte Position läuft weiter: kein Beleg.
        #expect(verdict([0.11, 0.12]) == .pending)
        // Alter Stand 0,47, Ziel 0,50, Weiterlauf 0,491 → 0,493 ist ohne Geschwindigkeit mehrdeutig …
        #expect(verdict([0.491, 0.493], from: 0.47) == .pending)
        // … und mit der beobachteten Geschwindigkeit einer 60-s-Datei (1/60 je Sekunde) ebenso.
        #expect(verdict([0.491, 0.493], from: 0.47, rate: 1.0 / 60) == .pending)
        // Bei einer 2000-s-Datei kann der alte Stand 0,47 in 2,5 s nicht 0,491 erreichen: Landung.
        #expect(verdict([0.491, 0.493], from: 0.47, rate: 1.0 / 2_000) == .landed)
        // Rückwärtssprung ist nie Weiterspielen.
        #expect(verdict([0.503, 0.505], from: 0.9) == .landed)
        #expect(SeekLandingRule.evaluateFraction(
            target: 0.5, positionAtIssue: 0.47, samples: samples([0.491, 0.493]), displayedPicturesGain: 3, elapsed: 5
        ) == .timedOut)
    }

    @Test("Ohne Videospur: stehende Uhr am Ziel landet nie; zwei fortschreitende Proben mit Ton landen")
    func audioLanding() {
        let frozen = [0.5, 1.0, 1.5, 2.0, 2.5].map { SeekLandingRule.ClockSample(elapsed: $0, clock: 600) }
        #expect(SeekLandingRule.evaluateAudio(target: 600, clockAtIssue: 30, audioGain: 9, samples: frozen, elapsed: 2.5) == .pending)
        #expect(SeekLandingRule.evaluateAudio(target: 600, clockAtIssue: 30, audioGain: 9, samples: frozen, elapsed: 5) == .timedOut)
        // Gemessene Folge: ~2,5 s Zielwert, dann grobe Uhr im Sekundentakt.
        let measured = frozen + [.init(elapsed: 3.5, clock: 601), .init(elapsed: 4.5, clock: 602)]
        #expect(SeekLandingRule.evaluateAudio(target: 600, clockAtIssue: 30, audioGain: 9, samples: measured, elapsed: 4.5) == .landed)
        #expect(SeekLandingRule.evaluateAudio(target: 600, clockAtIssue: 30, audioGain: 0, samples: measured, elapsed: 4.5) == .pending)
        // Zwei Proben am selben Wert gehen nicht voran: kein Beleg.
        let still = [SeekLandingRule.ClockSample(elapsed: 3.5, clock: 601), .init(elapsed: 4.5, clock: 601)]
        #expect(SeekLandingRule.evaluateAudio(target: 600, clockAtIssue: 30, audioGain: 9, samples: still, elapsed: 4.5) == .pending)
        // Eine einzige Probe reicht nicht.
        #expect(SeekLandingRule.evaluateAudio(
            target: 600, clockAtIssue: 30, audioGain: 9, samples: [.init(elapsed: 3.5, clock: 601)], elapsed: 3.5
        ) == .pending)
        // Die alte Wiedergabe läuft weiter: kein Beleg.
        let old = [SeekLandingRule.ClockSample(elapsed: 1, clock: 31), .init(elapsed: 2, clock: 32)]
        #expect(SeekLandingRule.evaluateAudio(target: 600, clockAtIssue: 30, audioGain: 9, samples: old, elapsed: 2) == .pending)
    }
}
