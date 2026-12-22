import Testing
@testable import IPTVDesignSystem

/// Sichtbarkeit der Bühne und Fokusbarkeit des Rückweg-Ankers sind zwei Fragen.
/// Ein gemeinsames Flag hat den Anker genau dann abgeschaltet, wenn die Bühne wieder aufklappt.
@Suite struct CoverflowStagePresentationTests {
    @Test func expandedShowsStageAndHidesTheReturnGuide() {
        let phase = CoverflowStagePresentation.expanded
        #expect(phase.isStageVisible)
        #expect(!phase.isReturnGuideFocusable)
    }

    @Test func collapsingKeepsTheStageVisible() {
        let phase = CoverflowStagePresentation.collapsing
        #expect(phase.isStageVisible)
        #expect(!phase.isReturnGuideFocusable)
    }

    @Test func collapsedHidesTheStageAndEnablesTheReturnGuide() {
        let phase = CoverflowStagePresentation.collapsed
        #expect(!phase.isStageVisible)
        #expect(phase.isReturnGuideFocusable)
    }

    @Test func expandingShowsTheStageAndKeepsTheReturnGuide() {
        let phase = CoverflowStagePresentation.expanding
        #expect(phase.isStageVisible)
        #expect(phase.isReturnGuideFocusable)
    }

    @Test func downFromExpandedEntersCollapsing() {
        var phase = CoverflowStagePresentation.expanded
        phase.moveToContent()
        #expect(phase == .collapsing)
    }

    @Test func downIsIgnoredUnlessExpanded() {
        for start: CoverflowStagePresentation in [.collapsing, .collapsed, .expanding] {
            var phase = start
            phase.moveToContent()
            #expect(phase == start)
        }
    }

    @Test func anyContentFocusCompletesCollapse() {
        var phase = CoverflowStagePresentation.collapsing
        phase.contentBecameFocused()
        #expect(phase == .collapsed)
    }

    /// Eintritt von außen (Leiste, Sprachfilter) direkt auf eine Karte: Die Bühne klappt ein,
    /// obwohl der Weg über `moveToContent` nie lief.
    @Test func contentFocusWhileExpandedCollapsesTheStage() {
        var phase = CoverflowStagePresentation.expanded
        phase.contentBecameFocused()
        #expect(phase == .collapsed)
    }

    /// Die Bühne hat den Fokus nach dem Anker nie übernommen, runter springt auf eine Karte.
    @Test func contentFocusWhileExpandingCollapsesTheStage() {
        var phase = CoverflowStagePresentation.expanding
        phase.contentBecameFocused()
        #expect(phase == .collapsed)
    }

    @Test func contentFocusKeepsACollapsedStageCollapsed() {
        var phase = CoverflowStagePresentation.collapsed
        phase.contentBecameFocused()
        #expect(phase == .collapsed)
    }

    @Test func guideFocusFromCollapsedStartsExpanding() {
        var phase = CoverflowStagePresentation.collapsed
        phase.requestStage()
        #expect(phase == .expanding)
    }

    @Test func guideFocusIsIgnoredUnlessCollapsed() {
        for start: CoverflowStagePresentation in [.expanded, .collapsing, .expanding] {
            var phase = start
            phase.requestStage()
            #expect(phase == start)
        }
    }

    @Test func stageFocusFromExpandingCompletesRestore() {
        var phase = CoverflowStagePresentation.expanding
        phase.stageBecameFocused()
        #expect(phase == .expanded)
    }

    @Test func stageFocusIsIgnoredUnlessExpanding() {
        for start: CoverflowStagePresentation in [.expanded, .collapsing, .collapsed] {
            var phase = start
            phase.stageBecameFocused()
            #expect(phase == start)
        }
    }

    // MARK: - Fokus verlässt den Inhalt

    private typealias Owner = CoverflowStagePresentation.FocusOwner

    private let onCard = Owner(cardID: "a", isReturnGuideFocused: false, isStageFocused: false)
    private let onGuide = Owner(cardID: nil, isReturnGuideFocused: true, isStageFocused: false)
    private let onStage = Owner(cardID: nil, isReturnGuideFocused: false, isStageFocused: true)
    private let outside = Owner(cardID: nil, isReturnGuideFocused: false, isStageFocused: false)

    @Test func leavingCardsOutwardWhileCollapsedReopensTheStage() {
        var phase = CoverflowStagePresentation.collapsed
        let didReopen = phase.focusMoved(from: onCard, to: outside, isPresentingTarget: false)
        #expect(didReopen)
        #expect(phase == .expanded)
    }

    @Test func movingFromCardToGuideKeepsTheStageCollapsed() {
        var phase = CoverflowStagePresentation.collapsed
        let didReopen = phase.focusMoved(from: onCard, to: onGuide, isPresentingTarget: false)
        #expect(!didReopen)
        #expect(phase == .collapsed)
    }

    @Test func movingBetweenCardsKeepsTheStageCollapsed() {
        var phase = CoverflowStagePresentation.collapsed
        let next = Owner(cardID: "b", isReturnGuideFocused: false, isStageFocused: false)
        let didReopen = phase.focusMoved(from: onCard, to: next, isPresentingTarget: false)
        #expect(!didReopen)
        #expect(phase == .collapsed)
    }

    @Test func openingADetailPageIsNotLeavingOutward() {
        var phase = CoverflowStagePresentation.collapsed
        let didReopen = phase.focusMoved(from: onCard, to: outside, isPresentingTarget: true)
        #expect(!didReopen)
        #expect(phase == .collapsed)
    }

    @Test func onlyLeavingFromACardCountsAsLeavingOutward() {
        for old in [onGuide, onStage, outside] {
            var phase = CoverflowStagePresentation.collapsed
            let didReopen = phase.focusMoved(from: old, to: outside, isPresentingTarget: false)
        #expect(!didReopen)
            #expect(phase == .collapsed)
        }
    }

    @Test func leavingOutwardIsIgnoredUnlessCollapsed() {
        for start: CoverflowStagePresentation in [.expanded, .collapsing, .expanding] {
            var phase = start
            let didReopen = phase.focusMoved(from: onCard, to: outside, isPresentingTarget: false)
        #expect(!didReopen)
            #expect(phase == start)
        }
    }

    @Test func focusOwnerIsInsideContentForAnyTarget() {
        #expect(onCard.isInsideContent)
        #expect(onGuide.isInsideContent)
        #expect(onStage.isInsideContent)
        #expect(!outside.isInsideContent)
    }
}
