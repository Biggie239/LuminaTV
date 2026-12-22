import Foundation

/// Ab wann die aktive Quelle beim App-Start oder beim Quellenwechsel automatisch aktualisiert wird
/// (B-773/B-774, Plan §3.2).
///
/// **Eine Dauer, kein Kalenderdatum:** Die Schwelle vergleicht verstrichene Zeit, keinen
/// Kalendertag — Zeitzone und Sommerzeit ändern absolute Zeitpunkte nicht, deshalb genügt eine
/// feste Sekundenzahl statt einer Kalenderrechnung.
public enum AutoRefreshThreshold: String, CaseIterable, Identifiable, Sendable {
    /// Die Funktion ist abgeschaltet — kein automatischer Start (Entscheidung k).
    case off
    case hours24
    case days2
    case days4
    case days7

    public var id: String { rawValue }

    /// Wie viele Sekunden seit der letzten Aktualisierung vergangen sein müssen, bevor die Quelle
    /// als zu alt gilt. `nil` für `off` — dort wird gar nicht geprüft.
    public var interval: TimeInterval? {
        switch self {
        case .off: nil
        case .hours24: 86_400
        case .days2: 172_800
        case .days4: 345_600
        case .days7: 604_800
        }
    }

    /// Die Werkseinstellung ist „Aus" (Nutzerentscheid k, 2026-09-02): Kein Nutzer bekommt nach dem
    /// Update ein Vollbild, das er nicht bestellt hat — die Funktion wirkt erst, wenn sie
    /// eingeschaltet wird. Ein unbekannter oder fehlender Rohwert fällt immer hierauf zurück
    /// (Muster `PlaybackBufferLevel.default`, Aufrufstelle `PlaybackBufferLevel(rawValue:) ?? .default`).
    public static let `default` = AutoRefreshThreshold.off
}
