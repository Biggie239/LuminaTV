import Testing
@testable import IPTVPlayback

/// B-930 D2-3b: Die späte Antwort auf eine überholte Pause. Ein Rücklauf gilt nur für den Auftrag, zu dem er
/// gehört: Ging nach dem letzten `pause()` ein `play()` raus, ist das nächste Roh-`Paused` die Antwort auf die
/// Pause. Es wird nicht veröffentlicht, `play()` geht genau einmal erneut raus.
///
/// **Wege, auf denen ein Roh-`Paused` eintrifft** (je ein Test):
/// 1. nach Pause (gewöhnliche Antwort) · 2. nach Pause und Play (späte Antwort) · 3. Pause, Play, Pause vor der
/// Antwort · 4. nach Sprung (mit und ohne überholte Pause) · 5. nach Neuansatz · 6. nach Enthüllung (Tonfreigabe
/// abgelehnt) · 7. nach Takeover · 8. nach Aufgabe · 9. Pause beim ersten `Playing` · 10. VLC hält von selbst an.
@Suite("Lauf-Gate – späte Antwort auf eine Pause")
struct PlaybackRunGateLatePauseTests {
    typealias Gate = PlaybackRunGate

    private func paused(_ gate: inout Gate) -> [Gate.Order] {
        gate.receive(.paused, stamp: GateRig.stamp(gate))
    }

    @Test("1: Roh-Paused nach Pause ist die gewöhnliche Antwort und wird veröffentlicht")
    func answerToPauseIsPublished() {
        var (gate, _) = GateRig.confirmedRun()
        #expect(gate.requestPause().plain == [.freezeWallClock, .sendPause])
        #expect(paused(&gate).plain == [.freezeWallClock, .publish(.paused)])
        #expect(gate.pauseStand == .paused)
    }

    @Test("2: Pause, Play, dann die späte Antwort: nicht veröffentlichen, play() genau einmal erneut")
    func lateAnswerSendsPlayAgain() {
        var (gate, run) = GateRig.confirmedRun()
        _ = gate.requestPause()
        #expect(gate.requestPlay().plain == [.sendPlay])
        #expect(paused(&gate).plain == [.sendPlay])
        // Der Beleg läuft weiter: nicht rawPaused, Stillstandsurteil und Uhrprobe erlaubt, `.playing` möglich.
        #expect(gate.pauseStand == .none)
        #expect(gate.permits(.clockSample, for: run))
        #expect(gate.permits(.stallJudgement, for: run))
        #expect(gate.permits(.publishPlaying, for: run))
    }

    @Test("2b: ein weiteres Roh-Paused ist wieder ein Selbstanhalten (#796) — keine Schleife")
    func secondPausedIsSelfHalt() {
        var (gate, run) = GateRig.confirmedRun()
        _ = gate.requestPause()
        _ = gate.requestPlay()
        #expect(paused(&gate).plain == [.sendPlay])
        #expect(paused(&gate).plain == [.freezeWallClock, .publish(.paused)])
        #expect(!gate.requestSeek().mayCallPlay)
        #expect(!gate.permits(.stallJudgement, for: run))
    }

    @Test("3: Pause, Play, Pause vor der Antwort: die Antwort gehört dem neuen Wunsch")
    func pausePlayPauseBeforeAnswer() {
        var (gate, _) = GateRig.confirmedRun()
        _ = gate.requestPause()
        _ = gate.requestPlay()
        #expect(gate.requestPause().plain == [.freezeWallClock, .sendPause])
        #expect(paused(&gate).plain == [.freezeWallClock, .publish(.paused)])
        // Und danach bleibt kein Merker übrig: Ein Play ohne Pause unterwegs macht ein Roh-Paused zum Selbstanhalten.
        _ = gate.requestPlay()
        #expect(paused(&gate).plain == [.freezeWallClock, .publish(.paused)])
    }

    @Test("4a: ein Sprung zwischen Pause und Antwort ändert nichts am Merker")
    func seekDoesNotClearTheMarker() {
        var (gate, _) = GateRig.confirmedRun()
        _ = gate.requestPause()
        _ = gate.requestPlay()
        let answer = gate.requestSeek()
        #expect(answer.allowed)
        #expect(paused(&gate).plain == [.sendPlay])
    }

    @Test("4b: Pause, Sprung, Antwort: gewöhnliche Antwort, der Sprung ruft kein play()")
    func seekWhilePausedAnswerIsOrdinary() {
        var (gate, _) = GateRig.confirmedRun()
        _ = gate.requestPause()
        #expect(!gate.requestSeek().mayCallPlay)
        #expect(paused(&gate).plain == [.freezeWallClock, .publish(.paused)])
    }

    @Test("5: ein Neuansatz setzt den Merker zurück: die Antwort des alten Laufs gilt nicht")
    func restartClearsTheMarker() {
        var (gate, old) = GateRig.confirmedRun()
        _ = gate.requestPause()
        _ = gate.requestPlay()
        #expect(gate.receive(.stopping, stamp: GateRig.stamp(gate)) == [.evaluateRunEnd])
        guard case .go = gate.requestRetry(cause: .runEnded, snapshot: .init(), for: old) else {
            Issue.record("Neuansatz erwartet")
            return
        }
        // Spät eintreffendes Roh-Paused mit dem Stempel des alten Laufs: nichts.
        let oldStamp = Gate.Stamp(epoch: old.epoch, role: .active)
        #expect(gate.receive(.paused, stamp: oldStamp).isEmpty)
        // Im neuen Lauf ohne gesendete Pause ist ein Roh-Paused ein Selbstanhalten.
        _ = gate.receive(.opening, stamp: GateRig.stamp(gate))
        _ = gate.receive(.playing, stamp: GateRig.stamp(gate))
        #expect(paused(&gate).plain == [.freezeWallClock, .publish(.paused)])
    }

