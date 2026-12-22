import Foundation

/// Reine „Endet um"-Berechnung und Banner-/Rebuild-Entscheidungen für das tvOS-Player-Overlay
/// (B-533 ④, Task 1) — kein Bezug zu Engine-Instanzen oder Views, Stil-Vorbild `PlaybackTime`.
public enum PlaybackOverlayClock {
    /// Auto-Hide-Dauer des Zapp-Banners (9a) — feste Produktentscheidung aus der Spec.
    public static let zapBannerDuration: TimeInterval = 4

    /// „Endet um"-Zeitpunkt, minutengerundet. `nil` ohne bekannte Dauer (Live oder VOD ohne
    /// verlässliche Längenangabe) — die 8b-Kopfzeile blendet die Zeile dann komplett aus.
    /// `position` wird nie negativ über `duration` hinaus fortgeschrieben (Rundungsdrift der
    /// Engine klemmt auf `now`).
    public static func endDate(now: Date, position: TimeInterval, duration: TimeInterval?) -> Date? {
        guard let duration, duration.isFinite, duration > 0 else { return nil }
        guard position.isFinite else { return nil }
        let remaining = max(duration - position, 0)
        let rawEnd = now.addingTimeInterval(remaining)
        return roundedToMinute(rawEnd)
    }

    /// Entscheidet, ob ein Engine-Wechsel beim Zappen einen vollen Neuaufbau braucht (andere
    /// `EngineKind`) oder ob `load()`/`play()` auf der bestehenden Engine reicht (App-Schicht,
    /// `PlayerZapController`, Task 5). Reine Vergleichslogik — `EngineRouter` selbst liefert nur
    /// die Kinds und bleibt unverändert.
    public static func engineNeedsRebuild(current: EngineRouter.EngineKind, next: EngineRouter.EngineKind) -> Bool {
        current != next
    }

    /// Rundet auf die nächste volle Minute (kaufmännisch, `.rounded()`-Standardregel: exakt
    /// halbe Minuten runden aufwärts). Arbeitet auf `timeIntervalSinceReferenceDate`, damit das
    /// Ergebnis unabhängig von Kalender/Zeitzone deterministisch bleibt.
    private static func roundedToMinute(_ date: Date) -> Date {
        let interval = date.timeIntervalSinceReferenceDate
        let rounded = (interval / 60).rounded() * 60
        return Date(timeIntervalSinceReferenceDate: rounded)
    }
}
