import SwiftUI
import Testing
@testable import IPTVDesignSystem

/// Der Nebenknopf (`.leinwandSecondary`) zeigt den gesperrten Zustand über die Beschriftungsfarbe
/// (Rolle Text tertiär), nie über Deckkraft — wie der Primärknopf über `ctaFill(isEnabled:)`.
@Suite("Sekundärknopf — gesperrter Zustand")
struct SecondaryActionButtonStyleTests {
    @Test("Aktiv: Text primär; gesperrt: Text tertiär, in beiden Modi")
    func labelColorFollowsEnabledState() {
        for scheme in [ColorScheme.light, .dark] {
            #expect(SecondaryActionButtonStyle.labelColor(isEnabled: true, scheme: scheme)
                == DesignTokens.primaryText(for: scheme))
            #expect(SecondaryActionButtonStyle.labelColor(isEnabled: false, scheme: scheme)
                == DesignTokens.tertiaryText(for: scheme))
        }
    }

    @Test("Gesperrt und aktiv unterscheiden sich sichtbar (Kontrast der Beschriftungen zueinander)")
    func disabledDiffersFromEnabled() {
        for scheme in [ColorScheme.light, .dark] {
            let on = SecondaryActionButtonStyle.labelColor(isEnabled: true, scheme: scheme)
            let off = SecondaryActionButtonStyle.labelColor(isEnabled: false, scheme: scheme)
            #expect(ContrastRGB.contrast(on, off) > 1.5, "\(scheme)")
        }
    }
}
