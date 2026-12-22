import Foundation
import Testing
@testable import IPTVPlayback

/// B-930 D2-4b (Plan 7): **Die Invarianten B1–B8**, je mit benanntem Test. Jeder Test stellt gezielt den Fall her, an dem sein Mutant rot
/// werden muss, und prüft zusätzlich, dass die Alphabet-Läufe (`HeldAlphabet.sweep`, alle Folgen bis Länge 4 von allen Starts und
/// Profilen) keinen Befund mit seinem Kennzeichen („B1:“ …) melden. Die Wege D1–D12 stehen in `PlaybackRunGateHeldResumeTests`.
@Suite("Lauf-Gate – Invarianten des Gegenmittels (B1–B8)")
struct PlaybackRunGateHeldInvariantTests {
    typealias Gate = PlaybackRunGate

    // MARK: - Invarianten B1–B8

    @Test("B1: .resyncHeldPosition steht unmittelbar vor .sendPlay oder allein nach spontanem Playing; nie im Start, nie mit .rewindToStart")
    func b1ResyncPlacement() {
        let (_, _) = HeldRig.immature()
        var gate = Gate()
        let started = gate.begin(.load, generation: 1, profile: HeldRig.profile(.seekBack))!
        #expect(!started.orders.contains(.resyncHeldPosition) && !started.orders.contains(.reopenHeld))
        var (g, _) = HeldRig.immature()
        HeldRig.hold(&g)
        let play = g.requestPlay()
        #expect(play.firstIndex(of: .resyncHeldPosition).map { play[$0 + 1] } == .sendPlay)
        #expect(!play.contains(.rewindToStart))
        #expect(HeldAlphabet.problems(tag: "B1:").isEmpty)
    }

    @Test("B2: Je echtem Halt höchstens ein Gegenmittel (K1: wiederholtes Play vor Roh-Paused); ohne gesendete Pause keines")
    func b2OneRemedyPerHalt() {
        var (gate, _) = HeldRig.immature()
        _ = gate.requestPause()
        #expect(gate.requestPlay().contains(.resyncHeldPosition))
        #expect(!gate.requestPlay().contains(.resyncHeldPosition), "zweites Play vor dem späten Roh-Paused: derselbe Halt")
        #expect(!gate.requestPlay().contains(.resyncHeldPosition))
        // Ohne an VLC gegangene Pause: Play auf einem laufenden Lauf.
        var (running, _) = HeldRig.immature()
        #expect(running.requestPlay() == [.sendPlay])
        #expect(HeldAlphabet.problems(tag: "B2:").isEmpty)
    }

    @Test("B3: Nach der Reife gibt es in diesem Lauf kein Gegenmittel mehr — Pause und Play mitten im Lauf bleiben nackt")
    func b3NoRemedyAfterMaturity() {
        var (gate, run) = HeldRig.immature()
        var flow = HeldRig.Flow()
        HeldRig.mature(&gate, run, &flow)
        #expect(gate.runMatured)
        #expect(gate.requestPause() == [.freezeWallClock, .sendPause], "auch kein Einfrieren mehr")
        _ = gate.receive(.paused, stamp: HeldRig.stamp(gate))
        #expect(gate.requestPlay() == [.sendPlay])
        #expect(HeldAlphabet.problems(tag: "B3:").isEmpty)
    }

    @Test("B4: Das Gegenmittel gibt selbst nichts frei — die Folge mit Gegenmittel ist die Folge ohne, plus Gegenmittel")
    func b4RemedyReleasesNothing() {
        // Dieselbe Pause und dasselbe Play, einmal vor und einmal nach der Reife: Der Unterschied ist genau das Gegenmittel.
        var (early, _) = HeldRig.immature()
        _ = early.requestPause(holdMute: true)
        _ = early.receive(.paused, stamp: HeldRig.stamp(early))
        let withRemedy = early.requestPlay()
        var (late, run) = HeldRig.immature()
        var flow = HeldRig.Flow()
        HeldRig.mature(&late, run, &flow)
        _ = late.requestPause(holdMute: true)
        _ = late.receive(.paused, stamp: HeldRig.stamp(late))
        let without = late.requestPlay()
        #expect(withRemedy.filter { $0 != .resyncHeldPosition } == without)
        // `.reopenHeld` ersetzt genau das sendPlay.
        var (live, _) = HeldRig.immature(.reopen)
        HeldRig.hold(&live)
        let reopen = live.requestPlay()
        #expect(reopen == [.reopenHeld])
        #expect(HeldAlphabet.problems(tag: "B4:").isEmpty)
    }

