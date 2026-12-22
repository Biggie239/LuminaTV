import Testing
@testable import IPTVPlayback

@Suite struct PlaybackEndedGateTests {
    @Test func unknownDurationTrustsTheEngine() {
        #expect(PlaybackEndedGate.acceptsEnded(position: 120, duration: nil))
        #expect(PlaybackEndedGate.acceptsEnded(position: 120, duration: 0))
    }

    @Test func unknownOrZeroPositionTrustsTheEngine() {
        #expect(PlaybackEndedGate.acceptsEnded(position: nil, duration: 1_000))
        #expect(PlaybackEndedGate.acceptsEnded(position: 0, duration: 1_000))
    }

    @Test func midTitleWithKnownDurationIsRejected() {
        #expect(!PlaybackEndedGate.acceptsEnded(position: 400, duration: 1_000))
        #expect(!PlaybackEndedGate.acceptsEnded(position: 949, duration: 1_000))
    }

    @Test func nearEndWithKnownDurationIsAccepted() {
        #expect(PlaybackEndedGate.acceptsEnded(position: 950, duration: 1_000))
        #expect(PlaybackEndedGate.acceptsEnded(position: 1_000, duration: 1_000))
    }

    @Test func playbackTimeHelperMatchesScalars() {
        let mid = PlaybackTime.sanitized(position: 100, duration: 1_000)
        let end = PlaybackTime.sanitized(position: 980, duration: 1_000)
        #expect(!PlaybackEndedGate.acceptsEnded(mid))
        #expect(PlaybackEndedGate.acceptsEnded(end))
    }
}
