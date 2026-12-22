import SwiftUI
import Testing
@testable import IPTVDesignSystem

/// B-970: Der flache Glyph im Import- und Quellenwechsel-Vollbild trägt keinen Schein und hebt sich
/// als Grafik mit mindestens 3:1 vom Boden ab — beide Verlaufsenden, beide Modi.
@Suite("LuminaTVGlyph — flache Variante")
struct LuminaTVGlyphFlatTests {
    @Test("Flache Stile haben weder Glow noch Schatten", arguments: [LuminaTVGlyphStyle.flatDark, .flatLight])
    func flatStylesHaveNoShadow(style: LuminaTVGlyphStyle) {
        #expect(style.shadowRadius == 0)
        #expect(ContrastRGB(style.shadowColor).alpha == 0)
    }

    @Test("Flache Variante folgt dem Erscheinungsbild")
    func flatFollowsScheme() {
        #expect(LuminaTVGlyphStyle.flat(for: .dark) == .flatDark)
        #expect(LuminaTVGlyphStyle.flat(for: .light) == .flatLight)
    }

    @Test("Heller Verlauf erreicht auf dem hellen Boden mindestens 3:1", arguments: [
        LuminaTVBrandColors.glyphFlatLightTop, LuminaTVBrandColors.glyphFlatLightBottom
    ])
    func lightGradientContrast(color: Color) {
        #expect(ContrastRGB.contrast(color, DesignTokens.background(for: .light)) >= 3.0)
    }

    @Test("Dunkler Verlauf erreicht auf dem dunklen Boden mindestens 3:1", arguments: [
        LuminaTVBrandColors.glyphDarkTop, LuminaTVBrandColors.glyphDarkBottom
    ])
    func darkGradientContrast(color: Color) {
        #expect(ContrastRGB.contrast(color, DesignTokens.background(for: .dark)) >= 3.0)
    }
}
