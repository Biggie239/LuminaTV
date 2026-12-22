import CoreGraphics
import Testing
@testable import IPTVDesignSystem

@Suite struct SourceSwitchVisibleArtworkTests {
    @Test(arguments: [
        (container: CGFloat(390), card: CGFloat(104), spacing: CGFloat(16), expected: 4),
        (container: CGFloat(744), card: CGFloat(132), spacing: CGFloat(20), expected: 6),
        (container: CGFloat(1_920), card: CGFloat(186), spacing: CGFloat(28), expected: 10),
    ])
    func includesThePartiallyVisibleLastCard(
        container: CGFloat,
        card: CGFloat,
        spacing: CGFloat,
        expected: Int
    ) {
        #expect(
            SourceSwitchVisibleArtwork.count(
                containerWidth: container,
                cardWidth: card,
                spacing: spacing
            ) == expected
        )
    }

    @Test func returnsNoCardsForAnEmptyContainer() {
        #expect(SourceSwitchVisibleArtwork.count(containerWidth: 0, cardWidth: 104, spacing: 16) == 0)
    }

    @Test func returnsAtLeastOneCardForAVisibleContainer() {
        #expect(SourceSwitchVisibleArtwork.count(containerWidth: 1, cardWidth: 104, spacing: 16) == 1)
    }

    @Test func returnsNoRailsWhenViewportHeightIsZero() {
        #expect(
            SourceSwitchVisibleArtwork.railCount(
                viewportHeight: 0, heroHeight: 430, railStride: 210
            ) == 0
        )
    }

    @Test func returnsNoRailsWhenHeroFillsTheViewport() {
        #expect(
            SourceSwitchVisibleArtwork.railCount(
                viewportHeight: 430, heroHeight: 430, railStride: 210
            ) == 0
        )
    }

    @Test func returnsNoRailsWhenHeroIsTallerThanTheViewport() {
        #expect(
            SourceSwitchVisibleArtwork.railCount(
                viewportHeight: 400, heroHeight: 430, railStride: 210
            ) == 0
        )
    }

    @Test func includesAPartiallyVisibleRail() {
        #expect(
            SourceSwitchVisibleArtwork.railCount(
                viewportHeight: 431, heroHeight: 430, railStride: 210
            ) == 1
        )
    }

    @Test(arguments: [
        // iPhone compact: Viewport 844, Hero 430, Stride 210 → 414 Rest → 2 Rails.
        (viewport: CGFloat(844), hero: CGFloat(430), stride: CGFloat(210), expected: 2),
        // iPad regular: Viewport 1.194, Hero 520, Stride 252 → 674 Rest → 3 Rails.
        (viewport: CGFloat(1_194), hero: CGFloat(520), stride: CGFloat(252), expected: 3),
        // Apple TV: Viewport 1.080, Bühne 780, Stride 415 → 300 Rest → 1 Rail.
        (viewport: CGFloat(1_080), hero: CGFloat(780), stride: CGFloat(415), expected: 1),
    ])
    func countsRailsForTypicalDeviceViewports(
        viewport: CGFloat,
        hero: CGFloat,
        stride: CGFloat,
        expected: Int
    ) {
        #expect(
            SourceSwitchVisibleArtwork.railCount(
                viewportHeight: viewport, heroHeight: hero, railStride: stride
            ) == expected
        )
    }

    @Test func countsManyRailsForAnOversizedViewport() {
        #expect(
            SourceSwitchVisibleArtwork.railCount(
                viewportHeight: 10_000, heroHeight: 430, railStride: 210
            ) == 46
        )
    }

    @Test func returnsNoRailsWhenStrideIsZero() {
        #expect(
            SourceSwitchVisibleArtwork.railCount(
                viewportHeight: 844, heroHeight: 430, railStride: 0
            ) == 0
        )
    }
}
