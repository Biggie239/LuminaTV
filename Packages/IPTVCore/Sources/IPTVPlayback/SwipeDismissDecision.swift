import CoreGraphics

/// B-505: Entscheidet, ob eine Wischgeste den Player schließt — eine gemeinsame Regel für
/// AVKit (UIPanGestureRecognizer) und VLC (SwiftUI DragGesture), damit sich der Wisch auf
/// beiden Engines identisch anfühlt.
///
/// „Entschlossen" heißt: deutliche Strecke nach unten UND Schwung UND klar senkrecht
/// (45°-Kegel). Zögerliches Ziehen, kurze Rucke und schräge Wischer tun nichts.
public enum SwipeDismissDecision {
    /// Mindeststrecke nach unten in Punkten.
    public static let minimumDistance: CGFloat = 100 // raster-ausnahme: Gesten-Schwelle in Punkten (Schließ-Wisch), kein Layoutmaß
    /// Mindest-Schwung nach unten in Punkten pro Sekunde.
    public static let minimumVelocity: CGFloat = 300 // raster-ausnahme: Gesten-Schwelle in Punkten pro Sekunde (Schließ-Wisch), kein Layoutmaß

    public static func shouldDismiss(translation: CGVector, velocity: CGVector) -> Bool {
        guard translation.dx.isFinite, translation.dy.isFinite,
              velocity.dx.isFinite, velocity.dy.isFinite else { return false }
        guard translation.dy >= minimumDistance else { return false }
        guard velocity.dy >= minimumVelocity else { return false }
        // 45°-Kegel: der vertikale Anteil muss dominieren — Strecke und Schwung.
        guard abs(translation.dx) <= translation.dy else { return false }
        guard abs(velocity.dx) <= velocity.dy else { return false }
        return true
    }
}
