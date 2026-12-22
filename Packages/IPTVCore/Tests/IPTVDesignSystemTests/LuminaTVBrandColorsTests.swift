import SwiftUI
import Testing
@testable import IPTVDesignSystem

/// B-898 R10a-9: Das Marken-Braun für „TV“ und die Unterzeile des hellen Splash steht auf jedem
/// Punkt des Icon-Verlaufs mit mindestens 4,5:1 und ist opak (die Zusage in `LuminaTVBrandColors`).
@Suite struct LuminaTVBrandColorsTests {
    @Test func onIconGradientIsOpaque() {
        #expect(ContrastRGB(LuminaTVBrandColors.onIconGradient).alpha == 1)
    }

    @Test func onIconGradientReadsOnEveryGradientStop() {
        let stops = LuminaTVBrandColors.iconGradientStops
        #expect(stops.count == 3)
        for stop in stops {
            let ratio = ContrastRGB.contrast(LuminaTVBrandColors.onIconGradient, stop.color)
            #expect(ratio >= 4.5, "Verlaufspunkt \(stop.location): \(ratio)")
        }
    }
}
