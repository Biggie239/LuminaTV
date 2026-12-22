import Testing
@testable import IPTVDesignSystem

/// B-972: Die Startanimation behält alle Schritte und läuft in 1,5 Sekunden ab.
@Suite struct SplashTimelineTests {
    @Test func alleSchritteErgebenDieGesamtdauer() {
        for steps in [SplashTimeline.phoneSteps, SplashTimeline.televisionSteps] {
            #expect(abs(steps.map(\.pause).reduce(0, +) - SplashTimeline.duration) < 0.001)
        }
    }

    @Test func dasVerhaeltnisDerSchritteBleibt() {
        #expect(abs(SplashTimeline.scaled(0.6) / SplashTimeline.scaled(0.2) - 3) < 0.001)
        #expect(SplashTimeline.scaled(0) == 0)
    }
}
