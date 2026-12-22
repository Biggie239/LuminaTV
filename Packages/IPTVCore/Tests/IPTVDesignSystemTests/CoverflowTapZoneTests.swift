import CoreGraphics
import Testing
@testable import IPTVDesignSystem

@Suite struct CoverflowTapZoneTests {
    /// iPhone-Referenzbreite des Prototyps. Karte 186 pt, Mitte damit bei 201 pt.
    private let stageWidth: CGFloat = 402

    private func target(atX x: CGFloat, slideCount: Int = 5, activeIndex: Int = 0) -> CoverflowTapTarget {
        CoverflowTapZone.target(
            atX: x,
            stageWidth: stageWidth,
            slots: CoverflowStageGeometry.slots(
                slideCount: slideCount, activeIndex: activeIndex, metrics: .phone
            ),
            metrics: .phone
        )
    }

    @Test func tappingTheCentreOpensTheDetails() {
        #expect(target(atX: 201) == .openDetails)
        #expect(target(atX: 160) == .openDetails)
        #expect(target(atX: 240) == .openDetails)
    }

    @Test func tappingANeighbourJumpsToIt() {
        // Bei fünf Slides und aktivem Index 0 liegt Slide 1 rechts daneben, Slide 4 links.
        #expect(target(atX: 350) == .jump(slideIndex: 1))
        #expect(target(atX: 83) == .jump(slideIndex: 4))
    }

    @Test func tappingAnOuterCardJumpsToIt() {
        #expect(target(atX: 430) == .jump(slideIndex: 2))
        #expect(target(atX: 0) == .jump(slideIndex: 3))
    }

    @Test func overlappingCardsResolveInStackingOrder() {
        // 270 pt liegt sowohl in der aktiven Karte als auch im linken Rand des rechten Nachbarn.
        // Obenauf liegt die aktive — der Tipp muss die Detailseite öffnen, nicht springen.
        #expect(target(atX: 270) == .openDetails)
        // 380 pt liegt in Nachbar und äußerer Karte zugleich; der Nachbar deckt die äußere ab.
        #expect(target(atX: 380) == .jump(slideIndex: 1))
    }

    @Test func aParkedCardIsNeverHit() {
        // Sechs Slides: Slide 3 parkt unsichtbar auf der Bahn der rechten Außenkarte. Ein Tipp
        // dort muss die sichtbare Außenkarte treffen (Slide 2), nicht die geparkte darunter.
        #expect(target(atX: 430, slideCount: 6) == .jump(slideIndex: 2))
        #expect(target(atX: 397, slideCount: 6) == .jump(slideIndex: 2))
    }

    @Test func freeSpaceNextToASingleCardHitsNothing() {
        // Eine einzelne Karte deckt nur ihre eigene Breite ab; daneben ist die Bühne leer.
        #expect(target(atX: 201, slideCount: 1) == .openDetails)
        #expect(target(atX: 50, slideCount: 1) == .none)
        #expect(target(atX: 380, slideCount: 1) == .none)
    }

    @Test func cardEdgesBelongToTheirCard() {
        // Aktive Karte: 201 ± 93 pt.
        #expect(target(atX: 108) == .openDetails)
        #expect(target(atX: 294) == .openDetails)
        // Knapp daneben greift die darunterliegende Karte, nicht mehr die aktive.
        #expect(target(atX: 107) == .jump(slideIndex: 4))
        #expect(target(atX: 295) == .jump(slideIndex: 1))
    }

    @Test func anEmptyOrCollapsedStageHitsNothing() {
        #expect(target(atX: 201, slideCount: 0) == .none)
        #expect(CoverflowTapZone.target(
            atX: 0,
            stageWidth: 0,
            slots: CoverflowStageGeometry.slots(slideCount: 5, activeIndex: 0, metrics: .phone),
            metrics: .phone
        ) == .none)
    }

    @Test func theActiveCardIsAlwaysTheOneInTheMiddle() {
        // Egal welcher Index aktiv ist: Die Mitte öffnet immer dessen Detailseite.
        for active in 0..<5 {
            #expect(target(atX: 201, activeIndex: active) == .openDetails)
        }
    }
}
