import Foundation
import IPTVModels
import Testing
@testable import IPTVPlayback

/// B-891 PR 3b: die Engine-Regeln des Anschlusses auf derselben Instanz und des Standbilds als
/// reine Logik — die VLC-Engine führt sie nur aus.
@Suite("Archiv – Anschluss auf derselben Instanz (Engine-Regeln)")
struct ArchiveSeamlessSwitchTests {
    @Test("Vor dem ersten Lebenszeichen des neuen Mediums: Ende und Stopp stammen vom alten")
    func endAndStopBeforeOpeningAreDropped() {
        var window = ArchiveSeamlessSwitch()
        let result1 = window.admit(.ended)
        #expect(result1 == .drop)
        let result2 = window.admit(.stopped)
        #expect(result2 == .drop)
        #expect(window.awaitsOpening)
        let result3 = window.admit(.opening)
        #expect(result3 == .process)
        #expect(!window.awaitsOpening)
        // Danach gehört ein Ende dem neuen Medium.
        let result4 = window.admit(.ended)
        #expect(result4 == .process)
    }

    /// B-930 D1: Die Folge, wie VLC sie nach einem Medienwechsel auf derselben Instanz meldet
    /// (D0b): Das alte Ende und sein Stopp-Nachzügler stehen noch an, dann öffnet das neue Medium.
    @Test("Echte Folge nach dem Medienwechsel: Ende, Stopp-Nachzügler, Öffnen, Puffern, Spielen")
    func echteFolgeNachDemMedienwechsel() {
        var window = ArchiveSeamlessSwitch()
        let folge: [(ArchiveSeamlessSwitch.RawState, ArchiveSeamlessSwitch.Admission)] = [
            (.ended, .drop), (.stopped, .drop),
            // Eine geänderte Spurliste ist kein Lebenszeichen des neuen Mediums.
            (.tracksChanged, .process),
            (.opening, .process), (.buffering, .process), (.playing, .process)
        ]
        for (raw, erwartet) in folge {
            #expect(window.admit(raw) == erwartet, "\(raw)")
        }
        #expect(!window.awaitsOpening)
        // Das Fenster bleibt bis zum ersten Bild offen.
        #expect(window.awaitsPicture)
        // Ein später Stopp gehört jetzt dem neuen Medium.
        #expect(window.admit(.stopped) == .process)
    }

    @Test("Ein Fehler wird nie verworfen, auch vor dem Öffnen nicht", arguments: [
        ArchiveSeamlessSwitch.RawState.error, .other, .tracksChanged
    ])
    func errorIsAlwaysProcessed(_ raw: ArchiveSeamlessSwitch.RawState) {
        var window = ArchiveSeamlessSwitch()
        let result5 = window.admit(raw)
        #expect(result5 == .process)
        #expect(window.awaitsOpening)
    }

    @Test("Jedes Lebenszeichen öffnet", arguments: [
        ArchiveSeamlessSwitch.RawState.opening, .buffering, .playing, .paused
    ])
    func lifeSignsOpen(_ raw: ArchiveSeamlessSwitch.RawState) {
        var window = ArchiveSeamlessSwitch()
        let result6 = window.admit(raw)
        #expect(result6 == .process)
        #expect(!window.awaitsOpening)
    }

    @Test("Bildnachweis nur mit Bildern des aktuellen Mediums, genau einmal")
    func pictureProofNeedsTheCurrentMedium() {
        var window = ArchiveSeamlessSwitch()
        let result7 = window.notePictures(0, isCurrentMedia: true)
        #expect(!result7)
        let result8 = window.notePictures(25, isCurrentMedia: false)
        #expect(!result8)
        #expect(window.awaitsPicture)
        let result9 = window.notePictures(1, isCurrentMedia: true)
        #expect(result9)
        #expect(!window.awaitsPicture)
        #expect(!window.awaitsOpening)
        let result10 = window.notePictures(2, isCurrentMedia: true)
        #expect(!result10)
    }
}

