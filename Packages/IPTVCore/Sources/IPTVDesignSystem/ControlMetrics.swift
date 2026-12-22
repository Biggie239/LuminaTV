import CoreGraphics

/// Feste Größen der Bedienelemente (B-898, Plan 4.5).
///
/// Heißt bewusst nicht `ControlSize`: Der Name gehört SwiftUI, und ein zweiter Typ gleichen Namens
/// machte jede Ansicht mit beiden Importen mehrdeutig. Alle Werte sind Vielfache von 4.
public struct ControlMetrics: Equatable, Sendable {
    /// Primär- und Sekundärknopf, Höhe.
    public let buttonHeight: CGFloat
    /// Runder Glasknopf.
    public let glassCircle: CGFloat
    /// Player: Nebenknopf (auf dem Apple TV Systemfokus, daher gleicher Wert wie Glasknopf nicht nötig).
    public let playerSecondary: CGFloat
    /// Player: Hauptknopf.
    public let playerPrimary: CGFloat
    /// Logofeld (3:2), frei stehend.
    public let logoField: CGSize
    /// Besetzungskreis.
    public let castCircle: CGFloat
    /// Mindest-Trefferfläche (Apple TV: Fokusziel ab 64 Höhe).
    public let minTarget: CGSize
    /// Senderzeile, Mindesthöhe.
    public let channelRowMinHeight: CGFloat
    /// Fester Symbolfeld-Durchmesser (Textspalten in Listen fluchten).
    public let iconField: CGFloat

    /// Mindesthöhe einer Listenzeile (Kategorien, Jugendschutz-Zeile), auf allen Größenklassen gleich.
    public static let listRowMinHeight: CGFloat = 56

    /// Alle Maße, die Vielfache von 4 sein müssen.
    var multiplesOfFour: [CGFloat] {
        [buttonHeight, glassCircle, playerSecondary, playerPrimary, logoField.width, logoField.height,
         castCircle, minTarget.width, minTarget.height, channelRowMinHeight, iconField]
    }

    /// Dieselben Maße mit anderer Knopfhöhe — für die Detail-Knopfreihe, deren Höhe ab den
    /// Bedienungshilfe-Größen mit der Beschriftung wächst (`DetailStageMetrics.actionRowHeight`).
    public func withButtonHeight(_ height: CGFloat) -> ControlMetrics {
        ControlMetrics(
            buttonHeight: height, glassCircle: glassCircle, playerSecondary: playerSecondary,
            playerPrimary: playerPrimary, logoField: logoField, castCircle: castCircle,
            minTarget: minTarget, channelRowMinHeight: channelRowMinHeight, iconField: iconField
        )
    }

    public static let phone = ControlMetrics(
        buttonHeight: 48, glassCircle: 44, playerSecondary: 56, playerPrimary: 80,
        logoField: CGSize(width: 72, height: 48), castCircle: 56,
        minTarget: CGSize(width: 44, height: 44), channelRowMinHeight: 72, iconField: 24
    )

    public static let pad = ControlMetrics(
        buttonHeight: 56, glassCircle: 44, playerSecondary: 56, playerPrimary: 80,
        logoField: CGSize(width: 96, height: 64), castCircle: 64,
        minTarget: CGSize(width: 44, height: 44), channelRowMinHeight: 88, iconField: 24
    )

    /// Apple TV: Im Player gilt der Systemfokus, die Player-Knopfgrößen sind hier die der iPad-Fassung
    /// und werden auf dem Apple TV nicht verwendet.
    public static let tv = ControlMetrics(
        buttonHeight: 64, glassCircle: 64, playerSecondary: 56, playerPrimary: 80,
        logoField: CGSize(width: 144, height: 96), castCircle: 120,
        minTarget: CGSize(width: 64, height: 64), channelRowMinHeight: 128, iconField: 40
    )
}
