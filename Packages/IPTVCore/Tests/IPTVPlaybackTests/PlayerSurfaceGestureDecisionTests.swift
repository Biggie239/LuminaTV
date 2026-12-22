import CoreGraphics
import Testing
@testable import IPTVPlayback

@Test func decisiveLeftSwipeZapsToNext() {
    let decision = PlayerSurfaceGestureDecision.decide(
        translation: CGVector(dx: -120, dy: 0),
        velocity: CGVector(dx: -600, dy: 0),
        allowsZap: true
    )
    #expect(decision == .zap(.next))
}

@Test func decisiveRightSwipeZapsToPrevious() {
    let decision = PlayerSurfaceGestureDecision.decide(
        translation: CGVector(dx: 120, dy: 0),
        velocity: CGVector(dx: 600, dy: 0),
        allowsZap: true
    )
    #expect(decision == .zap(.previous))
}

@Test func decisiveDownSwipeDismissesWhenZapAllowed() {
    let decision = PlayerSurfaceGestureDecision.decide(
        translation: CGVector(dx: 0, dy: 160),
        velocity: CGVector(dx: 0, dy: 900),
        allowsZap: true
    )
    #expect(decision == .dismiss)
}

@Test func slowOrShortHorizontalSwipeDoesNothing() {
    #expect(PlayerSurfaceGestureDecision.decide(
        translation: CGVector(dx: -200, dy: 0),
        velocity: CGVector(dx: -50, dy: 0),
        allowsZap: true
    ) == .none)
    #expect(PlayerSurfaceGestureDecision.decide(
        translation: CGVector(dx: -20, dy: 0),
        velocity: CGVector(dx: -2000, dy: 0),
        allowsZap: true
    ) == .none)
}

@Test func exactDiagonalSwipeDoesNothing() {
    let decision = PlayerSurfaceGestureDecision.decide(
        translation: CGVector(dx: 160, dy: 160),
        velocity: CGVector(dx: 900, dy: 900),
        allowsZap: true
    )
    #expect(decision == .none)
}

@Test func nonFiniteSwipeDoesNothing() {
    #expect(PlayerSurfaceGestureDecision.decide(
        translation: CGVector(dx: CGFloat.nan, dy: 0),
        velocity: CGVector(dx: -600, dy: 0),
        allowsZap: true
    ) == .none)
}

@Test func movieOrLiveWithoutGroupStillOnlyDismissesDown() {
    #expect(PlayerSurfaceGestureDecision.decide(
        translation: CGVector(dx: 0, dy: 160),
        velocity: CGVector(dx: 0, dy: 900),
        allowsZap: false
    ) == .dismiss)
    #expect(PlayerSurfaceGestureDecision.decide(
        translation: CGVector(dx: -120, dy: 0),
        velocity: CGVector(dx: -600, dy: 0),
        allowsZap: false
    ) == .none)
}

/// Eine Geste mit leichter Abdrift löst nur die Aktion ihrer Hauptrichtung aus — die
/// Nebenrichtung schließt nicht zusätzlich und zappt nicht stattdessen.
@Test func slightDriftKeepsTheDominantAction() {
    #expect(PlayerSurfaceGestureDecision.decide(
        translation: CGVector(dx: -120, dy: 40),
        velocity: CGVector(dx: -600, dy: 150),
        allowsZap: true
    ) == .zap(.next))
    #expect(PlayerSurfaceGestureDecision.decide(
        translation: CGVector(dx: 40, dy: 160),
        velocity: CGVector(dx: 150, dy: 900),
        allowsZap: true
    ) == .dismiss)
}
