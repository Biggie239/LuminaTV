import CoreGraphics
import Testing
@testable import IPTVDesignSystem

/// B-904: Auswahlregel Anbieterlogo gegen EPG-Icon und der ungedeckelte Hochrechnungsfaktor.
@Suite struct ChannelLogoChoiceTests {
    typealias Choice = ChannelLogoChoice

    struct Row: Sendable, CustomTestStringConvertible {
        let provider: Choice.Provider
        let icon: Choice.Icon
        let expected: Choice.Verdict
        var testDescription: String { "\(provider) + \(icon) → \(expected)" }
    }

    /// Die Regeltabelle aus Plan §3, Zeile für Zeile.
    static let table: [Row] = [
        // Anbieter reicht: das Icon spielt keine Rolle.
        Row(provider: .loaded(upscale: 1.0), icon: .loaded(upscale: 0.5), expected: .provider),
        Row(provider: .loaded(upscale: 1.5), icon: .loaded(upscale: 0.5), expected: .provider),
        // Anbieter fehlt oder tot, Icon lädt: Icon, auch ein kleines.
        Row(provider: .missing, icon: .loaded(upscale: 4), expected: .icon),
        Row(provider: .unavailable, icon: .loaded(upscale: 4), expected: .icon),
        // Anbieter fehlt oder tot, Icon fehlt, tot oder gleich: Initialen.
        Row(provider: .missing, icon: .none, expected: .initials),
        Row(provider: .missing, icon: .unavailable, expected: .initials),
        Row(provider: .unavailable, icon: .none, expected: .initials),
        Row(provider: .unavailable, icon: .unavailable, expected: .initials),
        Row(provider: .unavailable, icon: .sameAddress, expected: .initials),
        // Deutlich zu klein, Icon deutlich besser: Icon.
        Row(provider: .loaded(upscale: 3), icon: .loaded(upscale: 1), expected: .icon),
        // Deutlich zu klein, „beide klein“: Anbieter bleibt.
        Row(provider: .loaded(upscale: 3), icon: .loaded(upscale: 2.9), expected: .provider),
        // Deutlich zu klein, dieselbe Adresse, kein Icon oder totes Icon: Anbieter.
        Row(provider: .loaded(upscale: 3), icon: .sameAddress, expected: .provider),
        Row(provider: .loaded(upscale: 3), icon: .none, expected: .provider),
        Row(provider: .loaded(upscale: 3), icon: .unavailable, expected: .provider),
    ]

    @Test(arguments: table)
    func ruleTable(_ row: Row) {
        #expect(Choice.verdict(provider: row.provider, icon: row.icon) == row.expected)
    }

    @Test func aSufficientProviderNeverAsksForTheIcon() {
        #expect(!Choice.needsIcon(.loaded(upscale: 1.0)))
        #expect(!Choice.needsIcon(.loaded(upscale: 1.5)))
        #expect(Choice.needsIcon(.loaded(upscale: CGFloat(1.5).nextUp)))
        #expect(Choice.needsIcon(.missing))
        #expect(Choice.needsIcon(.unavailable))
    }

    @Test func thresholdOneAndAHalfStillSuffices() {
        let better = Choice.Icon.loaded(upscale: 0.1)
        #expect(Choice.verdict(provider: .loaded(upscale: 1.5), icon: better) == .provider)
        #expect(Choice.verdict(provider: .loaded(upscale: CGFloat(1.5).nextUp), icon: better) == .icon)
    }

    /// A4: Icon gewinnt genau bei `iconFaktor ≤ anbieterFaktor / 1,25`.
    @Test func minimumGainBoundaries() {
        #expect(Choice.verdict(provider: .loaded(upscale: 2.0), icon: .loaded(upscale: 1.6)) == .icon)
        #expect(Choice.verdict(provider: .loaded(upscale: 2.0), icon: .loaded(upscale: 1.61)) == .provider)
        #expect(Choice.verdict(provider: .loaded(upscale: 2.5), icon: .loaded(upscale: 2.0)) == .icon)
        #expect(
            Choice.verdict(provider: .loaded(upscale: 2.5), icon: .loaded(upscale: CGFloat(2.0).nextUp))
                == .provider
        )
    }
}

@Suite struct ChannelLogoRequiredUpscaleTests {
    static func slot(_ width: CGFloat, _ height: CGFloat, inset: CGFloat = 4) -> ChannelLogoSlot {
        ChannelLogoSlot(width: width, height: height, plateInset: inset, plateRadius: 8, clipRadius: 4)
    }

    /// Rechenbeispiel aus Plan §3: 100 × 41 px in den Zeilenfeldern.
    @Test func planExampleHundredByFortyOne() {
        let logo = CGSize(width: 100, height: 41)
        let phone = ChannelLogoLayout.requiredUpscale(pixelSize: logo, slot: Self.slot(72, 48), displayScale: 3)
        let pad = ChannelLogoLayout.requiredUpscale(pixelSize: logo, slot: Self.slot(96, 64), displayScale: 2)
        let tv = ChannelLogoLayout.requiredUpscale(pixelSize: logo, slot: Self.slot(144, 96), displayScale: 2)
        #expect(abs(phone - 2.16) < 0.0001)
        #expect(abs(pad - 1.92) < 0.0001)
        #expect(abs(tv - 2.88) < 0.0001)
    }

    @Test func isNotCappedLikeTheDisplaySize() {
        let factor = ChannelLogoLayout.requiredUpscale(
            pixelSize: CGSize(width: 10, height: 10), slot: Self.slot(72, 48), displayScale: 3
        )
        #expect(abs(factor - 14.4) < 0.0001)
        #expect(factor > ChannelLogoLayout.maxUpscale)
    }

    @Test func aLargeImageNeedsLessThanOne() {
        let factor = ChannelLogoLayout.requiredUpscale(
            pixelSize: CGSize(width: 1000, height: 400), slot: Self.slot(72, 48), displayScale: 3
        )
        #expect(factor < 1)
    }

    @Test func thePlateInsetDoesNotChangeTheJudgement() {
        let logo = CGSize(width: 100, height: 41)
        let narrow = ChannelLogoLayout.requiredUpscale(pixelSize: logo, slot: Self.slot(72, 48, inset: 4), displayScale: 3)
        let wide = ChannelLogoLayout.requiredUpscale(pixelSize: logo, slot: Self.slot(72, 48, inset: 12), displayScale: 3)
        #expect(narrow == wide)
    }

    @Test func degenerateInputsAreInfinitelySmall() {
        let slot = Self.slot(72, 48)
        #expect(ChannelLogoLayout.requiredUpscale(pixelSize: .zero, slot: slot, displayScale: 3) == .infinity)
        #expect(ChannelLogoLayout.requiredUpscale(pixelSize: CGSize(width: 10, height: 10), slot: slot, displayScale: 0) == .infinity)
        #expect(
            ChannelLogoLayout.requiredUpscale(pixelSize: CGSize(width: 10, height: 10), slot: Self.slot(0, 48), displayScale: 3)
                == .infinity
        )
    }
}
