import Testing
@testable import IPTVDesignSystem

@Suite struct CoverflowAutoAdvanceTests {
    private func baseConditions(slideCount: Int = 6) -> CoverflowAutoAdvance.Conditions {
        CoverflowAutoAdvance.Conditions(slideCount: slideCount)
    }

    @Test func anUndisturbedStageAdvances() {
        #expect(CoverflowAutoAdvance.shouldAdvance(baseConditions()))
    }

    @Test func everySingleReasonBlocksOnItsOwn() {
        // Negativliste: Jedes Feld kann nur ablehnen. Der Test zählt sie einzeln auf, damit ein
        // später ergänztes Feld nicht stillschweigend wirkungslos bleibt.
        var reduceMotion = baseConditions()
        reduceMotion.reduceMotion = true
        #expect(!CoverflowAutoAdvance.shouldAdvance(reduceMotion))

        var voiceOver = baseConditions()
        voiceOver.voiceOverRunning = true
        #expect(!CoverflowAutoAdvance.shouldAdvance(voiceOver))

        var focus = baseConditions()
        focus.focusInsideStage = true
        #expect(!CoverflowAutoAdvance.shouldAdvance(focus))

        var dialog = baseConditions()
        dialog.dialogPaused = true
        #expect(!CoverflowAutoAdvance.shouldAdvance(dialog))

        var drag = baseConditions()
        drag.horizontalDragActive = true
        #expect(!CoverflowAutoAdvance.shouldAdvance(drag))

        var hidden = baseConditions()
        hidden.stageHidden = true
        #expect(!CoverflowAutoAdvance.shouldAdvance(hidden))
    }

    @Test func nothingRotatesWithFewerThanTwoSlides() {
        #expect(!CoverflowAutoAdvance.shouldAdvance(baseConditions(slideCount: 0)))
        #expect(!CoverflowAutoAdvance.shouldAdvance(baseConditions(slideCount: 1)))
        #expect(CoverflowAutoAdvance.shouldAdvance(baseConditions(slideCount: 2)))
    }

    @Test func reducedMotionStopsTheRotationEvenWithoutAnyOtherReason() {
        // Nutzerentscheid 2026-09-06: „Bewegung reduzieren" schaltet die Automatik ab, statt sie
        // wie beim Vorgänger nur hart schneiden zu lassen.
        var conditions = baseConditions()
        conditions.reduceMotion = true
        #expect(!CoverflowAutoAdvance.shouldAdvance(conditions))
    }

    @Test func voiceOverStopsTheRotationSoTheSpokenTitleStaysTheTappedOne() {
        var conditions = baseConditions()
        conditions.voiceOverRunning = true
        #expect(!CoverflowAutoAdvance.shouldAdvance(conditions))
    }

    @Test func combinedReasonsStayBlocked() {
        var conditions = baseConditions()
        conditions.reduceMotion = true
        conditions.focusInsideStage = true
        conditions.horizontalDragActive = true
        #expect(!CoverflowAutoAdvance.shouldAdvance(conditions))
    }

    @Test func exhaustiveMatrixAllowsAdvancingOnlyWhenNothingObjects() {
        for mask in 0..<64 {
            var conditions = baseConditions()
            conditions.reduceMotion = mask & 1 != 0
            conditions.voiceOverRunning = mask & 2 != 0
            conditions.focusInsideStage = mask & 4 != 0
            conditions.dialogPaused = mask & 8 != 0
            conditions.horizontalDragActive = mask & 16 != 0
            conditions.stageHidden = mask & 32 != 0
            #expect(CoverflowAutoAdvance.shouldAdvance(conditions) == (mask == 0))
        }
    }

    @Test func timingMatchesThePrototype() {
        #expect(CoverflowAutoAdvance.dwell == .seconds(4))
        #expect(CoverflowAutoAdvance.transitionDuration == 0.8)
    }
}
