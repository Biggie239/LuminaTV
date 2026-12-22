import Foundation
import Testing
@testable import IPTVPlayback

/// B-930 D2-4b: **Ein Zustand gehört zu genau einem Halt, und eine Wirkung zählt erst, wenn sie belegt ist.**
/// - P2-2: Solange das Gate hält, schreibt weder Takt noch Beleg Position, Fortschritt oder bestätigte Lage (Start- und Bildbeleg zählen weiter).
/// - P2-3: Jedes Ende eines Halts erhöht `haltEpoch`; was die Engine zu einem Halt aufnimmt, gilt nur für seine Epoche.
@Suite("Lauf-Gate – Lebenslauf eines Halts")
struct PlaybackRunGateHeldLifecycleTests {
    typealias Gate = PlaybackRunGate

    private static let located = Gate.Reading(
        evidence: .init(displayedPicturesGain: 2), location: .seconds(30), outputGrew: true
    )

    // MARK: - P2-2

    @Test("P2-2: Ein Beleg mit Stelle im Halt (VLC läuft schon, das Gate hält noch) schreibt weder bestätigte Lage noch Fortschritt")
    func evidenceDuringTheHoldWritesNoPosition() {
        var (gate, run) = HeldRig.immature()
        _ = gate.receive(.paused, stamp: HeldRig.stamp(gate)) // Selbstanhalten: das Gate hält
        #expect(gate.needsHeldRemedy && gate.holdsPositionWrites)
        let furthest = gate.budget.furthest
        let orders = gate.noteEvidence(Self.located, for: run)
        #expect(!orders.contains(.rememberConfirmedState), "bestätigte Lage im Halt: \(orders)")
        #expect(gate.budget.furthest == furthest, "Fortschritt im Halt")
    }

    @Test("P2-2: Auch der Pausenbefehl ohne Roh-Paused hält: kein Fortschritt zwischen pause() und Antwort")
    func openPauseCommandHoldsPositionWrites() {
        var (gate, run) = HeldRig.immature()
        _ = gate.requestPause()
        #expect(gate.holdsPositionWrites)
        #expect(!gate.noteEvidence(Self.located, for: run).contains(.rememberConfirmedState))
        #expect(gate.budget.furthest == nil)
    }

    @Test("P2-2: Start- und Bildbeleg bleiben im Halt zugelassen; die Stelle des Belegs wird nicht übernommen")
    func startEvidenceStillConfirmsWhileHeld() {
        var gate = Gate()
        let run = gate.begin(.load, generation: 1, profile: HeldRig.profile(.seekBack))!.runID
        _ = gate.receive(.opening, stamp: HeldRig.stamp(gate))
        _ = gate.receive(.playing, stamp: HeldRig.stamp(gate))
        _ = gate.requestPause()
        _ = gate.receive(.paused, stamp: HeldRig.stamp(gate))
        let orders = gate.noteEvidence(Self.located, for: run)
        #expect(gate.phase == .confirmed, "der Startbeleg zählt")
        #expect(gate.pictureSeenThisRun)
        #expect(!orders.contains(.rememberConfirmedState))
        #expect(gate.budget.furthest == nil)
    }

    @Test("P2-2: Nach dem Halt (Play, Sprung gelandet) und nach der Reife schreibt der Beleg wieder")
    func evidenceWritesAgainAfterTheHold() {
        var (gate, run) = HeldRig.immature()
        HeldRig.hold(&gate)
        _ = gate.requestPlay()
        _ = HeldRig.executeResync(&gate)
        _ = gate.receive(.playing, stamp: HeldRig.stamp(gate))
        _ = gate.settleSeek(.init(rule: .landed), seekID: gate.seek.id, for: run)
        #expect(!gate.holdsPositionWrites)
        #expect(gate.noteEvidence(Self.located, for: run).contains(.rememberConfirmedState))
        #expect(gate.budget.furthest == .seconds(30))
    }

    // MARK: - P2-3

