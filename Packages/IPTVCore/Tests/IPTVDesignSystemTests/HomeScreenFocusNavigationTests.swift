import Testing
@testable import IPTVDesignSystem

@Suite struct HomeScreenFocusNavigationTests {
    /// Typische Startseite: Bühne, drei Reihen (Weiterschauen, Trend, Entdecken), Anpassen-Knopf.
    /// Die horizontale Posterposition ist bewusst kein Parameter — sie darf den Wechsel nicht
    /// entscheiden (B-804).
    private let typical = HomeScreenFocusNavigation.bands(
        hasHero: true,
        railCount: 3,
        hasCustomize: true
    )

    @Test func aRailIsExactlyOnePosterBand() {
        // B-965: Die Überschrift ist kein eigenes Band mehr, auch nicht bei Reihen mit Übersicht.
        let bands = HomeScreenFocusNavigation.bands(hasHero: false, railCount: 1, hasCustomize: false)
        #expect(bands == [.railPosters(0)])
    }

    @Test func typicalHomeStacksHeroRailsAndCustomizeTopToBottom() {
        #expect(typical == [
            .hero,
            .railPosters(0),
            .railPosters(1),
            .railPosters(2),
            .customize,
        ])
    }

    @Test func upFromTheFirstRailReachesTheHero() {
        #expect(
            HomeScreenFocusNavigation.neighbor(of: .railPosters(0), direction: .up, in: typical)
                == .hero
        )
    }

    @Test func upAndDownStepDirectlyFromPostersToPosters() {
        // B-965: wie in der Apple-TV-App — kein Zwischenhalt auf einer Überschrift.
        #expect(
            HomeScreenFocusNavigation.neighbor(of: .railPosters(1), direction: .up, in: typical)
                == .railPosters(0)
        )
        #expect(
            HomeScreenFocusNavigation.neighbor(of: .railPosters(1), direction: .down, in: typical)
                == .railPosters(2)
        )
    }

    @Test func theHeroMovesDownToTheFirstRailAndTheLastRailToCustomize() {
        #expect(
            HomeScreenFocusNavigation.neighbor(of: .hero, direction: .down, in: typical)
                == .railPosters(0)
        )
        #expect(
            HomeScreenFocusNavigation.neighbor(of: .railPosters(2), direction: .down, in: typical)
                == .customize
        )
    }

    @Test func theEndsOfThePageHaveNoFurtherBand() {
        #expect(HomeScreenFocusNavigation.neighbor(of: .hero, direction: .up, in: typical) == nil)
        #expect(
            HomeScreenFocusNavigation.neighbor(of: .customize, direction: .down, in: typical) == nil
        )
    }

    @Test func aBandUnknownToThePageHasNoNeighbor() {
        #expect(
            HomeScreenFocusNavigation.neighbor(of: .railPosters(9), direction: .up, in: typical) == nil
        )
    }

    @Test func aPageWithoutRailsStillConnectsHeroAndCustomize() {
        let bands = HomeScreenFocusNavigation.bands(hasHero: true, railCount: 0, hasCustomize: true)
        #expect(bands == [.hero, .customize])
        #expect(
            HomeScreenFocusNavigation.neighbor(of: .hero, direction: .down, in: bands) == .customize
        )
    }
}
