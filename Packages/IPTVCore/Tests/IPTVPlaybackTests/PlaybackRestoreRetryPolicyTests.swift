import Testing
@testable import IPTVPlayback

@Suite struct PlaybackRestoreRetryPolicyTests {
    @Test func aRetryAfterPiPRestoreUsesANewEngine() {
        #expect(PlaybackRestoreRetryPolicy.shouldResolveFreshEngine(isRestoring: true))
    }

    @Test func aRegularRetryKeepsItsExistingFlow() {
        #expect(!PlaybackRestoreRetryPolicy.shouldResolveFreshEngine(isRestoring: false))
    }
}
