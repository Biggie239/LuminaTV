import CoreGraphics

/// Abstandsskala der Leinwand-Sprache (B-898, Plan 4.1). Grundeinheit ist 4 pt; auf allen
/// Plattformen gilt dieselbe Skala. Das Apple TV nutzt nur Werte ab 8 (`tvScale`).
///
/// Die Rollenabstände (Rand, Kartenabstand, Reihentitel …) stehen in `GridMetrics`; hier stehen nur
/// die zulässigen Zahlen. Eine Zahl, die nicht auf der Skala liegt, ist ein Fehler.
public enum Spacing {
    public static let s4: CGFloat = 4
    public static let s8: CGFloat = 8
    public static let s12: CGFloat = 12
    public static let s16: CGFloat = 16
    public static let s20: CGFloat = 20
    public static let s24: CGFloat = 24
    public static let s32: CGFloat = 32
    public static let s40: CGFloat = 40
    public static let s48: CGFloat = 48
    public static let s64: CGFloat = 64
    public static let s80: CGFloat = 80
    public static let s96: CGFloat = 96

    /// Alle zulässigen Abstände, aufsteigend.
    public static let scale: [CGFloat] = [4, 8, 12, 16, 20, 24, 32, 40, 48, 64, 80, 96]

    /// Skala des Apple TV: nur Werte ab 8.
    public static let tvScale: [CGFloat] = scale.filter { $0 >= 8 }

    /// Ob ein Wert auf der Abstandsskala liegt.
    public static func isOnScale(_ value: CGFloat) -> Bool {
        scale.contains(value)
    }

    // Abzählbare Ausnahmen — jede als eigener benannter Wert (Plan 4.1).

    /// Haarlinie (Apple TV: `hairlineTV`).
    public static let hairline: CGFloat = 1
    public static let hairlineTV: CGFloat = 2
    /// Fortschrittsbalken (Apple TV: `progressBarTV`).
    public static let progressBar: CGFloat = 4
    public static let progressBarTV: CGFloat = 8
    /// Fokusring (bestehend, `TVFocusMetrics`): 4 pt mit 1,5 pt Innenlinie.
    public static let focusRing: CGFloat = 4
    public static let focusRingInnerLine: CGFloat = 1.5
}