@Suite("Archiv – Standbild vor dem Dateiende")
struct ArchiveFreezeFramePolicyTests {
    private func due(_ fraction: Double?, duration: TimeInterval? = 180, video: Bool = true, playing: Bool = true) -> Int {
        ArchiveFreezeFramePolicy.capturesDue(
            positionFraction: fraction, promisedDuration: duration, hasVideoOutput: video, isPlaying: playing
        )
    }

    @Test("Restlaufzeit aus Position × Zusage: früh nichts, ab 6 s eins, ab 2,5 s zwei")
    func capturesFollowTheRemainingTime() {
        #expect(due(0.5) == 0)
        #expect(due(1 - 7.0 / 180) == 0)
        #expect(due(1 - 5.9 / 180) == 1)
        #expect(due(1 - 3.0 / 180) == 1)
        #expect(due(1 - 2.4 / 180) == 2)
        #expect(due(1 - 1.1 / 180) == 2)
    }

    @Test("Nie ohne Bildausgabe (nichts festzuhalten), nie ohne Wiedergabe")
    func neverWithoutVideoOutputOrPlayback() {
        #expect(due(1 - 2.0 / 180, video: false) == 0)
        #expect(due(1 - 2.0 / 180, playing: false) == 0)
    }

    @Test("Nie dicht am Ende und nie ohne belastbare Werte")
    func neverAtTheEdgeOrWithoutValues() {
        #expect(due(1 - 0.5 / 180) == 0)
        #expect(due(1) == 0)
        #expect(due(nil) == 0)
        #expect(due(0) == 0)
        #expect(due(.nan) == 0)
        #expect(due(1.2) == 0)
        #expect(due(0.99, duration: nil) == 0)
        #expect(due(0.99, duration: 0) == 0)
    }

}

@Suite("Archiv – gehaltene Pause in der Engine")
struct ArchivePauseHoldTests {
    @Test("Ohne Pause-Wunsch nie erneut pausieren")
    func noRepeatWithoutRequest() {
        let hold = ArchivePauseHold()
        #expect(!hold.requiresRepeatedPause(after: .playing))
        #expect(!hold.requiresRepeatedPause(after: .buffering))
    }

    @Test("Gehaltene Pause übersteht ein verspätetes Playing bis zur Freigabe; Puffern löst nie eine Pause aus (V2.3)")
    func heldPauseSurvivesLateStarts() {
        var hold = ArchivePauseHold()
        hold.notePauseRequest()
        #expect(hold.requiresRepeatedPause(after: .playing))
        // Ein `pause()` auf die Pufferkante stoppte den 4.x-Player vor dem ersten `Playing` (M1, Z1).
        #expect(!hold.requiresRepeatedPause(after: .buffering))
        #expect(hold.requiresRepeatedPause(after: .playing))
        #expect(!hold.requiresRepeatedPause(after: .paused))
        #expect(!hold.requiresRepeatedPause(after: .error))
        hold.release()
        #expect(!hold.requiresRepeatedPause(after: .playing))
    }

    @Test("B-899: im Archiv hält jede Pause, außerhalb nur beim Laden und Puffern")
    func holdsPauseOnlyWhereVLCCanLoseIt() {
        for state: PlaybackState in [.idle, .loading, .buffering, .playing, .paused, .ended] {
            #expect(ArchivePauseHold.holdsPause(isArchive: true, state: state))
        }
        #expect(ArchivePauseHold.holdsPause(isArchive: false, state: .loading))
        #expect(ArchivePauseHold.holdsPause(isArchive: false, state: .buffering))
        #expect(!ArchivePauseHold.holdsPause(isArchive: false, state: .playing))
        #expect(!ArchivePauseHold.holdsPause(isArchive: false, state: .paused))
        #expect(!ArchivePauseHold.holdsPause(isArchive: false, state: .ended))
        #expect(!ArchivePauseHold.holdsPause(isArchive: false, state: .idle))
    }
}
