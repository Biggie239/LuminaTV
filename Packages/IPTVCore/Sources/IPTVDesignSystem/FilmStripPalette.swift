import SwiftUI

/// Farben und Deckung der Filmstreifen im Import- und Quellenwechsel-Vollbild (B-970).
///
/// Benannte Ausnahme von R10a-7 (Nutzerentscheid 2026-12-18): Nur diese zwei Flächen tragen einen
/// bewegten Hintergrund, flach, ohne Schein. Die Plakate sind gedämpfte Flächentöne der Leinwand,
/// je ein Satz für Hell und Dunkel; Text und Kapseln liegen auf einem Lese-Schleier nach der Regel
/// von `ImageFade`.
public enum FilmStripPalette {
    /// Plakatgrund und Motiv je Plakat (sechs Paare, zyklisch).
    private static let darkPairs: [(UInt32, UInt32)] = [
        (0x3B2E26, 0x7A5A3E), (0x2E3530, 0x5E7360), (0x33303B, 0x6B6180),
        (0x3A2A2A, 0x80504A), (0x2B3338, 0x55707D), (0x3A3526, 0x7F7346)
    ]
    private static let lightPairs: [(UInt32, UInt32)] = [
        (0xE8DCCD, 0xC9A985), (0xDCE3DA, 0x9CB39C), (0xE1DCE8, 0xA99BC0),
        (0xEBD9D6, 0xC2938C), (0xD8E2E7, 0x8FAAB6), (0xE9E3CF, 0xBFB07C)
    ]

    public static var pairCount: Int { darkPairs.count }

    /// Grund des Plakats `index`.
    public static func posterFill(_ index: Int, for scheme: ColorScheme) -> Color {
        Color(designHex: pair(index, scheme).0)
    }

    /// Motivfarbe des Plakats `index`.
    public static func posterMotif(_ index: Int, for scheme: ColorScheme) -> Color {
        Color(designHex: pair(index, scheme).1)
    }

    /// Filmband zwischen den Perforationen.
    public static func band(for scheme: ColorScheme) -> Color {
        scheme == .dark ? Color(designHex: 0x0B0908) : Color(designHex: 0xDCD6CD)
    }

    /// Perforationslöcher: Fläche 2.
    public static func perforation(for scheme: ColorScheme) -> Color {
        DesignTokens.surface2(for: scheme)
    }

    /// Deckung der ganzen Streifenebene über dem Boden.
    public static func opacity(for scheme: ColorScheme) -> Double {
        scheme == .dark ? 0.34 : 0.30
    }

    /// Deckung des Lese-Schleiers in der Mitte (hinter Text und Kapseln): mindestens die Regel des
    /// Bildauslaufs, bei „Kontrast erhöhen“ mehr.
    public static func scrimCoverage(scheme: ColorScheme, increasedContrast: Bool) -> Double {
        let rule = ImageFade.coverageAtTextTop(scheme: scheme, increasedContrast: increasedContrast)
        return max(rule, increasedContrast ? 0.96 : 0.92)
    }

    private static func pair(_ index: Int, _ scheme: ColorScheme) -> (UInt32, UInt32) {
        let pairs = scheme == .dark ? darkPairs : lightPairs
        let slot = ((index % pairs.count) + pairs.count) % pairs.count
        return pairs[slot]
    }
}
