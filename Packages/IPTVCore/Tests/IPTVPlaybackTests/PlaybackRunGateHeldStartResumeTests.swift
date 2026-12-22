import Foundation
import Testing
@testable import IPTVPlayback

/// B-930 D2-4 (R-B1, P-Release, K2): Fortsetzen eines vor dem Bildbeweis angehaltenen B und die Bildfreigabe für Medienwechsel
/// und Übernahme (Weg 23). Prüfstand: `TakeoverRig` in `PlaybackRunGateHeldStartTests.swift`.
@Suite("Lauf-Gate: Fortsetzen nach Halt (R-B1) und Bildfreigabe (Weg 23)")
struct PlaybackRunGateHeldStartResumeTests {
    typealias Gate = PlaybackRunGate

    // MARK: - R-B1: Fortsetzen eines vor dem Bildbeweis angehaltenen B

    @Test("R-B1: Play nach einer Pause am ersten Bild setzt den Rücksprung vor das sendPlay")
    func playAfterHoldRewindsFirst() {
        var rig = TakeoverRig()
        rig.confirmedAndGranted()
        _ = rig.gate.requestPause()
        rig.raw(.paused)
        let orders = rig.gate.requestPlay()
        #expect(orders.contains(.rewindToStart) && orders.last == .sendPlay)
        #expect(orders.firstIndex(of: .rewindToStart)! + 1 == orders.firstIndex(of: .sendPlay)!)
        #expect(rig.gate.rewindConsumed)
    }

    @Test("R-B1: Pause zwischen Start-Rücksprung und erstem Roh-Playing hält VLC nicht — Play setzt keinen zweiten Rücksprung")
    func playBeforeAnyHoldDoesNotRewind() {
        var rig = TakeoverRig()
        rig.raw(.opening)
        _ = rig.gate.requestPause()
        let orders = rig.gate.requestPlay()
        #expect(!orders.contains(.rewindToStart))
    }

    @Test("K2: Ablehnung, Play, Ja — der Rücksprung steht vor der freigegebenen Fortsetzung, ohne selbst freizugeben")
    func consentYesAfterDenialRewindsBeforeThePlay() throws {
        var rig = TakeoverRig()
        rig.raw(.opening)
        rig.raw(.playing)
        rig.sample()
        let ticket = rig.gate.ticketOrIssue
        _ = rig.gate.audioConsent(.denied, ticket: ticket, for: rig.run)
        rig.raw(.paused)
        let asked = rig.gate.requestPlay()
        #expect(asked == [.requestAudioConsent(ticket)])
        let granted = rig.gate.audioConsent(.granted, ticket: ticket, for: rig.run)
        let rewind = try #require(granted.firstIndex(of: .rewindToStart))
        let play = try #require(granted.firstIndex(of: .sendPlay))
        #expect(rewind + 1 == play, "unmittelbar vor dem sendPlay")
        // Freigabe stammt aus den Gate-Aufträgen, nicht vom Rücksprung: erst Ton, dann Rücksprung und Play, dann „spielt“.
        #expect(granted.firstIndex(of: .setAudioMuted(false))! < rewind)
        #expect(granted.contains(.publish(.playing)) == false || granted.firstIndex(of: .publish(.playing))! > play)
    }

    @Test("K2: Der Ausgleich einer verspäteten Pause löst keinen Rücksprung aus")
    func latePauseCompensationDoesNotRewind() {
        var rig = TakeoverRig()
        rig.confirmedAndGranted()
        _ = rig.gate.requestPause()          // pause() unterwegs
        let resume = rig.gate.requestPlay()   // überholt die Pause
        #expect(resume.contains(.rewindToStart), "das Play selbst setzt VLC fort (R-B1) — einmal")
        let late = rig.raw(.paused)           // die späte Antwort auf die überholte Pause
        #expect(late.plain == [.sendPlay], "genau ein Ausgleich, kein zweiter Rücksprung")
    }

    @Test("K2: Gemeinsamer Verbrauchsmerker — R-B2 verbraucht, danach setzt R-B1 keinen weiteren; und umgekehrt")
    func sharedConsumption() {
        // R-B2 zuerst
        var first = TakeoverRig()
        first.confirmedAndGranted()
        #expect(first.samples(4, stuck: true).contains(.rewindToStart))
        _ = first.gate.requestPause()
        first.raw(.paused)
        #expect(!first.gate.requestPlay().contains(.rewindToStart), "R-B1 nach R-B2")
        // R-B1 zuerst, danach schlägt R-B2 auf den Fehlerweg
        var second = TakeoverRig()
        second.confirmedAndGranted()
        _ = second.gate.requestPause()
        second.raw(.paused)
        #expect(second.gate.requestPlay().contains(.rewindToStart))
        second.raw(.playing)
        let later = second.samples(8, stuck: true)
        #expect(!later.contains(.rewindToStart))
        #expect(later.contains(.restartStuckPicture), "nach dem Rücksprung steht das Bild noch: vorhandener Fehlerweg")
    }

    @Test("R-B1 gilt nur vor dem Bildbeweis, im Übernahmelauf und solange der Beweis läuft")
    func rewindOnResumeNeedsTheProof() {
        // Nach „läuft“ ist der Beweis erledigt: Pause und Play später bleiben ohne Rücksprung.
        var done = TakeoverRig()
        done.confirmedAndGranted()
        _ = done.samples(4)
        #expect(done.gate.pictureProof == nil)
        _ = done.gate.requestPause()
        done.raw(.paused)
        #expect(done.gate.requestPlay().plain == [.sendPlay])
        // Kein Übernahmelauf: ein bestätigter Ladelauf.
        var (load, _) = GateRig.confirmedRun()
        _ = load.requestPause()
        _ = load.receive(.paused, stamp: GateRig.stamp(load))
        #expect(load.requestPlay().plain == [.sendPlay])
        // Nutzersprung beendet den Beweis, danach kein R-B1.
        var seeked = TakeoverRig()
        seeked.confirmedAndGranted()
        _ = seeked.gate.requestSeek()
        _ = seeked.gate.requestPause()
        seeked.raw(.paused)
        #expect(seeked.gate.requestPlay().plain == [.sendPlay])
    }

