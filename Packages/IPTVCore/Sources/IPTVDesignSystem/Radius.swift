import CoreGraphics

/// Eckenradien der Leinwand-Sprache (B-898, Plan 4.6). Andere Radien gibt es nicht; der Fokusring
/// folgt immer dem Radius der Karte. Die Kapsel (Knöpfe, Chips) hat keinen Zahlenwert — sie wird
/// mit `Capsule()` gezeichnet.
public struct RadiusScale: Equatable, Sendable {
    /// Abzeichen, Altersfreigabe.
    public let small: CGFloat
    /// Kleine Vorschaubilder, Folgen-Standbilder.
    public let medium: CGFloat
    /// Plakate, Querkarten, Hinweiszeilen.
    public let card: CGFloat
    /// Blätter, Panels, Formulargruppen.
    public let surface: CGFloat

    public var all: [CGFloat] { [small, medium, card, surface] }
}

public enum Radius {
    /// iPhone und iPad.
    public static let touch = RadiusScale(small: 4, medium: 8, card: 12, surface: 16)
    /// Apple TV.
    public static let tv = RadiusScale(small: 8, medium: 16, card: 16, surface: 24)

    /// Die Skala der Plattform, für die gebaut wird.
    public static var current: RadiusScale {
        #if os(tvOS)
        tv
        #else
        touch
        #endif
    }
}
