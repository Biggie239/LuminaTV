import CoreGraphics
import Testing
@testable import IPTVDesignSystem

@Suite struct HeroPageNavigationTests {
    @Test func clearHorizontalSwipesResolveTheirDirection() {
        #expect(HeroPageNavigation.direction(
            translation: CGSize(width: -80, height: 4),
            predictedEndTranslation: CGSize(width: -110, height: 5)
        ) == .next)
        #expect(HeroPageNavigation.direction(
            translation: CGSize(width: 80, height: -4),
            predictedEndTranslation: CGSize(width: 110, height: -5)
        ) == .previous)
    }

    @Test func movementBelowMinimumDistanceIsIgnored() {
        #expect(HeroPageNavigation.direction(
            translation: CGSize(width: 20, height: 2),
            predictedEndTranslation: CGSize(width: 40, height: 3)
        ) == nil)
    }

    @Test func verticalAndDiagonalMovementsAreIgnored() {
        #expect(HeroPageNavigation.direction(
            translation: CGSize(width: 30, height: 70),
            predictedEndTranslation: CGSize(width: 35, height: 100)
        ) == nil)
        #expect(HeroPageNavigation.direction(
            translation: CGSize(width: 80, height: 70),
            predictedEndTranslation: CGSize(width: 80, height: 70)
        ) == nil)
    }

    @Test func predictedEndTranslationRecognizesFastFlick() {
        #expect(HeroPageNavigation.direction(
            translation: CGSize(width: -20, height: 2),
            predictedEndTranslation: CGSize(width: -90, height: 5)
        ) == .next)
    }

    // B-915: Nur waagerecht überwiegende Bewegung startet die Bühnen-Geste; alles andere
    // gehört dem Seiten-Scrollen.
    @Test func dragBeginsOnlyForHorizontallyDominantMovement() {
        #expect(HeroPageNavigation.beginsHorizontalDrag(velocity: CGSize(width: -300, height: 40)))
        #expect(HeroPageNavigation.beginsHorizontalDrag(velocity: CGSize(width: 300, height: -40)))
        #expect(!HeroPageNavigation.beginsHorizontalDrag(velocity: CGSize(width: 20, height: -500)))
        #expect(!HeroPageNavigation.beginsHorizontalDrag(velocity: CGSize(width: 200, height: 200)))
        #expect(!HeroPageNavigation.beginsHorizontalDrag(velocity: .zero))
    }

    @Test func predictedEndTranslationProjectsVelocity() {
        let predicted = HeroPageNavigation.predictedEndTranslation(
            translation: CGSize(width: -20, height: 2),
            velocity: CGSize(width: -400, height: 8)
        )
        #expect(predicted == CGSize(width: -120, height: 4))
        // Ein schneller kurzer Wisch blättert über die Vorhersage.
        #expect(HeroPageNavigation.direction(
            translation: CGSize(width: -20, height: 2), predictedEndTranslation: predicted
        ) == .next)
    }

    @Test func destinationWrapsAtBothEnds() {
        #expect(HeroPageNavigation.destinationIndex(
            currentIndex: 2,
            itemCount: 3,
            direction: .next
        ) == 0)
        #expect(HeroPageNavigation.destinationIndex(
            currentIndex: 0,
            itemCount: 3,
            direction: .previous
        ) == 2)
    }

    @Test func destinationRejectsSmallCollectionsAndInvalidIndexes() {
        #expect(HeroPageNavigation.destinationIndex(
            currentIndex: 0,
            itemCount: 1,
            direction: .next
        ) == nil)
        #expect(HeroPageNavigation.destinationIndex(
            currentIndex: 3,
            itemCount: 3,
            direction: .next
        ) == nil)
    }
}
