import Testing
import IPTVModels
@testable import IPTVPlayback

private let engineError = PlaybackError.loadFailed("B kaputt")

/// Auch der beim Öffnen gestartete Sender muss dem Zaun gehören.
/// Sonst würde sein Fehler während der ersten Zielauflösung sofort die gemeinsam genutzte Engine
/// abreißen, statt bis zur Entscheidung über das Ziel gehalten zu werden.
@Test func initialAttemptFailureIsHeldDuringFirstZapResolve() {
    var fence = LiveZapAttemptFence()
    fence.bindInitialAttempt(playbackAttemptID: 10)
    #expect(fence.handleLoading() == .publish)
    fence.notePendingRequest(generation: 1)

    #expect(fence.handleEngineFailed(engineError) == .hold)
    #expect(
        fence.handleRequestSettledWithoutLoad()
            == .applyEngineFailure(didPlaySinceLoading: false, error: engineError)
    )
    #expect(fence.handleRequestSettledWithoutLoad() == .ignore)
}

/// Ein erfolgreicher erster Zap ersetzt die Ladegrenze und verwirft den gehaltenen Ausgang des
/// initialen Senders. Die Initialbindung selbst darf die offene Zap-Anfrage nicht abrechnen.
@Test func firstZapLoadSupersedesHeldInitialAttemptFailure() {
    var fence = LiveZapAttemptFence()
    fence.bindInitialAttempt(playbackAttemptID: 10)
    #expect(fence.handleLoading() == .publish)
    fence.notePendingRequest(generation: 1)
    #expect(fence.handleEngineFailed(engineError) == .hold)

    fence.registerLoad(generation: 1, playbackAttemptID: 11)
    #expect(fence.handleLoading() == .publish)
    #expect(
        fence.handlePlaying()
            == .markPlaying(disarmWatchdog: true, endZapSequence: true)
    )
}

/// `load()` sendet `.loading` synchron, der Beobachter liest den gepufferten Zustand aber später.
/// Ein inzwischen registrierter erster Zap darf diese alte Ladegrenze deshalb nicht übernehmen.
@Test func bufferedInitialLoadingDoesNotBindFirstZapLoad() {
    var fence = LiveZapAttemptFence()
    fence.bindInitialAttempt(playbackAttemptID: 10)
    fence.notePendingRequest(generation: 1)
    fence.registerLoad(generation: 1, playbackAttemptID: 11)

    #expect(fence.handleLoading() == .publish)
    #expect(fence.handleEngineFailed(engineError) == .hold)
    #expect(fence.handleLoading() == .publish)
    #expect(
        fence.handlePlaying()
            == .markPlaying(disarmWatchdog: true, endZapSequence: true)
    )
}

/// Der Start-Wachhund folgt demselben Vertrag wie ein Engine-Fehler.
@Test func initialAttemptTimeoutIsHeldDuringFirstZapResolve() {
    var fence = LiveZapAttemptFence()
    fence.bindInitialAttempt(playbackAttemptID: 10)
    #expect(fence.handleLoading() == .publish)
    fence.notePendingRequest(generation: 1)

    #expect(fence.handleStartupTimedOut(attemptID: 10) == .hold)
    #expect(fence.handleRequestSettledWithoutLoad() == .applyStartupTimeout)
    #expect(fence.handleRequestSettledWithoutLoad() == .ignore)
}

/// Selbst bei bereits verbuchter Eingabe darf die Initialbindung deren Zähler nicht verändern.
@Test func bindingInitialAttemptDoesNotSettlePendingZapRequest() {
    var fence = LiveZapAttemptFence()
    fence.notePendingRequest(generation: 1)
    fence.bindInitialAttempt(playbackAttemptID: 10)
    #expect(fence.handleLoading() == .publish)

    #expect(fence.handleEngineFailed(engineError) == .hold)
}

@Test func fenceHoldsBFailureDuringCResolveThenDiscardsOnCSuccess() {
    var fence = LiveZapAttemptFence()
    fence.registerLoad(generation: 1, playbackAttemptID: 10)
    #expect(fence.handleLoading() == .publish)
    fence.notePendingRequest(generation: 2)
    #expect(fence.handleEngineFailed(engineError) == .hold)

    fence.registerLoad(generation: 2, playbackAttemptID: 11)
    #expect(fence.handleLoading() == .publish)
    let playing = fence.handlePlaying()
    #expect(playing == .markPlaying(disarmWatchdog: true, endZapSequence: true))
}

@Test func fenceReleasesFirstBTerminalOnceWhenCResolveFails() {
    var fence = LiveZapAttemptFence()
    fence.registerLoad(generation: 1, playbackAttemptID: 10)
    #expect(fence.handleLoading() == .publish)
    fence.notePendingRequest(generation: 2)
    #expect(fence.handleEngineFailed(engineError) == .hold)

    let released = fence.handleRequestSettledWithoutLoad()
    #expect(released == .applyEngineFailure(didPlaySinceLoading: false, error: engineError))
    #expect(fence.handleEngineFailed(engineError) == .ignore)
}

