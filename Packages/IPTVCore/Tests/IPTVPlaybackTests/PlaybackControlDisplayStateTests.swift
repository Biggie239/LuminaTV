import IPTVModels
import Testing
@testable import IPTVPlayback

@Suite struct PlaybackControlDisplayStateTests {
    @Test(arguments: [PlaybackState.loading, .buffering])
    func workingStatesShowTheLoadingIndicator(state: PlaybackState) {
        #expect(PlaybackControlDisplayState(state) == .loading)
    }

    @Test func playingStateStaysPlaying() {
        #expect(PlaybackControlDisplayState(.playing) == .playing)
    }

    /// `idle` MUSS beim Play-Weg bleiben: Nach dem Ende eines Titels ist das der einzige Weg,
    /// noch einmal zu starten. Eine Ladeanzeige würde den Player dort tot aussehen lassen.
    @Test(arguments: [PlaybackState.paused, .idle, .failed(.engineUnavailable), .ended])
    func restingStatesKeepThePlayAffordance(state: PlaybackState) {
        #expect(PlaybackControlDisplayState(state) == .stopped)
    }
}
