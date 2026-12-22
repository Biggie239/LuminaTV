import IPTVModels
import Testing
@testable import IPTVPlayback

@Suite struct LiveStreamStartupFailurePolicyTests {
    @Test(arguments: [PlaybackState.idle, .loading, .buffering, .ended])
    func incompleteStartupStatesShowAnUnreachableStreamError(state: PlaybackState) {
        #expect(LiveStreamStartupFailurePolicy.shouldShowUnreachableStreamError(for: state))
    }

    @Test(arguments: [PlaybackState.playing, .paused, .failed(.engineUnavailable)])
    func playingPausedAndKnownFailureStatesDoNotGetReplaced(state: PlaybackState) {
        #expect(!LiveStreamStartupFailurePolicy.shouldShowUnreachableStreamError(for: state))
    }
}