/// C erreicht den Gruppenrand — Bs gehaltener Fehler muss trotzdem sichtbar werden.
@Test func heldEngineFailureReleasesWhenEdgeSettlesLastRequest() {
    var fence = LiveZapAttemptFence()
    fence.registerLoad(generation: 1, playbackAttemptID: 10)
    _ = fence.handleLoading()
    fence.notePendingRequest(generation: 2)
    #expect(fence.handleEngineFailed(engineError) == .hold)

    #expect(
        fence.handleRequestSettledWithoutLoad()
            == .applyEngineFailure(didPlaySinceLoading: false, error: engineError)
    )
    // Genau einmal: eine zweite Abrechnung gibt nichts erneut frei.
    #expect(fence.handleRequestSettledWithoutLoad() == .ignore)
}

/// Derselbe Weg für den Startup-Wachhund.
@Test func heldStartupTimeoutReleasesWhenEdgeSettlesLastRequest() {
    var fence = LiveZapAttemptFence()
    fence.registerLoad(generation: 1, playbackAttemptID: 10)
    _ = fence.handleLoading()
    fence.notePendingRequest(generation: 2)
    #expect(fence.handleStartupTimedOut(attemptID: 10) == .hold)

    #expect(fence.handleRequestSettledWithoutLoad() == .applyStartupTimeout)
    #expect(fence.handleRequestSettledWithoutLoad() == .ignore)
}

/// Zwei jüngere Anfragen offen: Die erste Abrechnung darf Bs Fehler noch nicht zeigen.
@Test func heldTerminalStaysHeldWhileYoungerWorkRemains() {
    var fence = LiveZapAttemptFence()
    fence.registerLoad(generation: 1, playbackAttemptID: 10)
    _ = fence.handleLoading()
    fence.notePendingRequest(generation: 2)
    fence.notePendingRequest(generation: 3)
    #expect(fence.handleEngineFailed(engineError) == .hold)

    #expect(fence.handleRequestSettledWithoutLoad() == .ignore)
    #expect(
        fence.handleRequestSettledWithoutLoad()
            == .applyEngineFailure(didPlaySinceLoading: false, error: engineError)
    )
}

/// Der gehaltene Ausgang trägt den ursprünglichen Fehler — nicht den Zustand beim Freigeben.
@Test func heldEngineFailureKeepsItsOwnError() {
    var fence = LiveZapAttemptFence()
    fence.registerLoad(generation: 1, playbackAttemptID: 10)
    _ = fence.handleLoading()
    _ = fence.handlePlaying()
    fence.notePendingRequest(generation: 2)
    let specific = PlaybackError.engineUnavailable
    #expect(fence.handleEngineFailed(specific) == .hold)

    #expect(
        fence.handleRequestSettledWithoutLoad()
            == .applyEngineFailure(didPlaySinceLoading: true, error: specific)
    )
}

@Test func fenceQuarantinesLateBStatesAfterCLoading() {
    var fence = LiveZapAttemptFence()
    fence.registerLoad(generation: 1, playbackAttemptID: 10)
    #expect(fence.handleLoading() == .publish)
    fence.notePendingRequest(generation: 2)
    #expect(fence.handlePlaying() == .markPlaying(disarmWatchdog: false, endZapSequence: false))

    fence.registerLoad(generation: 2, playbackAttemptID: 11)
    #expect(fence.handleLoading() == .publish)
    #expect(fence.handleStartupTimedOut(attemptID: 10) == .ignore)
}

@Test func fencePlayingSequenceBThenCRequestThenLateBThenC() {
    var fence = LiveZapAttemptFence()
    fence.registerLoad(generation: 1, playbackAttemptID: 10)
    #expect(fence.handleLoading() == .publish)
    fence.notePendingRequest(generation: 2)
    #expect(fence.handlePlaying() == .markPlaying(disarmWatchdog: false, endZapSequence: false))
    fence.registerLoad(generation: 2, playbackAttemptID: 11)
    #expect(fence.handleLoading() == .publish)
    #expect(fence.handlePlaying() == .markPlaying(disarmWatchdog: true, endZapSequence: true))
}

/// Nur die Zaun-Aktion entscheidet, ob ein `.playing` den gerade armierten Watchdog entwaffnet.
/// Der allgemeine Zustandsbeobachter darf diese Entscheidung nicht noch einmal ableiten.
@Test func markPlayingActionOwnsWatchdogDisarmDecision() {
    #expect(
        LiveZapAttemptFence.Action.markPlaying(
            disarmWatchdog: false,
            endZapSequence: false
        ).disarmsWatchdog == false
    )
    #expect(
        LiveZapAttemptFence.Action.markPlaying(
            disarmWatchdog: true,
            endZapSequence: true
        ).disarmsWatchdog == true
    )
    #expect(LiveZapAttemptFence.Action.publish.disarmsWatchdog == false)
}

