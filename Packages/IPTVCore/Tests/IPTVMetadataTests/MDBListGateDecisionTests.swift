import Foundation
import Testing
@testable import IPTVMetadata

/// Die Entscheidung des MDBList-Zugangs als reine Funktion (B-909, Plan 5).
@Suite struct MDBListGateDecisionTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func inputs(
        _ kind: MDBListGateDecision.Kind = .title, _ configure: (inout MDBListGateDecision.Inputs) -> Void = { _ in }
    ) -> MDBListGateDecision.Inputs {
        var value = MDBListGateDecision.Inputs(kind: kind, now: now)
        configure(&value)
        return value
    }

    private func quota(remaining: Int, resetIn seconds: TimeInterval) -> MDBListQuota {
        MDBListQuota(limit: 1_000, remaining: remaining, resetAt: now.addingTimeInterval(seconds))
    }

    // MARK: - Titelabruf

    @Test func aCleanTitleCallIsAllowed() {
        #expect(MDBListGateDecision.denial(for: inputs()) == nil)
    }

    @Test func aRejectedKeyDeniesTitles() {
        #expect(MDBListGateDecision.denial(for: inputs { $0.isRejected = true }) == .keyRejected)
    }

    @Test func aRunningServerPauseDeniesTitlesWithItsEnd() {
        let denial = MDBListGateDecision.denial(for: inputs {
            $0.serverPauseRemaining = 120
            $0.serverPauseIsDaily = true
        })
        #expect(denial == .serverPause(until: now.addingTimeInterval(120), isDailyLimit: true))
    }

    @Test func anExpiredPauseDoesNotDeny() {
        #expect(MDBListGateDecision.denial(for: inputs { $0.serverPauseRemaining = 0 }) == nil)
    }

    @Test(arguments: [(299, false), (300, true), (301, true)])
    func theDeviceLimitStartsAt300(count: Int, denied: Bool) {
        let denial = MDBListGateDecision.denial(for: inputs { $0.dayCount = count })
        #expect(denial == (denied ? .deviceLimit : nil))
    }

    @Test(arguments: [(49, true), (50, false), (51, false), (0, true)])
    func theReserveStartsBelow50(remaining: Int, denied: Bool) {
        let reset = now.addingTimeInterval(3_600)
        let denial = MDBListGateDecision.denial(for: inputs { $0.quota = quota(remaining: remaining, resetIn: 3_600) })
        #expect(denial == (denied ? .reserve(until: reset) : nil))
    }

    @Test func aQuotaWhoseResetHasPassedIsIgnored() {
        #expect(MDBListGateDecision.denial(for: inputs { $0.quota = quota(remaining: 0, resetIn: -1) }) == nil)
        #expect(MDBListGateDecision.denial(for: inputs { $0.quota = quota(remaining: 0, resetIn: 0) }) == nil)
    }

    @Test func aTitleInFlightAndCooldownsDenyTitles() {
        #expect(MDBListGateDecision.denial(for: inputs { $0.titleInFlight = true }) == .titleInFlight)
        #expect(MDBListGateDecision.denial(for: inputs { $0.titleCooldownActive = true }) == .titleCooldown)
        #expect(MDBListGateDecision.denial(for: inputs { $0.generalCooldownActive = true }) == .generalCooldown)
    }

    // MARK: - Kontoabruf

    @Test func anAccountCallIgnoresLimitsReserveRejectionAndCooldowns() {
        let denial = MDBListGateDecision.denial(for: inputs(.account) {
            $0.isRejected = true
            $0.dayCount = 10_000
            $0.quota = quota(remaining: 0, resetIn: 3_600)
            $0.titleInFlight = true
            $0.titleCooldownActive = true
            $0.generalCooldownActive = true
        })
        #expect(denial == nil)
    }

    @Test func anAccountCallIsStillDeniedByARunningServerPause() {
        let denial = MDBListGateDecision.denial(for: inputs(.account) { $0.serverPauseRemaining = 30 })
        #expect(denial == .serverPause(until: now.addingTimeInterval(30), isDailyLimit: false))
    }

    // MARK: - Dauer einer Server-Pause

    @Test func retryAfterWinsOverTheResetHeader() {
        let quota = quota(remaining: 0, resetIn: 7_200)
        #expect(MDBListGateRules.serverPauseDuration(retryAfter: 90, resetAt: quota.resetAt, now: now) == 90)
    }

    @Test func theResetHeaderIsUsedWithoutRetryAfter() {
        let quota = quota(remaining: 0, resetIn: 7_200)
        #expect(MDBListGateRules.serverPauseDuration(retryAfter: nil, resetAt: quota.resetAt, now: now) == 7_200)
    }

    @Test func aPastResetFallsBackToFifteenMinutes() {
        let quota = quota(remaining: 0, resetIn: -5)
        #expect(MDBListGateRules.serverPauseDuration(retryAfter: nil, resetAt: quota.resetAt, now: now) == 900)
        #expect(MDBListGateRules.serverPauseDuration(retryAfter: nil, resetAt: nil, now: now) == 900)
    }

    @Test func aZeroOrNonFiniteRetryAfterCountsAsMissing() {
        #expect(MDBListGateRules.serverPauseDuration(retryAfter: 0, resetAt: nil, now: now) == 900)
        #expect(MDBListGateRules.serverPauseDuration(retryAfter: .infinity, resetAt: nil, now: now) == 900)
    }

    @Test func everyPauseIsCappedAt24HoursAndFiveMinutes() {
        let cap: TimeInterval = 24 * 3_600 + 300
        #expect(MDBListGateRules.serverPauseDuration(retryAfter: 10 * 86_400, resetAt: nil, now: now) == cap)
        #expect(MDBListGateRules.serverPauseDuration(
            retryAfter: nil, resetAt: quota(remaining: 0, resetIn: 30 * 86_400).resetAt, now: now
        ) == cap)
    }

    // MARK: - Kontingent zusammenführen

    @Test func theLaterResetWinsRegardlessOfOrder() {
        let early = quota(remaining: 10, resetIn: 100)
        let late = quota(remaining: 900, resetIn: 200)
        #expect(MDBListQuota.merged(early, late) == late)
        #expect(MDBListQuota.merged(late, early) == late)
    }

    @Test func theSmallerRemainingWinsAtTheSameReset() {
        let low = quota(remaining: 10, resetIn: 100)
        let high = quota(remaining: 900, resetIn: 100)
        #expect(MDBListQuota.merged(low, high) == low)
        #expect(MDBListQuota.merged(high, low) == low)
    }

    @Test func aMissingQuotaKeepsTheOther() {
        let value = quota(remaining: 10, resetIn: 100)
        #expect(MDBListQuota.merged(nil, value) == value)
        #expect(MDBListQuota.merged(value, nil) == value)
        #expect(MDBListQuota.merged(nil, nil) == nil)
    }

    // MARK: - Tageszähler

    @Test func theCounterRestartsOnlyWhenTodayIsLater() {
        let counter = MDBListDayCounter(day: 100, count: 299)
        #expect(counter.effectiveCount(on: 100) == 299)
        #expect(counter.effectiveCount(on: 101) == 0)
        #expect(counter.incremented(on: 101) == MDBListDayCounter(day: 101, count: 1))
        #expect(counter.incremented(on: 100) == MDBListDayCounter(day: 100, count: 300))
    }

    @Test func aCounterFromTheFutureStaysPut() {
        let counter = MDBListDayCounter(day: 200, count: 300)
        #expect(counter.effectiveCount(on: 100) == 300)
        #expect(counter.incremented(on: 100) == MDBListDayCounter(day: 200, count: 301))
    }

    @Test func theUTCDayChangesAtUTCMidnight() {
        let midnight = Date(timeIntervalSince1970: 86_400 * 20_000)
        #expect(MDBListDayCounter.utcDay(of: midnight.addingTimeInterval(-1)) == 19_999)
        #expect(MDBListDayCounter.utcDay(of: midnight) == 20_000)
    }
}
