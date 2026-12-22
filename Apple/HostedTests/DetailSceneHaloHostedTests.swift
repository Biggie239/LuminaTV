import SwiftUI
import Testing
import UIKit
import IPTVDesignSystem
@testable import IPTVPlayer_iOS

#if DEBUG
/// B-998: Der Auslauf des leeren Kopfs bleibt, bis das Szenenbild wirklich zu sehen ist; danach liegt nur der
/// gemessene Schatten hinter dem Text (Kinobühne).
@Suite @MainActor struct DetailSceneHaloHostedTests {
    private let stage = DetailStageMeasureHostedTests()

    /// Gemessen auf Höhe des Knopfes am linken Rand: Scheitert das Szenenbild oder ist seine Adresse unlesbar, steht dort der
    /// dunkle Boden des Auslaufs, nie die nackte Fläche 2.
    @Test func theFadeStaysUntilTheSceneImageIsReallyShown() async throws {
        var broken = EnrichedDemoData.whiteStageItem
        broken.backdropURLString = "file:///nonexistent/b998-szene.jpg"
        broken.posterURLString = nil
        var unparsable = broken
        unparsable.backdropURLString = "https://["
        let floor = DetailStageMeasureHostedTests.rgb(DesignTokens.background(for: .dark), .dark)
        let surface = DetailStageMeasureHostedTests.rgb(DesignTokens.surface2(for: .dark), .dark)
        for item in [broken, unparsable] {
            let shown = try await probe(item: item, x: 4) { $0.actionRowBottom - 20 }
            #expect(Self.distance(shown, floor) < Self.distance(shown, surface), "Rückfall ohne Auslauf: \(shown)")
        }
    }

    /// Über dem Schatten bleibt ein weißes Szenenbild frei.
    @Test func aShownSceneStaysFreeAboveTheShadow() async throws {
        let shown = try await probe(item: EnrichedDemoData.whiteStageItem, x: 391) { $0.infoTop - HomeStageMetrics.scrimRunUp - 20 }
        #expect(shown.allSatisfy { $0 > 200 }, "Szenenbild verschleiert: \(shown)")
    }

    private func probe(item: CatalogItem, x: CGFloat, y: (DetailStageMetrics) -> CGFloat) async throws -> [Int] {
        let metrics = DetailStageMetrics(arrangement: .scene, windowWidth: 393, visibleHeight: 790)
        let result = await stage.render(width: 393, height: metrics.headHeight + 300, scheme: .dark, settle: 25) {
            stage.head(metrics: metrics, item: item).background(DesignTokens.background(for: .dark))
        }
        let image = try #require(DetailStageMeasureHostedTests.snapshot(result.host.view))
        return DetailStageMeasureHostedTests.pixel(image, CGPoint(x: x, y: y(metrics)), in: result.host.view)
    }

    private static func distance(_ lhs: [Int], _ rhs: [Int]) -> Int { zip(lhs, rhs).map { abs($0 - $1) }.reduce(0, +) }
}
#endif
