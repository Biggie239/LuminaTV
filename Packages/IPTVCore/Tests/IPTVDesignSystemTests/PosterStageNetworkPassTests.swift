import Testing
@testable import IPTVDesignSystem

/// B-979: Durchgang 2 der Plakat-Bühne erweitert nur eine Bühne derselben Herkunft.
@Suite("PosterStageDecision — Durchgang 2 bei wechselnder Herkunft (B-979)")
struct PosterStageNetworkPassTests {
    private typealias Selection = PosterStageDecision.StageSelection<String>

    /// Der Befund: Durchgang 1 zeigte eine gelockerte Kategorie-Bühne, Durchgang 2 kennt jetzt ein breites
    /// Favoritenplakat. Die Lockerung der alten Bühne darf den Neuaufbau nicht verhindern.
    @Test func aRelaxedStageOfTheOtherOriginIsRebuiltFromTheConfirmedTitles() {
        let plan = PosterStageDecision.networkPass(
            sameOrigin: nil, wasRelaxed: true,
            refreshed: Selection(ids: ["fav-1"], isRelaxed: false), limit: 6, seed: 7
        )
        #expect(plan == .init(kept: [], additions: ["fav-1"], isRebuild: true))
    }

    /// Auch ohne Lockerung: Andere Herkunft heißt immer Neuaufbau, nie eine gemischte Bühne.
    @Test func anUnrelaxedStageOfTheOtherOriginIsAlsoRebuilt() {
        let plan = PosterStageDecision.networkPass(
            sameOrigin: nil, wasRelaxed: false,
            refreshed: Selection(ids: ["fav-1", "fav-2"], isRelaxed: true), limit: 6, seed: 7
        )
        #expect(plan.isRebuild)
        #expect(plan.kept.isEmpty)
        #expect(plan.additions == ["fav-1", "fav-2"])
    }

    /// Gleiche Herkunft: unverändert `extendStage` — gezeigte Titel bleiben, Zugänge nur bei ungelockerter Bühne.
    @Test func theSameOriginKeepsTheShownTitlesAndExtendsAsBefore() {
        let refreshed = Selection(ids: ["a", "b", "c"], isRelaxed: false)
        let plan = PosterStageDecision.networkPass(
            sameOrigin: ["a"], wasRelaxed: false, refreshed: refreshed, limit: 3, seed: 7
        )
        let expected = PosterStageDecision.extendStage(
            current: ["a"], wasRelaxed: false, refreshed: refreshed, limit: 3, seed: 7
        )
        #expect(!plan.isRebuild)
        #expect(plan.kept == ["a"])
        #expect(["a"] + plan.additions == expected)
        #expect(Set(plan.additions) == ["b", "c"])
    }

    /// Gleiche Herkunft und gelockert: die Bühne bleibt, wie sie steht (Bestandsregel).
    @Test func aRelaxedStageOfTheSameOriginStaysAsItIs() {
        let plan = PosterStageDecision.networkPass(
            sameOrigin: ["a"], wasRelaxed: true,
            refreshed: Selection(ids: ["a", "b"], isRelaxed: false), limit: 6, seed: 7
        )
        #expect(plan == .init(kept: ["a"], additions: [], isRebuild: false))
    }

    /// Eine leere Bühne (Durchgang 1 ohne Folie) wird neu gebaut — auch mit erstmals gefundenen, gelockerten
    /// Plakaten und auch dann, wenn ein alter Lockerungsstand anliegt.
    @Test(arguments: [false, true])
    func anEmptyStageIsRebuiltWithTheFirstFoundPosters(wasRelaxed: Bool) {
        let plan = PosterStageDecision.networkPass(
            sameOrigin: [], wasRelaxed: wasRelaxed,
            refreshed: Selection(ids: ["fav-1", "fav-2"], isRelaxed: true), limit: 6, seed: 7
        )
        #expect(plan == .init(kept: [], additions: ["fav-1", "fav-2"], isRebuild: true))
    }
}
