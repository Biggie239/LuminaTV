import Foundation
import Testing
@testable import IPTVPlayback

@Suite struct PlaybackControlsAutoHidePolicyTests {
    @Test func schedulesOnlyWhilePlayingAndIdle() {
        #expect(PlaybackControlsAutoHidePolicy.shouldScheduleHide(
            controlsVisible: true, playbackState: .playing, isScrubbing: false
        ) == true)
        #expect(PlaybackControlsAutoHidePolicy.shouldScheduleHide(
            controlsVisible: false, playbackState: .playing, isScrubbing: false
        ) == false)
        #expect(PlaybackControlsAutoHidePolicy.shouldScheduleHide(
            controlsVisible: true, playbackState: .paused, isScrubbing: false
        ) == false)
        #expect(PlaybackControlsAutoHidePolicy.shouldScheduleHide(
            controlsVisible: true, playbackState: .playing, isScrubbing: true
        ) == false)
        #expect(PlaybackControlsAutoHidePolicy.shouldScheduleHide(
            controlsVisible: true, playbackState: .playing, isScrubbing: false, isSheetOpen: true
        ) == false)
    }

    @Test func skipTargetClampsToDuration() {
        #expect(PlaybackControlsAutoHidePolicy.skipTarget(
            position: 5, delta: 10, duration: 12
        ) == 12)
        #expect(PlaybackControlsAutoHidePolicy.skipTarget(
            position: 5, delta: -10, duration: 100
        ) == 0)
        #expect(PlaybackControlsAutoHidePolicy.skipTarget(
            position: 5, delta: 10, duration: nil
        ) == 15)
    }

    @Test func scrubEndIsIdempotent() {
        var scrub = PlaybackScrubState()
        scrub.begin(at: 3)
        scrub.update(to: 7)
        #expect(scrub.end(duration: 20) == 7)
        #expect(scrub.end(duration: 20) == nil)
    }
}
