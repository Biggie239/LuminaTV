import IPTVModels
import Testing
@testable import IPTVPlayback

@Suite struct PlaybackStateResolverTests {
    @Test func initialBufferingRemainsBuffering() {
        let state = PlaybackStateResolver.resolve(.buffering, engineIsPlaying: false)

        #expect(state == .buffering)
    }

    @Test func bufferingWhileEngineIsPlayingResolvesToPlaying() {
        let state = PlaybackStateResolver.resolve(.buffering, engineIsPlaying: true)

        #expect(state == .playing)
    }

    @Test(arguments: [
        PlaybackState.idle,
        .loading,
        .playing,
        .paused,
        .failed(.engineUnavailable)
    ])
    func otherStatesRemainUnchanged(reportedState: PlaybackState) {
        #expect(PlaybackStateResolver.resolve(reportedState, engineIsPlaying: false) == reportedState)
        #expect(PlaybackStateResolver.resolve(reportedState, engineIsPlaying: true) == reportedState)
    }
}
