import SwiftUI
import Testing
@testable import IPTVDesignSystem

/// B-898 R1: Werte der neuen Farbrollen aus Plan 5.1 (Fläche 2, Text tertiär, Statusrot, Aktion).
/// Die Werte der übrigen Rollen stehen in `DesignTokensTests`, die Kontrastpaarungen in
/// `LeinwandContrastTests`.
@Suite("DesignTokens — neue Rollen der Leinwand")
struct LeinwandTokenValueTests {
    private static func expectHex(
        _ color: Color, red: Double, green: Double, blue: Double,
        sourceLocation: SourceLocation = #_sourceLocation
    ) {
        let resolved = ContrastRGB(color)
        #expect(abs(resolved.red - red) <= 0.01, "red channel", sourceLocation: sourceLocation)
        #expect(abs(resolved.green - green) <= 0.01, "green channel", sourceLocation: sourceLocation)
        #expect(abs(resolved.blue - blue) <= 0.01, "blue channel", sourceLocation: sourceLocation)
    }

    @Test("Fläche 2 ist #3a332b (dunkel) und #ece8e2 (hell)")
    func surface2Values() {
        Self.expectHex(DesignTokens.surface2(for: .dark), red: 0x3a / 255, green: 0x33 / 255, blue: 0x2b / 255)
        Self.expectHex(DesignTokens.surface2(for: .light), red: 0xec / 255, green: 0xe8 / 255, blue: 0xe2 / 255)
    }

    @Test("Text primär, sekundär und tertiär tragen die Werte aus 5.1")
    func textRoleValues() {
        Self.expectHex(DesignTokens.primaryText(for: .dark), red: 0xf5 / 255, green: 0xef / 255, blue: 0xe6 / 255)
        Self.expectHex(DesignTokens.primaryText(for: .light), red: 0x1c / 255, green: 0x18 / 255, blue: 0x14 / 255)
        Self.expectHex(DesignTokens.secondaryText(for: .dark), red: 0xcf / 255, green: 0xc6 / 255, blue: 0xba / 255)
        Self.expectHex(DesignTokens.secondaryText(for: .light), red: 0x5c / 255, green: 0x54 / 255, blue: 0x4b / 255)
        Self.expectHex(DesignTokens.tertiaryText(for: .dark), red: 0xa8 / 255, green: 0x9f / 255, blue: 0x94 / 255)
        Self.expectHex(DesignTokens.tertiaryText(for: .light), red: 0x6e / 255, green: 0x66 / 255, blue: 0x5d / 255)
    }

    @Test("Statusrot je Modus: #ff453a dunkel, #b81c17 hell")
    func statusRedValues() {
        Self.expectHex(DesignTokens.statusRed(for: .dark), red: 1.0, green: 0x45 / 255, blue: 0x3a / 255)
        Self.expectHex(DesignTokens.statusRed(for: .light), red: 0xb8 / 255, green: 0x1c / 255, blue: 0x17 / 255)
    }

    @Test("Trennlinie: #2a2520 dunkel, #ddd8d0 hell")
    func separatorValues() {
        Self.expectHex(DesignTokens.separator(for: .dark), red: 0x2a / 255, green: 0x25 / 255, blue: 0x20 / 255)
        Self.expectHex(DesignTokens.separator(for: .light), red: 0xdd / 255, green: 0xd8 / 255, blue: 0xd0 / 255)
            }

    @Test("Aktionsfüllung ist flach #ffb54d, Beschriftung darauf #1a140c — in beiden Modi dieselbe")
    func actionRoles() {
        Self.expectHex(DesignTokens.actionFill, red: 0xff / 255, green: 0xb5 / 255, blue: 0x4d / 255)
        Self.expectHex(DesignTokens.onAction, red: 0x1a / 255, green: 0x14 / 255, blue: 0x0c / 255)
    }

    @Test("liveRed bleibt auf dem Dunkel-Statusrot")
    func liveRedKeepsDarkStatusValue() {
        Self.expectHex(DesignTokens.liveRed, red: 1.0, green: 0.27, blue: 0.23)
    }

    @Test("Böden, Flächen, Linien und Aktion sind opak — abdunkeln läuft über Rollen, nie über Deckkraft")
    func groundsAndActionAreOpaque() {
        for scheme in [ColorScheme.light, .dark] {
            let colors = [
                DesignTokens.background(for: scheme), DesignTokens.elevatedBackground(for: scheme),
                DesignTokens.surface2(for: scheme), DesignTokens.separator(for: scheme),
                DesignTokens.chipFill(for: scheme), DesignTokens.primaryText(for: scheme),
                DesignTokens.secondaryText(for: scheme), DesignTokens.tertiaryText(for: scheme)
            ]
            for color in colors { #expect(ContrastRGB(color).alpha == 1, "\(scheme)") }
        }
        #expect(ContrastRGB(DesignTokens.actionFill).alpha == 1)
        #expect(ContrastRGB(DesignTokens.onAction).alpha == 1)
    }
}
