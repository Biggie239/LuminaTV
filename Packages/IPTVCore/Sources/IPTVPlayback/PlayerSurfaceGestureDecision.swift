import CoreGraphics

/// Gemeinsame, exklusive Entscheidung für die iPhone-/iPad-Videofläche (B-562).
///
/// Genau eine Aktion pro Geste: deutlich nach unten schließt, deutlich zur Seite zappt
/// (nur mit Gruppen-Kontext), alles andere — inklusive exakter Diagonale — tut nichts.
/// Filme und Live ohne Gruppe behalten unverändert `SwipeDismissDecision`.
public enum PlayerSurfaceGestureDecision: Sendable, Equatable {
    case dismiss
    case zap(PlayerZapSwipeDecision.Direction)
    case none

    /// Mindeststrecke/-schwung für den Seitwärts-Zap — leichter als der Schließ-Wisch.
    public static let zapMinimumDistance: CGFloat = 60 // raster-ausnahme: Gesten-Schwelle in Punkten (Seitwärts-Zap), kein Layoutmaß
    public static let zapMinimumVelocity: CGFloat = 150 // raster-ausnahme: Gesten-Schwelle in Punkten pro Sekunde (Seitwärts-Zap), kein Layoutmaß

    /// Links = nächster Sender, rechts = vorheriger.
    public static let leftSwipeDirection: PlayerZapSwipeDecision.Direction = .next

    public static func decide(
        translation: CGVector,
        velocity: CGVector,
        allowsZap: Bool
    ) -> PlayerSurfaceGestureDecision {
        guard translation.dx.isFinite, translation.dy.isFinite,
              velocity.dx.isFinite, velocity.dy.isFinite else { return .none }

        if !allowsZap {
            return SwipeDismissDecision.shouldDismiss(translation: translation, velocity: velocity)
                ? .dismiss
                : .none
        }

        let absDx = abs(translation.dx)
        let absDy = abs(translation.dy)
        // Exakte Diagonale darf weder schließen noch zappen — sonst feuerten beide Kegel.
        if absDx == absDy { return .none }

        if absDy > absDx {
            return SwipeDismissDecision.shouldDismiss(translation: translation, velocity: velocity)
                ? .dismiss
                : .none
        }

        return horizontalZapDirection(translation: translation, velocity: velocity)
            .map(PlayerSurfaceGestureDecision.zap) ?? .none
    }

    private static func horizontalZapDirection(
        translation: CGVector,
        velocity: CGVector
    ) -> PlayerZapSwipeDecision.Direction? {
        guard abs(translation.dx) >= zapMinimumDistance else { return nil }
        guard abs(velocity.dx) >= zapMinimumVelocity else { return nil }
        guard abs(translation.dy) <= abs(translation.dx) else { return nil }
        guard abs(velocity.dy) <= abs(velocity.dx) else { return nil }
        let isLeft = translation.dx < 0
        let rightDirection: PlayerZapSwipeDecision.Direction =
            leftSwipeDirection == .next ? .previous : .next
        return isLeft ? leftSwipeDirection : rightDirection
    }
}
