import CoreGraphics
import Testing
@testable import IPTVPlayback

// B-505: Ein entschlossener Wisch nach unten schließt den Player —
// deutliche Strecke UND Schwung, klar senkrecht. Alles andere tut nichts.

@Test func decisiveDownwardSwipeDismisses() {
    #expect(SwipeDismissDecision.shouldDismiss(
        translation: CGVector(dx: 0, dy: 160),
        velocity: CGVector(dx: 0, dy: 900)
    ))
}

// Zögerliches Ziehen: Strecke reicht, aber ohne Schwung — kein Schließen.
@Test func slowLongDragDoesNotDismiss() {
    #expect(!SwipeDismissDecision.shouldDismiss(
        translation: CGVector(dx: 0, dy: 300),
        velocity: CGVector(dx: 0, dy: 80)
    ))
}

// Kurzer Ruck: Schwung reicht, aber die Strecke nicht — kein Schließen.
@Test func shortFlickWithoutDistanceDoesNotDismiss() {
    #expect(!SwipeDismissDecision.shouldDismiss(
        translation: CGVector(dx: 0, dy: 30),
        velocity: CGVector(dx: 0, dy: 2000)
    ))
}

// Wisch nach oben zählt nie — auch nicht mit großer Strecke und Schwung.
@Test func upwardSwipeNeverDismisses() {
    #expect(!SwipeDismissDecision.shouldDismiss(
        translation: CGVector(dx: 0, dy: -160),
        velocity: CGVector(dx: 0, dy: -900)
    ))
}

// Schräger Wisch: horizontaler Anteil dominiert — kein Schließen (45°-Kegel).
@Test func diagonalSwipeOutsideConeDoesNotDismiss() {
    #expect(!SwipeDismissDecision.shouldDismiss(
        translation: CGVector(dx: 200, dy: 160),
        velocity: CGVector(dx: 1100, dy: 900)
    ))
}

// Leicht schräg, aber vertikal dominant: bleibt im Kegel — Schließen.
@Test func mostlyVerticalSwipeInsideConeDismisses() {
    #expect(SwipeDismissDecision.shouldDismiss(
        translation: CGVector(dx: 60, dy: 160),
        velocity: CGVector(dx: 200, dy: 900)
    ))
}

// Grenzwerte: exakt auf den Schwellen gilt der Wisch als entschlossen.
@Test func thresholdBoundaryValuesDismiss() {
    #expect(SwipeDismissDecision.shouldDismiss(
        translation: CGVector(dx: 0, dy: SwipeDismissDecision.minimumDistance),
        velocity: CGVector(dx: 0, dy: SwipeDismissDecision.minimumVelocity)
    ))
    #expect(!SwipeDismissDecision.shouldDismiss(
        translation: CGVector(dx: 0, dy: SwipeDismissDecision.minimumDistance - 1),
        velocity: CGVector(dx: 0, dy: SwipeDismissDecision.minimumVelocity)
    ))
    #expect(!SwipeDismissDecision.shouldDismiss(
        translation: CGVector(dx: 0, dy: SwipeDismissDecision.minimumDistance),
        velocity: CGVector(dx: 0, dy: SwipeDismissDecision.minimumVelocity - 1)
    ))
}

// Abwehr kaputter Gestenwerte: NaN/unendlich darf nie schließen.
@Test func nonFiniteValuesNeverDismiss() {
    #expect(!SwipeDismissDecision.shouldDismiss(
        translation: CGVector(dx: 0, dy: CGFloat.nan),
        velocity: CGVector(dx: 0, dy: 900)
    ))
    #expect(!SwipeDismissDecision.shouldDismiss(
        translation: CGVector(dx: 0, dy: 160),
        velocity: CGVector(dx: CGFloat.infinity, dy: 900)
    ))
}
