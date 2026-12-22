import Foundation
import Testing
@testable import IPTVDesignSystem

@Suite struct HeroSessionRefreshTests {
    @Test func neverBackgroundedDoesNotReseed() {
        #expect(HeroSessionRefresh.shouldReseed(backgroundedAt: nil, now: Date(timeIntervalSince1970: 1000)) == false)
    }

    @Test func shortPauseDoesNotReseed() {
        let backgrounded = Date(timeIntervalSince1970: 1000)
        let now = backgrounded.addingTimeInterval(29 * 60)
        #expect(HeroSessionRefresh.shouldReseed(backgroundedAt: backgrounded, now: now) == false)
    }

    @Test func longPauseReseeds() {
        let backgrounded = Date(timeIntervalSince1970: 1000)
        let now = backgrounded.addingTimeInterval(31 * 60)
        #expect(HeroSessionRefresh.shouldReseed(backgroundedAt: backgrounded, now: now) == true)
    }

    @Test func exactThresholdReseeds() {
        let backgrounded = Date(timeIntervalSince1970: 1000)
        let now = backgrounded.addingTimeInterval(30 * 60)
        #expect(HeroSessionRefresh.shouldReseed(backgroundedAt: backgrounded, now: now) == true)
    }

    @Test func clockGoingBackwardsDoesNotReseed() {
        let backgrounded = Date(timeIntervalSince1970: 5000)
        let now = Date(timeIntervalSince1970: 1000)
        #expect(HeroSessionRefresh.shouldReseed(backgroundedAt: backgrounded, now: now) == false)
    }
}
