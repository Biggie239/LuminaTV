import CoreGraphics
import Foundation
import Testing
import IPTVDesignSystem

/// B-882: Die App ruft die Plakat-Bühnen-API von außerhalb des Moduls auf.
/// Bewusst **ohne** `@testable`: Diese Datei kompiliert nur, solange alles, was PR 2 braucht,
/// öffentlich ist.
@Suite struct PosterStagePublicAPITests {
    @MainActor
    @Test func stageAPIIsReachableFromOutsideTheModule() async {
        let preheater = PosterImagePreheater()
        // Eine nicht vorhandene Datei: kein Netz, kein Plattentreffer, also keine Größe.
        let missing = FileManager.default.temporaryDirectory
            .appending(path: "fehlt-\(UUID().uuidString).jpg")
        let size: CGSize? = await preheater.sourcePixelSize(for: missing, allowNetwork: false)
        #expect(size == nil)

        let style = ArtworkPresentation.style(raw: nil, context: .fixed)
        #expect(style == .poster)
        #expect(PosterStageDecision.eligibility(sourcePixelWidth: 400) == .eligible)
        let selection = PosterStageDecision.selectStageTitles(from: [
            PosterStageDecision.StageCandidate(id: 1, sourcePixelWidth: 500)
        ])
        #expect(selection.ids == [1])
        _ = PosterStageDecision.tvStageVariant(style: style)
        _ = HomeStageMetrics.arrangement(
            style: style, windowWidth: 393, windowShape: .tall, isPlainPhone: true
        )
        _ = HomeStageBuildPlan.make(choice: .automatic, arrangement: .scene)
        _ = WindowShape(width: 393, height: 852)
        _ = PosterStageDecision.tvDetailVariant(style: style)
        _ = DetailStageMetrics(arrangement: DetailStageMetrics.arrangement(for: style), windowWidth: 393, visibleHeight: 852)
        _ = HeroStageLayout.posterStage(form: .compact, containerWidth: 402)
    }
}