    @Test("Lange Folge: Ablehnung → Play → Ja → Rücksprung → weitere schlechte Proben → genau ein Rücksprung, dann der Fehlerweg")
    func longSequenceAfterDenial() {
        var rig = TakeoverRig()
        rig.raw(.opening)
        rig.raw(.playing)
        rig.sample()
        let ticket = rig.gate.ticketOrIssue
        var all: [Gate.Order] = []
        all += rig.gate.audioConsent(.denied, ticket: ticket, for: rig.run)
        rig.raw(.paused)
        all += rig.gate.requestPlay()
        all += rig.gate.audioConsent(.granted, ticket: ticket, for: rig.run)
        rig.raw(.playing)
        all += rig.samples(10, stuck: true)
        #expect(all.filter { $0 == .rewindToStart }.count == 1)
        #expect(all.filter { $0 == .restartStuckPicture }.count == 1)
    }

    // MARK: - P-Release: eigenes Bild für Medienwechsel und Übernahme (Weg 23)

    @Test("Weg 23: Beim Medienwechsel bestätigt der Ton den Lauf, die Bildfreigabe wartet auf das eigene Bild")
    func mediaChangeReleasesOnlyWithItsOwnPicture() {
        var gate = Gate()
        let run = gate.begin(.mediaChange, generation: 1, profile: .init(isLive: true))!.runID
        _ = gate.receive(.playing, stamp: GateRig.stamp(gate))
        let byAudio = gate.noteEvidence(.init(evidence: .init(audioGain: 3), outputGrew: true), for: run)
        #expect(gate.phase == .confirmed)
        #expect(byAudio.contains(.publish(.playing)))
        #expect(!byAudio.contains(.releasePicture), "kein Bild, keine Freigabe")
        #expect(gate.awaitsPictureRelease && !gate.ownPictureShown)
        let byPicture = gate.noteEvidence(.init(evidence: .init(displayedPicturesGain: 1, audioGain: 6), outputGrew: true), for: run)
        #expect(byPicture.filter { $0 == .releasePicture }.count == 1)
        #expect(!gate.awaitsPictureRelease && gate.ownPictureShown)
        let again = gate.noteEvidence(.init(evidence: .init(displayedPicturesGain: 2, audioGain: 9), outputGrew: true), for: run)
        #expect(!again.contains(.releasePicture), "genau einmal je Lauf")
    }

    @Test("Weg 23: Ein Ladelauf gibt wie bisher mit der Bestätigung frei; die Anforderung gilt nur für Medienwechsel und Übernahme")
    func loadRunReleasesWithConfirmation() {
        var gate = Gate()
        let run = gate.begin(.load, generation: 1)!.runID
        _ = gate.receive(.playing, stamp: GateRig.stamp(gate))
        let orders = gate.noteEvidence(.init(evidence: .init(audioGain: 3), outputGrew: true), for: run)
        #expect(orders.contains(.releasePicture))
        #expect(!gate.awaitsPictureRelease)
    }

    @Test("Weg 23: Die Übernahme gibt erst mit eigenem Bild frei; das Vorladen zählt nicht (Zählerbasis)")
    func takeoverReleasesOnlyWithItsOwnPicture() {
        var rig = TakeoverRig()
        rig.raw(.opening)
        rig.raw(.playing)
        let byAudio = rig.gate.noteEvidence(.init(evidence: .init(audioGain: 3), outputGrew: true), for: rig.run)
        #expect(!byAudio.contains(.releasePicture) && rig.gate.awaitsPictureRelease)
        #expect(rig.sample().contains(.releasePicture))
    }

    @Test("Weg 23: Der Neuansatz behält die Anforderung, solange nicht freigegeben wurde")
    func retryKeepsTheRequirementUntilReleased() {
        var gate = Gate()
        let run = gate.begin(.mediaChange, generation: 1, profile: .init(isLive: true))!.runID
        _ = gate.receive(.playing, stamp: GateRig.stamp(gate))
        _ = gate.noteEvidence(.init(evidence: .init(audioGain: 3), outputGrew: true), for: run)
        guard case .go = gate.requestRetry(cause: .stalled(.stalled), snapshot: .init(), for: run) else {
            Issue.record("Neuansatz nicht möglich")
            return
        }
        #expect(gate.awaitsPictureRelease, "noch nicht freigegeben: die Anforderung bleibt")
    }

    @Test("K3: Eine Probe vor dem Roh-Paused, -Stopping oder -Error trägt keinen Zeitstempel und liefert nie ein Urteil")
    func samplesAtTerminalLikeEventsNeverJudge() {
        var rig = TakeoverRig()
        rig.raw(.opening)
        rig.raw(.playing)
        _ = rig.samples(4, stuck: true)
        // Das fünfte Fenster-Ende läge hier — als Probe am Rohereignis ohne Zeitstempel (so reicht die Engine sie ein).
        let untimed = rig.sample(stuck: true, timed: false)
        #expect(!untimed.contains(.rewindToStart))
        // Gegenprobe: Dieselbe fünfte Probe mit Zeitstempel wäre das Urteil gewesen.
        var control = TakeoverRig()
        control.raw(.opening)
        control.raw(.playing)
        _ = control.samples(4, stuck: true)
        #expect(control.sample(stuck: true).contains(.rewindToStart))
    }
}
