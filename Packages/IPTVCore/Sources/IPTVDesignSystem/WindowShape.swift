import CoreGraphics

/// **Die Form eines Fensters** (B-898 R3b): breiter als hoch oder nicht — mehr nicht.
///
/// Sie ersetzt die Geräteausrichtung als Entscheidungsgrundlage („Automatisch“, Titelbild nach
/// Fensterform): Ein iPad in Split View, Stage Manager oder das aufgeklappte iPhone Duo hat eine
/// Fensterform, aber keine verlässliche Geräteausrichtung. **Quadratisch, ungemessen und jede
/// andere Form zählen als `tall`** — das ist das heutige Verhalten vor der ersten Messung.
public enum WindowShape: Sendable, Equatable {
    /// Breite größer als Höhe (und gemessen).
    case wide
    /// Alles andere: hoch, quadratisch, ungemessen.
    case tall

    /// `width` und `height` sind die Maße des ganzen Fensters (Größe plus Sicherheitsränder).
    /// Eine Höhe von 0 oder weniger heißt „noch nicht gemessen“ und ergibt `tall`.
    public init(width: CGFloat, height: CGFloat) {
        self = height > 0 && width > height ? .wide : .tall
    }
}
