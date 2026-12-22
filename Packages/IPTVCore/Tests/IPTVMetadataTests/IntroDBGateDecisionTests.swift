import Foundation
import IPTVModels
import Testing
@testable import IPTVMetadata

/// Die reine Zugangsentscheidung, Gültigkeiten, Pausenrechnung und Tageszähler (B-907, Plan 3.4).
@Suite struct IntroDBGateDecisionTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func inputs(_ edit: (inout IntroDBGateDecision.Inputs) -> Void = { _ in }) -> IntroDBGateDecision.Inputs {
        var value = IntroDBGateDecision.Inputs(now: now)
        edit(&value)
        return value
    }

    // MARK: - Konstanten

    @Test func theNumbersAreTheOnesOfThePlan() {
        #expect(IntroDBGateRules.dailyLimit == 100)
        #expect(IntroDBGateRules.maxConcurrent == 1)
        #expect(IntroDBGateRules.episodeErrorPause == 15 * 60)
        #expect(IntroDBGateRules.failuresBeforeGeneralPause == 3)
        #expect(IntroDBGateRules.generalErrorPause == 10 * 60)
        #expect(IntroDBGateRules.unspecifiedRateLimitPause == 15 * 60)
        #expect(IntroDBGateRules.pauseCap == 24 * 60 * 60)
        #expect(IntroDBGateRules.rowLimit == 5_000)
        #expect(IntroDBGateRules.maxRowAge == 365 * 24 * 60 * 60)
        #expect(IntroDBFreshness.foundMaxAge == 30 * 24 * 60 * 60)
        #expect(IntroDBFreshness.notFoundMaxAge == 7 * 24 * 60 * 60)
        #expect(IntroDBFreshness.invalidMaxAge == 24 * 60 * 60)
    }

    // MARK: - Entscheidung

    @Test func aPlainRequestIsAllowed() {
        #expect(IntroDBGateDecision.denial(for: inputs()) == nil)
    }

    @Test func theSwitchOffDeniesFirst() {
        let denial = IntroDBGateDecision.denial(for: inputs {
            $0.isEnabled = false
            $0.isOnline = false
            $0.dayCount = 1_000
        })
        #expect(denial == .disabled)
    }

    @Test func offlineDeniesBeforeAnyPause() {
        #expect(IntroDBGateDecision.denial(for: inputs { $0.isOnline = false; $0.dayCount = 1_000 }) == .offline)
    }

    @Test func aServerPauseDeniesUntilItsEnd() {
        let denial = IntroDBGateDecision.denial(for: inputs { $0.serverPauseRemaining = 120 })
        #expect(denial == .serverPause(until: now.addingTimeInterval(120)))
        #expect(IntroDBGateDecision.denial(for: inputs { $0.serverPauseRemaining = 0 }) == nil)
    }

    @Test func theDailyLimitIsReachedAtHundred() {
        #expect(IntroDBGateDecision.denial(for: inputs { $0.dayCount = 99 }) == nil)
        #expect(IntroDBGateDecision.denial(for: inputs { $0.dayCount = 100 }) == .deviceLimit)
    }

    @Test func cooldownsAndConcurrencyDeny() {
        #expect(IntroDBGateDecision.denial(for: inputs { $0.generalCooldownActive = true }) == .generalCooldown)
        #expect(IntroDBGateDecision.denial(for: inputs { $0.episodeCooldownActive = true }) == .episodeCooldown)
        #expect(IntroDBGateDecision.denial(for: inputs { $0.fetchesRunning = 1 }) == .busy)
        #expect(IntroDBGateDecision.denial(for: inputs { $0.fetchesRunning = 0 }) == nil)
    }

    // MARK: - Gültigkeiten

    @Test func freshnessPerKind() {
        let day: TimeInterval = 24 * 60 * 60
        func fresh(_ kind: EpisodeSegmentsResultKind, ageDays: Double) -> Bool {
            IntroDBFreshness.isFresh(kind: kind, fetchedAt: now.addingTimeInterval(-ageDays * day), now: now)
        }
        #expect(fresh(.found, ageDays: 29.9))
        #expect(!fresh(.found, ageDays: 30))
        #expect(fresh(.notFound, ageDays: 6.9))
        #expect(!fresh(.notFound, ageDays: 7))
        #expect(fresh(.invalid, ageDays: 0.9))
        #expect(!fresh(.invalid, ageDays: 1))
    }

    @Test func aFetchTimeInTheFutureIsNeverFresh() {
        #expect(!IntroDBFreshness.isFresh(kind: .found, fetchedAt: now.addingTimeInterval(60), now: now))
    }

    // MARK: - Server-Pause

    @Test func theServerPauseDurationFollowsRetryAfterWithFallbackAndCap() {
        #expect(IntroDBGateRules.serverPauseDuration(retryAfter: 120) == 120)
        #expect(IntroDBGateRules.serverPauseDuration(retryAfter: nil) == 15 * 60)
        #expect(IntroDBGateRules.serverPauseDuration(retryAfter: 0) == 15 * 60)
        #expect(IntroDBGateRules.serverPauseDuration(retryAfter: -5) == 15 * 60)
        #expect(IntroDBGateRules.serverPauseDuration(retryAfter: .nan) == 15 * 60)
        #expect(IntroDBGateRules.serverPauseDuration(retryAfter: 10 * 86_400) == 86_400)
    }

    @Test func aStoredPauseRunsOnWallClockAndTheCapHolds() {
        let pause = IntroDBServerPause(until: now.addingTimeInterval(600), setAt: now)
        #expect(pause.remaining(now: now) == 600)
        #expect(pause.remaining(now: now.addingTimeInterval(599)) == 1)
        #expect(pause.remaining(now: now.addingTimeInterval(600)) == nil)
        // Uhr zurückgestellt: Die ursprüngliche Dauer läuft ab jetzt neu.
        #expect(pause.remaining(now: now.addingTimeInterval(-3_600)) == 600)
        // Ein manipulierter Zustand überschreitet den Deckel nicht.
        let huge = IntroDBServerPause(until: now.addingTimeInterval(30 * 86_400), setAt: now)
        #expect(huge.remaining(now: now) == IntroDBGateRules.pauseCap)
    }

    // MARK: - Tageszähler

    @Test func theDayCounterRestartsOnTheNextUTCDay() {
        let counter = IntroDBDayCounter(day: 20_000, count: 99)
        #expect(counter.effectiveCount(on: 20_000) == 99)
        #expect(counter.effectiveCount(on: 20_001) == 0)
        #expect(counter.incremented(on: 20_000) == IntroDBDayCounter(day: 20_000, count: 100))
        #expect(counter.incremented(on: 20_001) == IntroDBDayCounter(day: 20_001, count: 1))
        // Uhr zurückgestellt: Der Zähler bleibt stehen.
        #expect(counter.effectiveCount(on: 19_999) == 99)
    }

    @Test func theUTCDayChangesAtMidnightUTC() {
        let lastSecond = Date(timeIntervalSince1970: 86_400 * 20_000 - 1)
        let firstSecond = Date(timeIntervalSince1970: 86_400 * 20_000)
        #expect(IntroDBDayCounter.utcDay(of: lastSecond) == 19_999)
        #expect(IntroDBDayCounter.utcDay(of: firstSecond) == 20_000)
    }

    @Test func theDefaultsKeysAreFixed() {
        #expect(IntroDBDayCounter.key == "introdbDayCounter")
        #expect(IntroDBServerPause.key == "introdbServerPause")
    }
}
