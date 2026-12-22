import Testing
@testable import IPTVPlayback

@Test func zapModeSuppressesAutoRevealWhileHidden() {
    var mode = TVZapControlMode()
    mode.beginSequence()
    #expect(!mode.shouldAutoRevealControls(isLoadingDisplay: true, controlsAlreadyVisible: false))
}

@Test func zapModeKeepsAlreadyVisibleControlsOnLoading() {
    var mode = TVZapControlMode()
    mode.beginSequence()
    #expect(mode.shouldAutoRevealControls(isLoadingDisplay: true, controlsAlreadyVisible: true))
}

@Test func initialLoadWithoutZapModeStillAutoReveals() {
    let mode = TVZapControlMode()
    #expect(mode.shouldAutoRevealControls(isLoadingDisplay: true, controlsAlreadyVisible: false))
}

@Test func spontaneousBufferingWithoutZapModeAutoReveals() {
    let mode = TVZapControlMode()
    #expect(mode.shouldAutoRevealControls(isLoadingDisplay: true, controlsAlreadyVisible: false))
}

@Test func playingOfLatestGenerationEndsZapMode() {
    var mode = TVZapControlMode()
    mode.beginSequence()
    mode.apply(action: .markPlaying(disarmWatchdog: true, endZapSequence: true))
    #expect(!mode.isActive)
    #expect(mode.shouldAutoRevealControls(isLoadingDisplay: true, controlsAlreadyVisible: false))
}

@Test func predecessorPlayingDoesNotEndZapMode() {
    var mode = TVZapControlMode()
    mode.beginSequence()
    mode.apply(action: .markPlaying(disarmWatchdog: false, endZapSequence: false))
    #expect(mode.isActive)
}

@Test func edgeWithoutOpenWorkEndsZapMode() {
    var mode = TVZapControlMode()
    var fence = LiveZapAttemptFence()
    mode.beginSequence()
    mode.endIfNoOpenWork(fence)
    #expect(!mode.isActive)

    mode.beginSequence()
    fence.notePendingRequest(generation: 1)
    mode.endIfNoOpenWork(fence)
    #expect(mode.isActive)
}

@Test func userRevealAndResetClearZapMode() {
    var mode = TVZapControlMode()
    mode.beginSequence()
    mode.revealByUser()
    #expect(!mode.isActive)
    mode.beginSequence()
    mode.reset()
    #expect(!mode.isActive)
}
