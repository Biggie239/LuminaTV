import SwiftUI
import Testing
import UIKit
@testable import IPTVDesignSystem

/// B-808 Schritt 4 / B-839 — Kontrast der Bühnen-Beschriftungsfarben (WCAG 2.1 AA).
///
/// Seit B-839 steht der Text der Startseiten-Bühne unter dem Bild auf der App-Fläche
/// (`background(for:)`), nicht mehr auf dem Szenenbild. Der frühere Leseschleier samt seinen
/// Tests ist entfallen; geprüft wird jetzt, was tatsächlich darunter liegt — Titel, Meta und
/// Bewertung gegen den Boden, in beiden Erscheinungsbildern.
@Suite("DesignTokens — Bühnen-Beschriftung (B-808, B-839)")
struct DesignTokensHeroContrastTests {
    private struct ResolvedColor {
        let red: Double
        let green: Double
        let blue: Double
        let alpha: Double
    }

    private static func relativeLuminance(_ resolved: ResolvedColor) -> Double {
        func linearize(_ channel: Double) -> Double {
            channel <= 0.03928 ? channel / 12.92 : pow((channel + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linearize(resolved.red)
            + 0.7152 * linearize(resolved.green)
            + 0.0722 * linearize(resolved.blue)
    }

    private static func rgba(_ color: Color) -> ResolvedColor {
        let uiColor = UIColor(color)
        var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0, alpha: CGFloat = 0
        uiColor.getRed(&red, green: &green, blue: &blue, alpha: &alpha)
        return ResolvedColor(red: Double(red), green: Double(green), blue: Double(blue), alpha: Double(alpha))
    }

    /// Legt `foreground` mit seiner Deckkraft über `background` — `secondaryText` ist eine
    /// halbtransparente Farbe, der Kontrast gilt erst für das Ergebnis der Mischung.
    private static func composited(_ foreground: Color, over background: Color) -> ResolvedColor {
        let front = rgba(foreground)
        let back = rgba(background)
        return ResolvedColor(
            red: front.red * front.alpha + back.red * (1 - front.alpha),
            green: front.green * front.alpha + back.green * (1 - front.alpha),
            blue: front.blue * front.alpha + back.blue * (1 - front.alpha),
            alpha: 1
        )
    }

    private static func contrastRatio(_ foreground: Color, on background: Color) -> Double {
        let text = composited(foreground, over: background)
        let ground = rgba(background)
        let lighter = max(relativeLuminance(text), relativeLuminance(ground))
        let darker = min(relativeLuminance(text), relativeLuminance(ground))
        return (lighter + 0.05) / (darker + 0.05)
    }

    @Test("accent(for: .dark) erfüllt WCAG-AA-Textkontrast (≥4.5:1) auf background(for: .dark)")
    func accentDarkMeetsWCAGTextContrastOnDarkBackground() {
        let ratio = Self.contrastRatio(DesignTokens.accent(for: .dark), on: DesignTokens.background(for: .dark))
        #expect(ratio >= 4.5)
    }

    @Test("Titel (primaryText) hält ≥4.5:1 auf dem Boden — hell und dunkel")
    func titleContrastOnBackground() {
        for scheme in [ColorScheme.light, .dark] {
            let ratio = Self.contrastRatio(
                DesignTokens.primaryText(for: scheme), on: DesignTokens.background(for: scheme)
            )
            #expect(ratio >= 4.5, "primaryText \(scheme)")
        }
    }

    @Test("Meta-Zeile (secondaryText) hält ≥4.5:1 auf dem Boden — hell und dunkel")
    func metaContrastOnBackground() {
        for scheme in [ColorScheme.light, .dark] {
            let ratio = Self.contrastRatio(
                DesignTokens.secondaryText(for: scheme), on: DesignTokens.background(for: scheme)
            )
            #expect(ratio >= 4.5, "secondaryText \(scheme)")
        }
    }

    @Test("Bewertung (accent) hält ≥4.5:1 auf dem Boden — hell und dunkel")
    func ratingContrastOnBackground() {
        for scheme in [ColorScheme.light, .dark] {
            let ratio = Self.contrastRatio(
                DesignTokens.accent(for: scheme), on: DesignTokens.background(for: scheme)
            )
            #expect(ratio >= 4.5, "accent \(scheme)")
        }
    }
}
