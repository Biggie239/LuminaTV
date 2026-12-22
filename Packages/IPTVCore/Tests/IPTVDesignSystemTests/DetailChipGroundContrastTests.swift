import SwiftUI
import Testing
import UIKit
@testable import IPTVDesignSystem

/// B-841: Die Meta-Chips stehen auf dem Boden statt auf dem Szenenbild. Text und Marken-Flächen
/// müssen dort WCAG-AA-Textkontrast (≥ 4,5:1) erreichen — in Hell und Dunkel, jeweils auf der
/// Chip-Fläche, die ihrerseits halbtransparent über dem Boden liegt.
@Suite("Detail-Chips auf dem Boden — Kontrast (B-841)")
struct DetailChipGroundContrastTests {
    private struct RGB {
        var red: Double
        var green: Double
        var blue: Double
    }

    private static func resolve(_ color: Color) -> (rgb: RGB, alpha: Double) {
        var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0, alpha: CGFloat = 0
        UIColor(color).getRed(&red, green: &green, blue: &blue, alpha: &alpha)
        return (RGB(red: Double(red), green: Double(green), blue: Double(blue)), Double(alpha))
    }

    /// Legt `top` (mit Deckkraft) über den opaken Untergrund `base`.
    private static func composite(_ top: Color, over base: RGB) -> RGB {
        let resolved = resolve(top)
        let alpha = resolved.alpha
        return RGB(
            red: resolved.rgb.red * alpha + base.red * (1 - alpha),
            green: resolved.rgb.green * alpha + base.green * (1 - alpha),
            blue: resolved.rgb.blue * alpha + base.blue * (1 - alpha)
        )
    }

    private static func luminance(_ color: RGB) -> Double {
        func linear(_ channel: Double) -> Double {
            channel <= 0.03928 ? channel / 12.92 : pow((channel + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear(color.red) + 0.7152 * linear(color.green) + 0.0722 * linear(color.blue)
    }

    private static func contrast(_ first: RGB, _ second: RGB) -> Double {
        let lighter = max(luminance(first), luminance(second))
        let darker = min(luminance(first), luminance(second))
        return (lighter + 0.05) / (darker + 0.05)
    }

    private static func ground(_ scheme: ColorScheme) -> RGB {
        resolve(DesignTokens.background(for: scheme)).rgb
    }

    private static let roles: [DetailChipPalette.Role] = [.standard, .rating, .ageRating]

    /// Die Fläche, wie sie auf dem Boden tatsächlich aussieht (halbtransparent über dem Boden).
    private static func surface(_ role: DetailChipPalette.Role, _ scheme: ColorScheme) -> RGB {
        composite(DetailChipPalette.fill(role, scheme: scheme), over: ground(scheme))
    }

    @Test("Jede Chip-Rolle erreicht ≥ 4,5:1 — mit den Farben, die tatsächlich gezeichnet werden")
    func jedeRolleKontrast() {
        for scheme in [ColorScheme.light, .dark] {
            for role in Self.roles {
                let text = Self.resolve(DetailChipPalette.foreground(role, scheme: scheme)).rgb
                #expect(Self.contrast(text, Self.surface(role, scheme)) >= 4.5, "\(role) \(scheme)")
            }
        }
    }

    @Test("Zuordnung: Standard in primaryText, Bewertung in accent, FSK weiß auf ageRatingFill")
    func zuordnung() {
        for scheme in [ColorScheme.light, .dark] {
            #expect(DetailChipPalette.foreground(.standard, scheme: scheme) == DesignTokens.primaryText(for: scheme))
            #expect(DetailChipPalette.foreground(.rating, scheme: scheme) == DesignTokens.accent(for: scheme))
            #expect(DetailChipPalette.foreground(.ageRating, scheme: scheme) == .white)
            #expect(DetailChipPalette.fill(.ageRating, scheme: scheme) == DesignTokens.ageRatingFill)
            #expect(DetailChipPalette.fill(.standard, scheme: scheme) == DesignTokens.chipFill(for: scheme))
        }
    }

    @Test("Altersfreigabe-Fläche ist deckend")
    func altersfreigabeIstDeckend() {
        #expect(Self.resolve(DesignTokens.ageRatingFill).alpha == 1)
    }
}
