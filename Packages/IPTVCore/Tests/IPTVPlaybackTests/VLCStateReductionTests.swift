import Foundation
import IPTVModels
import Testing
@testable import IPTVPlayback

/// B-930 D1: Die Abbildung Rohzustand → sichtbarer Zustand und Aktionen aus
/// `VLCPlaybackEngine.handleStateChanged` (B-604, B-509, B-810). Zustand und Aktionen werden
/// getrennt festgenagelt.
@Suite("VLC-Zustandsabbildung")
struct VLCStateReductionTests {
    private let message = "Fehlertext"

    private func reduce(
        _ raw: ArchiveSeamlessSwitch.RawState, from current: PlaybackState = .loading,
        playing: Bool = false
    ) -> VLCStateReduction.Reduction {
        VLCStateReduction.reduce(
            current: current, raw: raw, effectivelyPlaying: playing, failureMessage: message
        )
    }

    @Test("`.ended` ist terminal: Kein Rohzustand ändert es, keiner stößt etwas an — auch kein zweites Ende")
    func endedIstTerminal() {
        let alle: [ArchiveSeamlessSwitch.RawState] = [
            .opening, .buffering, .playing, .paused, .stopped, .ended, .error, .tracksChanged, .other
        ]
        for raw in alle {
            let result = reduce(raw, from: .ended, playing: true)
            #expect(result.state == nil, "\(raw) änderte `.ended`")
            #expect(result.actions.isEmpty, "\(raw) stieß nach `.ended` etwas an")
        }
    }

    @Test("Puffern bei laufendem Bild ist Spielen — ohne Puffern-Zwischenzustand, aber ohne Neuansatz-Wiederherstellung")
    func puffernBeiLaufendemBildIstSpielen() {
        let spielt = reduce(.buffering, playing: true)
        #expect(spielt.state == .playing)
        #expect(spielt.actions == [.publishState, .resumeWallClock, .applyVideoGravity, .rememberCredibleTime, .applyPreferredAudio])

        let puffert = reduce(.buffering, from: .playing, playing: false)
        #expect(puffert.state == .buffering)
        #expect(puffert.actions == [.publishState])
    }

    @Test("Spielen setzt Uhr, Bildformat, Position und Sprachwahl fort — und stellt nach einem Neuansatz her")
    func spielenFuehrtAlleAktionenAus() {
        let result = reduce(.playing)
        #expect(result.state == .playing)
        #expect(result.actions == [
            .publishState, .restoreAfterRecovery, .resumeWallClock, .applyVideoGravity,
            .rememberCredibleTime, .applyPreferredAudio
        ])
    }

    @Test("Gleicher sichtbarer Zustand, verschiedene Aktionen: Spielen und Puffern bei Bild")
    func gleicherZustandAndereAktionen() {
        let spielen = reduce(.playing, from: .loading)
        let puffern = reduce(.buffering, from: .loading, playing: true)
        #expect(spielen.state == puffern.state)
        #expect(spielen.actions != puffern.actions)
        #expect(spielen.actions.contains(.restoreAfterRecovery))
        #expect(!puffern.actions.contains(.restoreAfterRecovery))
    }

    /// Vor der Auslagerung fror die Engine die Ersatzuhr ein, BEVOR `.paused` erschien.
    /// Wer den Zustand zuerst veröffentlicht, lässt Beobachter eine noch laufende Uhr sehen.
    @Test("Pause: erst die Ersatzuhr einfrieren, dann `.paused` veröffentlichen, dann die Position merken")
    func pauseFriertEin() {
        let result = reduce(.paused, from: .playing)
        #expect(result.state == .paused)
        #expect(result.actions == [.freezeWallClock, .publishState, .rememberCredibleTime])
        let freeze = try? #require(result.actions.firstIndex(of: .freezeWallClock))
        let publish = try? #require(result.actions.firstIndex(of: .publishState))
        #expect((freeze ?? .max) < (publish ?? 0))
    }

    @Test("Jeder Zustandswechsel wird genau einmal veröffentlicht, jeder Nicht-Wechsel nie")
    func veroeffentlichtGenauEinmalWennEinZustandGilt() {
        let alle: [ArchiveSeamlessSwitch.RawState] = [.opening, .buffering, .playing, .paused, .stopped, .ended, .error, .tracksChanged, .other]
        for raw in alle {
            for playing in [false, true] {
                let result = reduce(raw, from: .loading, playing: playing)
                let count = result.actions.filter { $0 == .publishState }.count
                #expect(count == (result.state == nil ? 0 : 1), "\(raw) playing=\(playing)")
            }
        }
    }

    @Test("Ein Fehler wird `.failed` mit dem übergebenen Text, ohne Aktionen")
    func fehlerWirdFailed() {
        let result = reduce(.error, from: .playing)
        #expect(result.state == .failed(.loadFailed(message)))
        #expect(result.actions == [.publishState])
    }

    @Test("Nachgereichte Spuren ändern den Zustand nicht — sie stoßen nur die Sprachwahl an")
    func nachgereichteSpurenAendernDenZustandNicht() {
        for current in [PlaybackState.loading, .buffering, .playing, .paused] {
            let result = reduce(.tracksChanged, from: current, playing: true)
            #expect(result.state == nil)
            #expect(result.actions == [.applyPreferredAudio])
        }
    }

    @Test("Öffnen, Stopp und Unbekanntes ändern nichts und stoßen nichts an")
    func oeffnenUndStoppAendernNichts() {
        for raw in [ArchiveSeamlessSwitch.RawState.opening, .stopped, .other] {
            let result = reduce(raw, from: .playing, playing: true)
            #expect(result.state == nil)
            #expect(result.actions.isEmpty)
        }
    }

    @Test("Ein Ende führt zur Ende-Prüfung, ohne selbst den Zustand zu setzen")
    func endeVerlangtDieEntscheidung() {
        let result = reduce(.ended, from: .playing, playing: true)
        #expect(result.state == nil)
        #expect(result.actions == [.evaluateEnd])
    }
}
