import Testing
import Foundation
@testable import IPTVSync

@Suite struct EPGRefreshPolicyTests {
    private let now = Date(timeIntervalSince1970: 1_000_000)

    @Test func neverRefreshedIsDue() {
        #expect(EPGRefreshPolicy.isDue(lastRefreshAt: nil, lastAttemptAt: nil, now: now))
    }

    @Test func refreshIsDueExactlyAtTheInterval() {
        let justDue = now.addingTimeInterval(-EPGRefreshPolicy.refreshInterval)
        let notYet = justDue.addingTimeInterval(1)
        #expect(EPGRefreshPolicy.isDue(lastRefreshAt: justDue, lastAttemptAt: nil, now: now))
        #expect(!EPGRefreshPolicy.isDue(lastRefreshAt: notYet, lastAttemptAt: nil, now: now))
    }

    @Test func recentAttemptBlocksEvenAWholeStaleProgramme() {
        let attempt = now.addingTimeInterval(-EPGRefreshPolicy.retryInterval + 1)
        #expect(!EPGRefreshPolicy.isDue(lastRefreshAt: nil, lastAttemptAt: attempt, now: now))
    }

    @Test func expiredAttemptAllowsANewOne() {
        let attempt = now.addingTimeInterval(-EPGRefreshPolicy.retryInterval)
        #expect(EPGRefreshPolicy.isDue(lastRefreshAt: nil, lastAttemptAt: attempt, now: now))
    }

    @Test func rolledBackClockIgnoresBothStamps() {
        let future = now.addingTimeInterval(60)
        #expect(EPGRefreshPolicy.isDue(lastRefreshAt: future, lastAttemptAt: future, now: now))
    }

    @Test func onlyUnmeteredNetworksMayDownload() {
        #expect(EPGRefreshPolicy.mayDownload(on: .unmetered))
        #expect(!EPGRefreshPolicy.mayDownload(on: .metered))
        #expect(!EPGRefreshPolicy.mayDownload(on: .constrained))
        #expect(!EPGRefreshPolicy.mayDownload(on: .offline))
    }
}
