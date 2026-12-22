import CoreGraphics
import Testing
@testable import IPTVDesignSystem

/// B-898 R5c: Chip 32 hoch (Apple TV 56), Trefferfläche mindestens 44 (Staffelzeile, Plan R5 3.1).
@Suite("Chip — Trefferfläche (B-898 R5c)")
struct ChipHitAreaTests {
    @Test func touchChipIs32HighWithA44HitArea() {
        let chip = GridMetrics(windowWidth: 393, isTV: false).chip
        #expect(chip.height == 32)
        #expect(ChipButtonStyle.hitHeight == 44)
        #expect(ChipButtonStyle.verticalHitPadding(chipHeight: chip.height) == 6)
    }

    @Test func tvChipNeedsNoExtraHitPadding() {
        let chip = GridMetrics(windowWidth: 1_920, isTV: true).chip
        #expect(chip.height == 56)
        #expect(ChipButtonStyle.verticalHitPadding(chipHeight: chip.height) == 0)
    }
}
