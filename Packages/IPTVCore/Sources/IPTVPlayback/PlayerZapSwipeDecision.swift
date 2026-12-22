import CoreGraphics

/// B-533⑤ Task 4: Entscheidet, ob eine vertikale Wischgeste im iOS-Live-Zap-Modus einen
/// Sender-Wechsel auslöst — reine Werte-Logik, Muster `SwipeDismissDecision` (identisches
/// Vokabular: Mindeststrecke UND Schwung UND vertikal dominant/45°-Kegel), aber ein EIGENER,
/// unabhängiger Typ. `SwipeDismissDecision` selbst bleibt unangetastet (gilt weiterhin
/// unverändert für VOD und Live OHNE Zap-Kontext, s. dortige Doku) — der Aufrufer
/// (`PlayerPlaybackSurface`) entscheidet an der Aufrufstelle, welcher der beiden Typen für die
/// aktuelle Geste zuständig ist.
///
/// Bewusst OHNE Bezug zu `IPTVModels`/`CachedChannelSnapshot`: die Kern-Logik bleibt so
/// unabhängig wie `LiveZapWindow` selbst (dessen `Direction` ebenfalls listenneutral benannt ist,
/// nicht nach Fernbedienungstaste/Wisch-Richtung). Der Aufrufer mappt `Direction` an der
/// Aufrufstelle trivial auf `LiveZapWindow<CachedChannelSnapshot>.Direction` (identische
/// Fallnamen).
public enum PlayerZapSwipeDecision {
    /// Zapp-Richtung, listenneutral wie `LiveZapWindow.Direction`.
    public enum Direction: Sendable, Equatable {
        case previous
        case next
    }

    /// EINE benannte Konstante für die Richtungszuordnung (Task-Vorgabe: „hoch = nächster
    /// Sender") — das Geräte-Gate (B-533⑤ Task 5) kann sie mit einer Zeile invertieren, falls
    /// sich „hoch" am Gerät falsch anfühlt (z. B. weil Nutzer eher „wie eine Liste scrollen"
    /// statt „wie ein TV-Kanalrad drehen" erwarten).
    public static let upSwipeDirection: Direction = .next

    /// Mindeststrecke/-schwung — leichtgängiger als `SwipeDismissDecision` (Zappen passiert
    /// häufiger als Schließen und darf sich schneller/leichter anfühlen), aber im selben
    /// Vokabular: Strecke UND Schwung UND ein 45°-Kegel (vertikaler Anteil dominiert).
    public static let minimumDistance: CGFloat = 60 // raster-ausnahme: Gesten-Schwelle in Punkten (Zap-Wisch), kein Layoutmaß
    public static let minimumVelocity: CGFloat = 150 // raster-ausnahme: Gesten-Schwelle in Punkten pro Sekunde (Zap-Wisch), kein Layoutmaß

    /// `nil`, wenn die Geste nicht „entschlossen genug" bzw. nicht vertikal dominant ist
    /// (identisches Vokabular zu `SwipeDismissDecision.shouldDismiss`, siehe dort) — sonst
    /// `.previous`/`.next` je nach Wisch-Richtung UND `upSwipeDirection`.
    public static func direction(translation: CGVector, velocity: CGVector) -> Direction? {
        guard translation.dx.isFinite, translation.dy.isFinite,
              velocity.dx.isFinite, velocity.dy.isFinite else { return nil }
        guard abs(translation.dy) >= minimumDistance else { return nil }
        guard abs(velocity.dy) >= minimumVelocity else { return nil }
        // 45°-Kegel: der vertikale Anteil muss dominieren — Strecke und Schwung (Muster
        // `SwipeDismissDecision`, hier für BEIDE Richtungen statt nur „nach unten").
        guard abs(translation.dx) <= abs(translation.dy) else { return nil }
        guard abs(velocity.dx) <= abs(velocity.dy) else { return nil }

        let isUpSwipe = translation.dy < 0
        let downSwipeDirection: Direction = upSwipeDirection == .next ? .previous : .next
        return isUpSwipe ? upSwipeDirection : downSwipeDirection
    }
}
