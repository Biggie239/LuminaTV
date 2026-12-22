import Testing
@testable import IPTVPlayback

/// B-930 D2-3b: Die Erwartung „Bild“ aus den abgelesenen Spurlisten. Eine leere Videoliste
/// beweist ohne Abschlussbeleg der Spurerkennung nichts (K5).
@Suite("Bilderwartung aus den Spurlisten")
struct PictureExpectationTests {
    typealias Expectation = PlaybackRunGate.PictureExpectation

    @Test("Nur Ton ohne Abschlussbeleg: unknown — kein Befund aus einem Spurereignis")
    func audioOnlyWithoutProofIsUnknown() {
        #expect(Expectation.derive(audioTracks: 1, videoTracks: 0, discoveryComplete: false) == .unknown)
        #expect(Expectation.derive(audioTracks: 3, videoTracks: 0, discoveryComplete: false) == .unknown)
        #expect(Expectation.derive(audioTracks: 0, videoTracks: 0, discoveryComplete: false) == .unknown)
    }

    @Test("Eine Videospur heißt immer: Bild erwartet")
    func aVideoTrackMeansExpected() {
        #expect(Expectation.derive(audioTracks: 1, videoTracks: 1, discoveryComplete: false) == .expected)
        #expect(Expectation.derive(audioTracks: 0, videoTracks: 2, discoveryComplete: true) == .expected)
    }

    @Test("Erst mit belastbarem Abschlussbeleg und Ton ist „keine Videospur“ ein Befund")
    func absentNeedsProofAndAudio() {
        #expect(Expectation.derive(audioTracks: 1, videoTracks: 0, discoveryComplete: true) == .absent)
        #expect(Expectation.derive(audioTracks: 0, videoTracks: 0, discoveryComplete: true) == .unknown)
    }
}
