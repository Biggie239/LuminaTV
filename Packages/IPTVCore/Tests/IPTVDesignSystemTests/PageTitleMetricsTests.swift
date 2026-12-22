import CoreGraphics
import Testing
@testable import IPTVDesignSystem

/// B-898 R7a: Rechentests für den Seitentitel im Inhalt (Plan 8, `PageTitleMetrics`).
@Suite("Leinwand — Seitentitel (PageTitleMetrics)")
struct PageTitleMetricsTests {
    private static let widths: [CGFloat] = [375, 393, 402, 440, 520, 626, 744, 820, 1024, 1180, 1366]

    @Test("Die Randlinie des Titels ist der Rasterrand der Fensterbreite: 20 unter 520, sonst 32")
    func marginFollowsWindowWidth() {
        for width in Self.widths {
            let metrics = PageTitleMetrics(windowWidth: width)
            #expect(metrics.horizontalMargin == GridMetrics(windowWidth: width).margin)
            #expect(metrics.horizontalMargin == (width < GridMetrics.mediumThreshold ? 20 : 32))
        }
    }

    @Test("Der Rand hängt nur an der Breite, nicht an der Seitenart")
    func marginIgnoresKind() {
        for width in Self.widths {
            #expect(
                PageTitleMetrics(windowWidth: width, kind: .root).horizontalMargin
                    == PageTitleMetrics(windowWidth: width, kind: .pushed).horizontalMargin
            )
        }
    }

    @Test("Abstände liegen auf der Skala und wachsen mit der Breitenklasse")
    func spacingsAreOnTheScale() {
        for width in Self.widths {
            let metrics = PageTitleMetrics(windowWidth: width)
            #expect(Spacing.scale.contains(metrics.topSpacing))
            #expect(Spacing.scale.contains(metrics.bottomSpacing))
        }
        let narrow = PageTitleMetrics(windowWidth: 393)
        let wide = PageTitleMetrics(windowWidth: 820)
        #expect(narrow.topSpacing == 8 && narrow.bottomSpacing == 12)
        #expect(wide.topSpacing == 16 && wide.bottomSpacing == 16)
    }

    @Test("Zwei Zeilen und Schrumpfen bis 80 %, wurzel- wie gepusht in der Rolle Seitentitel")
    func lineRulesAndRole() {
        #expect(PageTitleMetrics.lineLimit == 2)
        #expect(PageTitleMetrics.minimumScaleFactor == 0.8)
        #expect(PageTitleMetrics(windowWidth: 393, kind: .root).role == .pageTitle)
        #expect(PageTitleMetrics(windowWidth: 393, kind: .pushed).role == .pageTitle)
        #expect(TextRole.pageTitle.spec.touchPoints == 34)
    }

    @Test("Apple TV: Rand 80 und eigene Abstände")
    func tvMetrics() {
        let metrics = PageTitleMetrics(windowWidth: 1920, isTV: true)
        #expect(metrics.horizontalMargin == 80)
        #expect(metrics.topSpacing == 32)
        #expect(metrics.bottomSpacing == 24)
    }
}