    @Test("B5: .reopenHeld nur beim Profil „neu öffnen“, .resyncHeldPosition nur beim Profil „Sprung“")
    func b5ProfileDecidesTheRemedy() {
        var (seek, _) = HeldRig.immature(.seekBack)
        HeldRig.hold(&seek)
        let seekOrders = seek.requestPlay()
        #expect(seekOrders.contains(.resyncHeldPosition) && !seekOrders.contains(.reopenHeld))
        var (reopen, _) = HeldRig.immature(.reopen)
        HeldRig.hold(&reopen)
        let reopenOrders = reopen.requestPlay()
        #expect(reopenOrders.contains(.reopenHeld) && !reopenOrders.contains(.resyncHeldPosition))
        #expect(HeldAlphabet.problems(tag: "B5:").isEmpty)
    }

    @Test("B6: Stufe 3 im Nicht-Übernahmelauf nur nach einem Gegenmittel desselben Laufs, höchstens einmal; sonst kein Auftrag")
    func b6StageThreeBound() {
        var (gate, run) = HeldRig.immature()
        var flow = HeldRig.Flow()
        #expect(flow.samples(6, stuck: true, gate: &gate, run: run).flatMap { $0 }.stuckOrders.isEmpty, "ohne Gegenmittel nichts")
        HeldRig.hold(&gate)
        _ = gate.requestPlay()
        _ = HeldRig.executeResync(&gate)
        _ = gate.settleSeek(.init(rule: .landed), seekID: gate.seek.id, for: run)
        _ = gate.receive(.playing, stamp: HeldRig.stamp(gate))
        let orders = flow.samples(6, stuck: true, gate: &gate, run: run).flatMap { $0 }.stuckOrders
        #expect(orders == [.restartStuckPicture])
        #expect(!gate.heldRemedyPending && gate.stuckPictureRestartConsumed, "Stufe 3 verbraucht den Merker und das Gegenmittel")
        // Ein zweiter Halt vor der Reife im selben Lauf bekommt zwar das Gegenmittel, aber kein zweites Stufe 3 (K7b).
        HeldRig.hold(&gate)
        _ = gate.requestPlay()
        _ = HeldRig.executeResync(&gate)
        #expect(gate.heldRemedyPending)
        #expect(flow.samples(8, stuck: true, gate: &gate, run: run).flatMap { $0 }.stuckOrders.isEmpty)
        #expect(HeldAlphabet.problems(tag: "B6:").isEmpty)
    }

    @Test("B7: Die Stelle kommt nie aus VLC nach dem Anhalten — Einfrieren vor dem Pausenbefehl, nie im Übernahmelauf, nie nach der Reife")
    func b7CaptureBeforeTheCommand() {
        var (gate, _) = HeldRig.immature()
        let pause = gate.requestPause(holdMute: true)
        #expect(pause == [.freezeWallClock, .setAudioMuted(true), .captureHeldLocation, .sendPause])
        // Dieselbe Eigenschaft der reinen Funktion: Ergebnis unabhängig von allem, was nach dem Anhalten gemessen würde.
        let frozen = RestartPoint.Snapshot(confirmedSeconds: 40, ownLength: 600)
        #expect(HeldLocation.resolve(.init(frozen: frozen)) == .seconds(40))
        #expect(HeldAlphabet.problems(tag: "B7:").isEmpty)
    }

    @Test("B8: Unter gesetztem Pausenwunsch gibt es nie ein Gegenmittel")
    func b8NoRemedyUnderWish() {
        var (gate, _) = HeldRig.immature()
        HeldRig.hold(&gate)
        // Wunsch gilt: kein Play, aber Roh-Playing, Selbstanhalten, Zustimmung dürfen nichts auslösen.
        let orders = gate.receive(.playing, stamp: HeldRig.stamp(gate))
        #expect(!orders.contains(.resyncHeldPosition) && !orders.contains(.reopenHeld))
        #expect(gate.heldResyncGrants == 0)
        #expect(HeldAlphabet.problems(tag: "B8:").isEmpty)
    }
}