    @Test("6: Enthüllung — abgelehnte Tonfreigabe pausiert, die Antwort ist gewöhnlich, ein Play überholt sie")
    func revealDeniedPause() {
        var gate = Gate()
        let started = gate.begin(.takeover, generation: 1)!
        _ = gate.receive(.playing, stamp: GateRig.stamp(gate))
        _ = gate.noteEvidence(GateRig.picture, for: started.runID)
        #expect(gate.audioConsent(.denied, ticket: gate.ticketOrIssue, for: started.runID).plain == [.setAudioMuted(true), .sendPause, .freezeWallClock])
        #expect(paused(&gate).plain == [.freezeWallClock, .publish(.paused)])
        // Ein Play fragt die Sitzung neu (Entscheid 3); eine Pause ist nicht unterwegs, also ist das nächste Paused Selbstanhalten.
        #expect(gate.requestPlay().plain == [.requestAudioConsent(gate.ticketOrIssue)])
        #expect(paused(&gate).plain == [.freezeWallClock, .publish(.paused)])
    }

    @Test("7: Takeover — das alte Pausenzeichen aus der Vorbereitung wird im Öffnen verworfen")
    func takeoverStalePauseIsDropped() {
        var gate = Gate()
        _ = gate.begin(.takeover, generation: 1)
        #expect(paused(&gate).isEmpty)
    }

    @Test("8: nach der Aufgabe ändert eine späte Antwort nichts")
    func afterGiveUpNothing() {
        var (gate, _) = GateRig.confirmedRun()
        _ = gate.requestPause()
        _ = gate.requestPlay()
        _ = gate.giveUp()
        #expect(paused(&gate).isEmpty)
    }

    @Test("9: Pause beim Laden — das Pausenzeichen beim ersten Playing, dann Play, dann die späte Antwort")
    func pauseSentAtFirstPlaying() {
        var gate = Gate()
        _ = gate.begin(.load, generation: 1)
        _ = gate.receive(.opening, stamp: GateRig.stamp(gate))
        #expect(gate.requestPause().plain == [.freezeWallClock, .setAudioMuted(true)])
        let atPlaying = gate.receive(.playing, stamp: GateRig.stamp(gate))
        #expect(atPlaying.contains(.sendPause))
        _ = gate.requestPlay()
        #expect(paused(&gate).plain == [.sendPlay])
    }

    @Test("10: VLC hält ohne gesendete Pause von selbst an (#796): veröffentlicht, nichts gesendet")
    func selfHaltWithoutPause() {
        var (gate, _) = GateRig.confirmedRun()
        #expect(paused(&gate).plain == [.freezeWallClock, .publish(.paused)])
    }

    // MARK: Begrenzung der späten Antwort

    private let growth = Gate.Reading(evidence: .init(displayedPicturesGain: 3), outputGrew: true)

    @Test("K2: Pause, Play, Zuwachs, Paused — der Zuwachs ändert nichts am Buch: genau ein Play, dann .paused")
    func growthDoesNotChangeTheLedger() {
        var (gate, run) = GateRig.confirmedRun()
        _ = gate.requestPause()
        _ = gate.requestPlay()
        _ = gate.noteEvidence(growth, for: run)
        #expect(paused(&gate).plain == [.sendPlay])
        #expect(paused(&gate).plain == [.freezeWallClock, .publish(.paused)])
    }

    @Test("Pause, Play, kein Zuwachs, spätes Paused — genau ein sendPlay wie bisher")
    func lateAnswerWithoutGrowthIsCorrected() {
        var (gate, run) = GateRig.confirmedRun()
        _ = gate.requestPause()
        _ = gate.requestPlay()
        _ = gate.noteEvidence(Gate.Reading(evidence: .init(displayedPicturesGain: 3), outputGrew: false), for: run)
        #expect(paused(&gate).plain == [.sendPlay])
        #expect(paused(&gate).plain == [.freezeWallClock, .publish(.paused)])
    }

    @Test("Entscheid 4: nie bestätigte Pause — das späte Selbstanhalten wird genau einmal überspielt, das zweite veröffentlicht")
    func neverConfirmedPauseIsPlayedOverOnce() {
        var (gate, run) = GateRig.confirmedRun()
        _ = gate.requestPause()
        _ = gate.requestPlay()
        _ = gate.noteEvidence(growth, for: run)
        _ = gate.requestPlay()
        #expect(gate.ledger.openPause?.overtaken == true, "ein weiteres Play ändert nichts")
        #expect(paused(&gate).plain == [.sendPlay])
        #expect(gate.ledger.openPause == nil)
        #expect(paused(&gate).plain == [.freezeWallClock, .publish(.paused)])
    }

    @Test("Zuwachs eines ersetzten Laufs löscht nichts")
    func growthOfAReplacedRunClearsNothing() {
        var (gate, run) = GateRig.confirmedRun()
        _ = gate.requestPause()
        _ = gate.requestPlay()
        let replaced = Gate.RunID(epoch: run.epoch - 1, generation: run.generation)
        #expect(gate.noteEvidence(growth, for: replaced).isEmpty)
        #expect(gate.ledger.openPause?.overtaken == true)
        #expect(paused(&gate).plain == [.sendPlay])
    }
}