@Test func fenceCResolveFailureLetsAlreadyPlayingBEndSequence() {
    var fence = LiveZapAttemptFence()
    fence.registerLoad(generation: 1, playbackAttemptID: 10)
    #expect(fence.handleLoading() == .publish)
    fence.notePendingRequest(generation: 2)
    #expect(fence.handlePlaying() == .markPlaying(disarmWatchdog: false, endZapSequence: false))
    #expect(
        fence.handleRequestSettledWithoutLoad()
            == .markPlaying(disarmWatchdog: true, endZapSequence: true)
    )
}

@Test func fenceMatchingTimeoutEndsBAndOldTimeoutDoesNotEndC() {
    var fence = LiveZapAttemptFence()
    fence.registerLoad(generation: 1, playbackAttemptID: 10)
    #expect(fence.handleLoading() == .publish)
    #expect(fence.handleStartupTimedOut(attemptID: 10) == .applyStartupTimeout)

    fence.reset()
    fence.registerLoad(generation: 1, playbackAttemptID: 10)
    _ = fence.handleLoading()
    fence.registerLoad(generation: 2, playbackAttemptID: 11)
    _ = fence.handleLoading()
    #expect(fence.handleStartupTimedOut(attemptID: 10) == .ignore)
}

@Test func fenceResetClearsZapInheritanceForRetry() {
    var fence = LiveZapAttemptFence()
    fence.registerLoad(generation: 1, playbackAttemptID: 10)
    _ = fence.handleLoading()
    fence.notePendingRequest(generation: 2)
    #expect(fence.hasOpenZapWork)
    fence.reset()
    #expect(!fence.hasOpenZapWork)
    #expect(fence.handleLoading() == .publish)
}

@Test func twoPendingRequestsLeaveOpenWorkAfterOnlyTheYoungerLoad() {
    var fence = LiveZapAttemptFence()
    fence.notePendingRequest()
    fence.notePendingRequest()
    fence.registerLoad(generation: 2, playbackAttemptID: 11)
    _ = fence.handleLoading()
    #expect(fence.hasOpenZapWork)
    #expect(fence.handlePlaying() == .markPlaying(disarmWatchdog: false, endZapSequence: false))
}

@Test func settlingTheSupersededRequestLetsYoungerPlayingEndSequence() {
    var fence = LiveZapAttemptFence()
    fence.notePendingRequest()
    fence.notePendingRequest()
    #expect(fence.handleRequestSettledWithoutLoad() == .ignore)
    fence.registerLoad(generation: 2, playbackAttemptID: 11)
    _ = fence.handleLoading()
    // Der jüngere Versuch startet noch — das zählt als offene Zapp-Arbeit, damit die
    // tvOS-Zappfolge nicht mitten im Laden endet. Sie endet mit dem Bild eine Zeile weiter.
    #expect(fence.hasOpenZapWork)
    #expect(fence.handlePlaying() == .markPlaying(disarmWatchdog: true, endZapSequence: true))
    #expect(!fence.hasOpenZapWork)
}

/// Ein gebundener, noch startender Versuch hält die Zappfolge offen — bis Bild oder Fehler.
@Test func openWorkIncludesBoundAttemptStillStarting() {
    var fence = LiveZapAttemptFence()
    fence.registerLoad(generation: 1, playbackAttemptID: 10)
    _ = fence.handleLoading()
    #expect(fence.hasOpenZapWork)

    var playing = fence
    _ = playing.handlePlaying()
    #expect(!playing.hasOpenZapWork)

    var failed = fence
    _ = failed.handleEngineFailed(engineError)
    #expect(!failed.hasOpenZapWork)
}

/// Erster Zap überhaupt, Ziel nicht auflösbar: kein gebundener Versuch, also keine offene Arbeit —
/// die tvOS-Zappfolge muss danach enden, sonst bleibt die Bedienung dauerhaft ausgeblendet.
@Test func firstZapResolveFailureLeavesNoOpenWork() {
    var fence = LiveZapAttemptFence()
    fence.notePendingRequest(generation: 1)
    #expect(fence.hasOpenZapWork)
    #expect(fence.handleRequestSettledWithoutLoad() == .ignore)
    #expect(!fence.hasOpenZapWork)

    var mode = TVZapControlMode()
    mode.beginSequence()
    mode.endIfNoOpenWork(fence)
    #expect(!mode.isActive)
}

@Test func fenceFailureReportsDidPlaySinceLoading() {
    var fence = LiveZapAttemptFence()
    fence.registerLoad(generation: 1, playbackAttemptID: 10)
    _ = fence.handleLoading()
    _ = fence.handlePlaying()
    #expect(
        fence.handleEngineFailed(engineError)
            == .applyEngineFailure(didPlaySinceLoading: true, error: engineError)
    )
}
