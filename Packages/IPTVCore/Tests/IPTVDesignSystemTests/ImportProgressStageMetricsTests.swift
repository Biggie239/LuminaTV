import CoreGraphics
import Testing
@testable import IPTVDesignSystem

@Suite("ImportProgressStageMetrics — kompakte Import-Bühne bei flachen Fenstern (B-1004)")
struct ImportProgressStageMetricsTests {
    @Test("Alle Abstände liegen in beiden Stufen auf der Abstandsskala", arguments: [
        CGFloat(635), CGFloat(700), CGFloat(900)
    ])
    func allSpacingsAreOnScale(height: CGFloat) {
        let metrics = ImportProgressStageMetrics(containerHeight: height)
        for value in metrics.spacings {
            #expect(Spacing.isOnScale(value), "Wert \(value) bei Höhe \(height) liegt nicht auf der Abstandsskala")
        }
    }

    @Test("Hohe und ungemessene Fenster nutzen die reguläre Bühne", arguments: [
        CGFloat(700), CGFloat(759), CGFloat(951), CGFloat(0), CGFloat(-10), CGFloat.infinity, CGFloat.nan
    ])
    func regularMetricsForTallOrUnmeasuredHeights(height: CGFloat) {
        let metrics = ImportProgressStageMetrics(containerHeight: height)
        #expect(!metrics.isCompactHeight)
        #expect(metrics.ringSize == 150)
        #expect(metrics.wordmarkTop == Spacing.s12)
        #expect(metrics.queuePositionTop == Spacing.s24)
        #expect(metrics.titleTopWithoutQueue == Spacing.s32)
        #expect(metrics.titleTopWithQueue == Spacing.s8)
        #expect(metrics.nameTop == Spacing.s8)
        #expect(metrics.countTop == Spacing.s4)
        #expect(metrics.stageGridTop == Spacing.s20)
        #expect(metrics.footerTop == Spacing.s24)
        #expect(metrics.verticalInset == Spacing.s24)
        #expect(metrics.actionsVerticalInset == Spacing.s16)
    }

    @Test("Flache Fenster schalten auf die kompakte Bühne um", arguments: [
        CGFloat(1), CGFloat(372), CGFloat(635), CGFloat(667), CGFloat(699)
    ])
    func compactMetricsForShortHeights(height: CGFloat) {
        let metrics = ImportProgressStageMetrics(containerHeight: height)
        #expect(metrics.isCompactHeight)
        #expect(metrics.ringSize == 120)
        #expect(metrics.wordmarkTop == Spacing.s8)
        #expect(metrics.queuePositionTop == Spacing.s16)
        #expect(metrics.titleTopWithoutQueue == Spacing.s20)
        #expect(metrics.titleTopWithQueue == Spacing.s8)
        #expect(metrics.nameTop == Spacing.s4)
        #expect(metrics.countTop == Spacing.s4)
        #expect(metrics.stageGridTop == Spacing.s16)
        #expect(metrics.footerTop == Spacing.s16)
        #expect(metrics.verticalInset == Spacing.s16)
        #expect(metrics.actionsVerticalInset == Spacing.s12)
    }

    @Test("Kompakte Bühne spart gegenüber der regulären deutlich Höhe")
    func compactIsNeverLargerThanRegular() {
        let regular = ImportProgressStageMetrics(containerHeight: 800)
        let compact = ImportProgressStageMetrics(containerHeight: 635)
        #expect(compact.ringSize < regular.ringSize)
        #expect(compact.verticalInset < regular.verticalInset)
        #expect(compact.actionsVerticalInset < regular.actionsVerticalInset)
        for (c, r) in zip(compact.spacings, regular.spacings) {
            #expect(c <= r)
        }
    }

    @Test("Titelabstand unterscheidet Einzel-Import und Warteschlange")
    func titleTopRespectsQueuePosition() {
        let regular = ImportProgressStageMetrics(containerHeight: 800)
        #expect(regular.titleTop(hasQueuePosition: false) == Spacing.s32)
        #expect(regular.titleTop(hasQueuePosition: true) == Spacing.s8)

        let compact = ImportProgressStageMetrics(containerHeight: 635)
        #expect(compact.titleTop(hasQueuePosition: false) == Spacing.s20)
        #expect(compact.titleTop(hasQueuePosition: true) == Spacing.s8)
    }

    @Test("Stufenraster begrenzt die Breite nur bei Bedienungshilfen-Schrift auf die Lesebreite")
    func stageGridMaxWidthOnlyCapsAccessibilitySizes() {
        #expect(ImportProgressStageMetrics.stageGridMaxWidth(isAccessibilitySize: false) == nil)
        #expect(ImportProgressStageMetrics.stageGridMaxWidth(isAccessibilitySize: true) == StatePanelMetrics.readingWidth)
    }
}
