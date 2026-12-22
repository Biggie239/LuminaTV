import Foundation
import Testing
@testable import IPTVPlayback

/// B-930 D2-1 (V2, A2, M1): Wunsch, Stummschaltung und `pause()` getrennt.
@Suite("Pausenplan (Wunsch, Stumm, Befehl)")
struct PauseIntentPlanTests {
    private typealias Raw = ArchiveSeamlessSwitch.RawState
    private static let allRaw: [Raw] = [.opening, .buffering, .playing, .paused, .stopped, .ended, .error, .tracksChanged, .other]

    @Test("Vor dem ersten Playing: kein pause() — Wunsch und Stumm halten, beim ersten Playing genau eines (M1)")
    func pauseBeforeFirstPlaying() {
        var plan = PauseIntentPlan()
        #expect(plan.requestPause() == .pauseOnFirstPlaying)
        #expect(plan.pauseIntent && plan.muteHold && !plan.sawPlayingThisRun)
        // Öffnen und Puffern lösen nie etwas aus.
        #expect(plan.note(.opening) == .never)
        #expect(plan.note(.buffering) == .never)
        #expect(plan.note(.playing) == .pauseNow)
        #expect(plan.sawPlayingThisRun)
        // Genau einmal: ein weiteres Playing oder Puffern nach dem Nachpuffern sendet nichts.
        #expect(plan.note(.playing) == .never)
        #expect(plan.note(.buffering) == .never)
    }

    @Test("Nach dem ersten Playing darf pause() sofort gesendet werden")
    func pauseAfterPlaying() {
        var plan = PauseIntentPlan()
        #expect(plan.note(.playing) == .never)
        #expect(plan.requestPause() == .pauseNow)
        #expect(!plan.muteHold)
        var archive = PauseIntentPlan()
        _ = archive.note(.playing)
        #expect(archive.requestPause(holdMute: true) == .pauseNow)
        #expect(archive.muteHold)
    }

    @Test("Pufferkante und .buffering lösen in keinem Zustand ein pause() aus")
    func bufferingNeverPauses() {
        for intent in [false, true] {
            for saw in [false, true] {
                var plan = PauseIntentPlan()
                if saw { _ = plan.note(.playing) }
                if intent { _ = plan.requestPause() }
                #expect(plan.note(.buffering) == .never, "intent=\(intent) saw=\(saw)")
            }
        }
    }

    @Test("Nach .failed: kein pause(), kein play(), kein automatischer Neuansatz; giveUpAfterStall ruft stop()")
    func afterFailure() {
        var plan = PauseIntentPlan()
        _ = plan.requestPause()
        #expect(plan.note(.error) == .never)
        #expect(plan.hasFailed)
        #expect(plan.requestPause() == .never)
        #expect(plan.resume() == .init(playAllowed: false, unmute: false))
        #expect(plan.startRun(.automatic) == .refused)
        #expect(plan.note(.playing) == .never)
        #expect(!plan.seekMayCallPlay)
        // Ausdrückliches Laden eines neuen Mediums beginnt von vorn.
        #expect(plan.startRun(.load) == .open)
        #expect(!plan.hasFailed && !plan.pauseIntent && !plan.muteHold)

        var stalled = PauseIntentPlan()
        _ = stalled.note(.playing)
        #expect(stalled.giveUpAfterStall() == .stop)
        #expect(stalled.startRun(.automatic) == .refused)
    }

    @Test("Neuansatz bei gesetztem Wunsch: stumm öffnen, beim ersten Playing pausieren — nicht mit :start-paused")
    func retryKeepsIntent() {
        var plan = PauseIntentPlan()
        _ = plan.note(.playing)
        #expect(plan.requestPause() == .pauseNow)
        #expect(plan.startRun(.automatic) == .openMutedPauseOnFirstPlaying)
        #expect(plan.muteHold && !plan.sawPlayingThisRun)
        #expect(plan.note(.playing) == .pauseNow)
        // Ohne Wunsch öffnet der Neuansatz normal und pausiert nie.
        var free = PauseIntentPlan()
        _ = free.note(.playing)
        #expect(free.startRun(.automatic) == .open)
        #expect(free.note(.playing) == .never)
    }

    @Test("Sprung im Pausenzustand ruft kein play() auf; ohne Wunsch bleibt es beim gewohnten Weg")
    func seekWhilePaused() {
        var plan = PauseIntentPlan()
        #expect(plan.seekMayCallPlay)
        _ = plan.note(.playing)
        _ = plan.requestPause()
        #expect(!plan.seekMayCallPlay)
        #expect(plan.resume() == .init(playAllowed: true, unmute: false))
        #expect(plan.seekMayCallPlay)
    }

    @Test("resume hebt Wunsch und Stumm auf, auch wenn die Pause noch ausstand")
    func resumeBeforeFirstPlaying() {
        var plan = PauseIntentPlan()
        _ = plan.requestPause()
        #expect(plan.resume() == .init(playAllowed: true, unmute: true))
        #expect(!plan.pauseIntent && !plan.muteHold)
        // Das erste Playing pausiert nun nicht mehr.
        #expect(plan.note(.playing) == .never)
    }

    @Test("Volles Produkt: Wunsch × Playing gesehen × Fehler × Rohzustand — pause nur bei erstem Playing mit Wunsch")
    func fullProduct() {
        var cells = 0
        for intent in [false, true] {
            for saw in [false, true] {
                for failed in [false, true] {
                    for raw in Self.allRaw {
                        var plan = PauseIntentPlan()
                        if saw { _ = plan.note(.playing) }
                        if intent { _ = plan.requestPause() }
                        if failed { _ = plan.note(.error) }
                        let result = plan.note(raw)
                        let shouldPause = raw == .playing && !saw && intent && !failed
                        #expect(result == (shouldPause ? .pauseNow : .never), "intent=\(intent) saw=\(saw) failed=\(failed) \(raw)")
                        cells += 1
                    }
                }
            }
        }
        #expect(cells == 2 * 2 * 2 * Self.allRaw.count)
    }
}
