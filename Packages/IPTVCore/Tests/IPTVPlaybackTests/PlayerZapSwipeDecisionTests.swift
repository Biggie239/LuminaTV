import CoreGraphics
import Testing
@testable import IPTVPlayback

// B-533⑤ Task 4: vertikaler Zap-Wisch — Mindeststrecke UND Schwung UND vertikal dominant
// (45°-Kegel), Richtung folgt `upSwipeDirection` (Task-Vorgabe: hoch = nächster Sender).

@Test func decisiveUpwardSwipeMapsToUpSwipeDirection() {
    let direction = PlayerZapSwipeDecision.direction(
        translation: CGVector(dx: 0, dy: -120),
        velocity: CGVector(dx: 0, dy: -600)
    )
    #expect(direction == PlayerZapSwipeDecision.upSwipeDirection)
}

// Runter ist immer die JEWEILS ANDERE Richtung als der konfigurierte Hoch-Wisch.
@Test func decisiveDownwardSwipeMapsToOppositeOfUpSwipeDirection() {
    let direction = PlayerZapSwipeDecision.direction(
        translation: CGVector(dx: 0, dy: 120),
        velocity: CGVector(dx: 0, dy: 600)
    )
    let expected: PlayerZapSwipeDecision.Direction = PlayerZapSwipeDecision.upSwipeDirection == .next ? .previous : .next
    #expect(direction == expected)
}

// Zögerliches Ziehen: Strecke reicht, aber ohne Schwung — kein Zap.
@Test func slowLongDragDoesNotZap() {
    #expect(PlayerZapSwipeDecision.direction(
        translation: CGVector(dx: 0, dy: -200),
        velocity: CGVector(dx: 0, dy: -50)
    ) == nil)
}

// Kurzer Ruck: Schwung reicht, aber die Strecke nicht — kein Zap.
@Test func shortFlickWithoutDistanceDoesNotZap() {
    #expect(PlayerZapSwipeDecision.direction(
        translation: CGVector(dx: 0, dy: -20),
        velocity: CGVector(dx: 0, dy: -2000)
    ) == nil)
}

// Schräger Wisch: horizontaler Anteil dominiert — kein Zap (45°-Kegel).
@Test func diagonalSwipeOutsideConeDoesNotZap() {
    #expect(PlayerZapSwipeDecision.direction(
        translation: CGVector(dx: 150, dy: 120),
        velocity: CGVector(dx: 800, dy: 600)
    ) == nil)
}

// Leicht schräg, aber vertikal dominant: bleibt im Kegel — Zap in Wisch-Richtung.
@Test func mostlyVerticalSwipeInsideConeZaps() {
    let direction = PlayerZapSwipeDecision.direction(
        translation: CGVector(dx: 40, dy: -120),
        velocity: CGVector(dx: 150, dy: -600)
    )
    #expect(direction == PlayerZapSwipeDecision.upSwipeDirection)
}

// Grenzwerte: exakt auf den Schwellen gilt der Wisch als entschlossen.
@Test func thresholdBoundaryValuesZap() {
    #expect(PlayerZapSwipeDecision.direction(
        translation: CGVector(dx: 0, dy: -PlayerZapSwipeDecision.minimumDistance),
        velocity: CGVector(dx: 0, dy: -PlayerZapSwipeDecision.minimumVelocity)
    ) != nil)
    #expect(PlayerZapSwipeDecision.direction(
        translation: CGVector(dx: 0, dy: -(PlayerZapSwipeDecision.minimumDistance - 1)),
        velocity: CGVector(dx: 0, dy: -PlayerZapSwipeDecision.minimumVelocity)
    ) == nil)
    #expect(PlayerZapSwipeDecision.direction(
        translation: CGVector(dx: 0, dy: -PlayerZapSwipeDecision.minimumDistance),
        velocity: CGVector(dx: 0, dy: -(PlayerZapSwipeDecision.minimumVelocity - 1))
    ) == nil)
}

// Abwehr kaputter Gestenwerte: NaN/unendlich darf nie zappen.
@Test func nonFiniteValuesNeverZap() {
    #expect(PlayerZapSwipeDecision.direction(
        translation: CGVector(dx: 0, dy: CGFloat.nan),
        velocity: CGVector(dx: 0, dy: -600)
    ) == nil)
    #expect(PlayerZapSwipeDecision.direction(
        translation: CGVector(dx: 0, dy: -120),
        velocity: CGVector(dx: CGFloat.infinity, dy: -600)
    ) == nil)
}
