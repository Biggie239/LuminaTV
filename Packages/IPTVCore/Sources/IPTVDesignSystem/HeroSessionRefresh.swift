import Foundation

/// Wann bekommt die Hero-Bühne neue Titel? (B-497)
///
/// Reine Regel, im Package statt in der App, weil sie zeitabhängig und damit die
/// fehleranfälligste Stelle des Umbaus ist — mit gestellten Daten ist sie testbar.
public enum HeroSessionRefresh {
    /// Mindestpause im Hintergrund, ab der neu gewürfelt wird.
    ///
    /// 30 Minuten sind ein bewusster Kompromiss: lang genug, dass eine Unterbrechung durch eine
    /// Nachricht nichts verändert, kurz genug, dass die Bühne bei der Sitzung am Abend neu ist.
    /// „App-Start" allein reichte nicht — iOS hält Apps sehr lange am Leben, ein echter Kaltstart
    /// passiert oft nur alle paar Tage.
    public static let defaultThreshold: TimeInterval = 30 * 60

    /// `true`, wenn die App lange genug im Hintergrund war.
    ///
    /// `backgroundedAt == nil` → `false`: Die App war nie weg, es gibt nichts neu zu würfeln.
    /// Der Kaltstart braucht diese Regel nicht — dort entsteht der Seed ohnehin frisch.
    ///
    /// Ein negatives Intervall (Uhr zurückgestellt, Zeitzonenwechsel, NTP-Korrektur) gilt
    /// ausdrücklich **nicht** als „lange her".
    public static func shouldReseed(
        backgroundedAt: Date?,
        now: Date,
        threshold: TimeInterval = defaultThreshold
    ) -> Bool {
        guard let backgroundedAt else { return false }
        let elapsed = now.timeIntervalSince(backgroundedAt)
        guard elapsed >= 0 else { return false }
        return elapsed >= threshold
    }
}
