import Foundation

/// B-669: Die anwählbaren Wiedergabetempi für den VLC-Weg.
///
/// **Warum ein eigener Typ und keine losen Zahlen:** Die Stufen tauchen an drei Stellen auf — im
/// Blatt auf dem iPhone, im Panel auf der Apple TV und beim Setzen an der Engine. Als Aufzählung
/// gibt es sie genau einmal, samt Beschriftung, und die Reihenfolge kann nicht auseinanderlaufen.
///
/// **Der AVKit-Weg fehlt hier bewusst.** Dort besitzt das System die Bedienoberfläche (B-451/B-483)
/// und bietet die Geschwindigkeit selbst an; eine zweite, eigene Bedienung dafür wäre doppelt.
public enum PlaybackRateChoice: Sendable, CaseIterable, Hashable {
    case half
    case threeQuarters
    case normal
    case oneAndAQuarter
    case oneAndAHalf
    case double

    /// Der Faktor, den die Engine erhält. `1` ist die Vorgabe und der Wert nach jedem `load()`.
    public var factor: Float {
        switch self {
        case .half: return 0.5
        case .threeQuarters: return 0.75
        case .normal: return 1
        case .oneAndAQuarter: return 1.25
        case .oneAndAHalf: return 1.5
        case .double: return 2
        }
    }

    /// Beschriftung wie „1,5×" — mit dem Dezimaltrennzeichen der eingestellten Sprache, deshalb
    /// formatiert statt fest verdrahtet. Das Mal-Zeichen ist typografisch (×, U+00D7), nicht das
    /// Buchstaben-x.
    public var label: String {
        let number = Double(factor).formatted(.number.precision(.fractionLength(0...2)))
        return "\(number)×"
    }

    /// Vorlesetext: „×" spricht kein Vorleseprogramm sinnvoll aus.
    public var accessibilityLabel: String {
        let number = Double(factor).formatted(.number.precision(.fractionLength(0...2)))
        return String(localized: "\(String(number))-fache Geschwindigkeit")
    }
}
