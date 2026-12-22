import IPTVModels
import Testing
@testable import IPTVPlayback

@Suite struct PlaybackRestoreEndPolicyTests {
    @Test func aRestoredEndedEngineIsHandledOnceByTheNewScreen() {
        #expect(PlaybackRestoreEndPolicy.shouldHandleEndedState(isRestoring: true, state: .ended))
    }

    @Test(arguments: [PlaybackState.idle, .loading, .playing, .paused, .buffering, .failed(.engineUnavailable)])
    func aRestoredNonterminalEngineWaitsForItsNormalStateEvent(state: PlaybackState) {
        #expect(!PlaybackRestoreEndPolicy.shouldHandleEndedState(isRestoring: true, state: state))
    }

    @Test func aFreshEngineDoesNotPretendToBeACompletedRestore() {
        #expect(!PlaybackRestoreEndPolicy.shouldHandleEndedState(isRestoring: false, state: .ended))
    }
}
