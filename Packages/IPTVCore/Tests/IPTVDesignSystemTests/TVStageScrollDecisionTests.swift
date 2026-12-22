import CoreGraphics
import Testing
@testable import IPTVDesignSystem

@Suite("TVStageScrollDecision")
struct TVStageScrollDecisionTests {
    @Test("Rückholung gilt, außer bei Einstieg unter der Bühne vor dem ersten Verlassen")
    func keepsStageAtTop() {
        #expect(TVStageScrollDecision.keepsStageAtTop(startsBelowStage: false, hasLeftStage: false))
        #expect(!TVStageScrollDecision.keepsStageAtTop(startsBelowStage: true, hasLeftStage: false))
        #expect(TVStageScrollDecision.keepsStageAtTop(startsBelowStage: true, hasLeftStage: true))
    }

    @Test("Sofortiger Sprung nur bei Fokus in der Bühne und hochgerückter Seite")
    func snapInstantly() {
        func snap(
            _ minY: CGFloat, focus: Bool = true, returning: Bool = false, keeps: Bool = true
        ) -> Bool {
            TVStageScrollDecision.shouldSnapInstantly(
                minY: minY, hasFocus: focus, isReturningToTop: returning, keepsStageAtTop: keeps
            )
        }
        #expect(snap(-150))
        #expect(!snap(-1))
        #expect(!snap(0))
        #expect(!snap(-150, focus: false))
        #expect(!snap(-150, returning: true))
        #expect(!snap(-150, keeps: false))
    }

    @Test("Animierte Rückkehr nur, wenn die Seite nicht oben steht und erlaubt ist")
    func scrollBackAnimated() {
        #expect(TVStageScrollDecision.shouldScrollBackAnimated(isAtTop: false, keepsStageAtTop: true))
        #expect(!TVStageScrollDecision.shouldScrollBackAnimated(isAtTop: true, keepsStageAtTop: true))
        #expect(!TVStageScrollDecision.shouldScrollBackAnimated(isAtTop: false, keepsStageAtTop: false))
    }

    @Test("Rückkehr gilt ab minY >= -1 als beendet")
    func backAtTop() {
        #expect(TVStageScrollDecision.isBackAtTop(minY: -1))
        #expect(!TVStageScrollDecision.isBackAtTop(minY: -1.5))
    }
}