    @Test("P2-3: Jedes Ende eines Halts löscht ihn: Play, Ausgleich, spontanes Playing, Start; der nächste Halt bekommt eine neue Nummer")
    func everyHaltEndEndsTheHalt() {
        var (gate, _) = HeldRig.immature()
        var number = gate.haltEpoch
        #expect(!gate.isInEarlyHalt)
        HeldRig.hold(&gate)
        #expect(gate.isInEarlyHalt && gate.haltEpoch == number + 1, "der Halt beginnt mit dem Einfrieren")
        number = gate.haltEpoch
        _ = gate.requestPlay()
        #expect(!gate.isInEarlyHalt, "Play beendet den Halt")
        _ = gate.receive(.paused, stamp: HeldRig.stamp(gate)) // Selbstanhalten: neuer Halt
        #expect(gate.isInEarlyHalt && gate.haltEpoch == number + 1)
        _ = gate.receive(.playing, stamp: HeldRig.stamp(gate))
        number = gate.haltEpoch
        _ = gate.receive(.paused, stamp: HeldRig.stamp(gate))
        #expect(gate.isInEarlyHalt && gate.haltEpoch == number + 1)
        _ = gate.receive(.playing, stamp: HeldRig.stamp(gate)) // spontanes Weiterlaufen
        #expect(!gate.isInEarlyHalt, "spontanes Playing beendet den Halt")
        _ = gate.receive(.paused, stamp: HeldRig.stamp(gate))
        #expect(gate.isInEarlyHalt)
        _ = gate.startRun(.retry, generation: 1, profile: HeldRig.profile(.seekBack))
        #expect(!gate.isInEarlyHalt, "ein Start beendet den Halt")
    }

    @Test("P2-3: Ein erneutes pause() im selben Halt ist kein neuer Halt")
    func repeatedPauseStaysInTheSameHalt() {
        var (gate, _) = HeldRig.immature()
        _ = gate.requestPause()
        let number = gate.haltEpoch
        _ = gate.receive(.playing, stamp: HeldRig.stamp(gate)) // Wunsch: pause() erneut
        #expect(gate.haltEpoch == number)
    }

    @Test("P2-3: Neuansatz mit offener Phase, Selbsthalt, spontanes Weiterlaufen mit Zustimmung, zweiter Halt — zwei Nummern, zwei Stellen")
    func secondHaltInAnOpenPhaseGetsItsOwnNumber() throws {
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
        let firstHalt = gate.receive(.paused, stamp: HeldRig.stamp(gate))
        #expect(firstHalt.contains(.captureHeldLocation))
        let firstNumber = gate.haltEpoch
        // Spontanes Weiterlaufen in der offenen Phase: kein Gegenmittel, kein Verbrauch der Stelle — nur das Gate beendet den Halt.
        #expect(!gate.receive(.playing, stamp: HeldRig.stamp(gate)).contains(.resyncHeldPosition))
        #expect(!gate.isInEarlyHalt)
        let ticket = try #require(gate.handoffTicket, "Die Zustimmung braucht die offene Phase")
        _ = gate.audioConsent(.granted, ticket: ticket, for: next.runID)
        let secondHalt = gate.receive(.paused, stamp: HeldRig.stamp(gate))
        #expect(secondHalt.contains(.captureHeldLocation))
        #expect(gate.haltEpoch == firstNumber + 1, "der zweite Halt gehört einer neuen Nummer")
    }

    // MARK: - Halt unter Pausenwunsch und Laufende

    @Test("Selbsthalt, dann Pausenwunsch, dann spontanes Roh-Playing: Der Halt bleibt derselbe (Nummer, Einfrieren, kein Ende)")
    func pauseWishKeepsTheHaltAcrossASpontaneousPlaying() {
        var (gate, _) = HeldRig.immature()
        let held = gate.receive(.paused, stamp: HeldRig.stamp(gate)) // Selbsthalt
        #expect(held.contains(.captureHeldLocation))
        let number = gate.haltEpoch
        _ = gate.requestPause() // Pausenwunsch unter bestehendem Halt
        #expect(gate.haltEpoch == number && gate.isInEarlyHalt)
        let orders = gate.receive(.playing, stamp: HeldRig.stamp(gate)) // VLC läuft von selbst; der Wunsch gilt weiter
        #expect(orders.contains(.sendPause), "unter dem Wunsch geht pause() erneut raus")
        #expect(gate.haltEpoch == number, "dieselbe Nummer: Abbild und Sprungziel gehören weiter diesem Halt")
        #expect(gate.isInEarlyHalt)
        _ = gate.requestPlay()
        #expect(!gate.isInEarlyHalt, "erst das Fortsetzen beendet ihn")
    }

    @Test("Das gemeinsame Laufende (Fehler, Ende, Aufgabe, eigener Stopp, Abbau) beendet einen Halt")
    func runEndsEndTheHalt() {
        let ends: [(String, (inout Gate) -> Void)] = [
            ("fail", { _ = $0.fail() }), ("end", { _ = $0.end() }), ("giveUp", { _ = $0.giveUp() }),
            ("ownStop", { _ = $0.ownStop() }), ("abandon", { _ = $0.abandon() })
        ]
        for (name, finish) in ends {
            var (gate, _) = HeldRig.immature()
            HeldRig.hold(&gate)
            #expect(gate.isInEarlyHalt, "Vorbedingung \(name)")
            finish(&gate)
            #expect(!gate.isInEarlyHalt, "\(name) lässt den Halt stehen")
        }
    }
}
