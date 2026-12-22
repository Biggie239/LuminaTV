import CoreGraphics
import Testing
@testable import IPTVDesignSystem

@Suite("PosterStageDecision — Entscheidungslogik (B-882)")
struct PosterStageDecisionTests {
    private typealias Candidate = PosterStageDecision.StageCandidate<String>
    private static let forms: [HeroStageLayout.Form] = [.compact, .regular, .tv]

    @Test(arguments: [(399, PosterStageDecision.Eligibility.tooSmall), (400, .eligible), (401, .eligible),
                      (0, .tooSmall), (1000, .eligible)])
    func eligibilityBoundary(width: Int, expected: PosterStageDecision.Eligibility) {
        #expect(PosterStageDecision.eligibility(sourcePixelWidth: width) == expected)
    }

    @Test func unknownWidthIsUnknown() {
        #expect(PosterStageDecision.eligibility(sourcePixelWidth: nil) == .unknown)
        #expect(PosterStageDecision.minimumStagePosterPixelWidth == 400)
    }

    /// Der tvOS-Vertrag der Detailvariante: Im Modus „Plakat" zweigeteilt, sonst Szenenbild — ohne Form, ohne
    /// Gerät. (iPhone und iPad entscheiden nach Fensterbreite: `DetailStageArrangementTests`.)
    @Test func tvDetailVariantContract() {
        #expect(PosterStageDecision.tvDetailVariant(style: .backdrop) == .backdropOnTop)
        #expect(PosterStageDecision.tvDetailVariant(style: .poster) == .programmheftSplit)
    }

    @Test func metaRowReservationAllFourCombinations() {
        #expect(PosterStageDecision.reservesMetaRow(isXtream: false, enrichmentActive: false) == false)
        #expect(PosterStageDecision.reservesMetaRow(isXtream: true, enrichmentActive: false))
        #expect(PosterStageDecision.reservesMetaRow(isXtream: false, enrichmentActive: true))
        #expect(PosterStageDecision.reservesMetaRow(isXtream: true, enrichmentActive: true))
    }

    @Test func selectionPrefersEligibleAndKeepsOrder() {
        let selection = PosterStageDecision.selectStageTitles(from: [
            Candidate(id: "a", sourcePixelWidth: 300), Candidate(id: "b", sourcePixelWidth: 500),
            Candidate(id: "c", sourcePixelWidth: nil), Candidate(id: "d", sourcePixelWidth: 400)
        ])
        #expect(selection.ids == ["b", "d"])
        #expect(!selection.isRelaxed)
    }

    @Test func selectionRelaxesWhenNoneReachesTheLimit() {
        let selection = PosterStageDecision.selectStageTitles(from: [
            Candidate(id: "a", sourcePixelWidth: 300), Candidate(id: "b", sourcePixelWidth: nil),
            Candidate(id: "c", sourcePixelWidth: 399)
        ])
        #expect(selection.ids == ["a", "b", "c"])
        #expect(selection.isRelaxed)
    }

    @Test func selectionOfNothingIsEmptyAndNotRelaxed() {
        let selection = PosterStageDecision.selectStageTitles(from: [Candidate]())
        #expect(selection.ids.isEmpty)
        #expect(!selection.isRelaxed)
    }

    @Test func posterStageHeightDependsOnWidthOnly() {
        for form in Self.forms {
            let layout = HeroStageLayout.posterStage(form: form, containerWidth: 400)
            #expect(layout.imageHeight == 600)
            #expect(layout.captionHeight == 0)
            #expect(layout.stageHeight == 600)
        }
        #expect(HeroStageLayout.posterStage(form: .compact, containerWidth: 390).imageHeight == 585)
        #expect(HeroStageLayout.posterStage(form: .compact, containerWidth: -5).stageHeight == 0)
    }

    @Test func existingLayoutsStayUnchanged() {
        let layout = HeroStageLayout.fixedImage(form: .compact, dynamicTypeSize: .large)
        #expect(layout.imageHeight == 460)
        #expect(layout.captionHeight == 80)
    }
}
