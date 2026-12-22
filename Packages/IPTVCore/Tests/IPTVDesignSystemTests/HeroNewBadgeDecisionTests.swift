import Testing
import Foundation
@testable import IPTVDesignSystem

/// B-462: „NEU"-Badge im Start-Hero — nur bei ehrlichem Provider-Datum (Xtream `added`),
/// jünger als 14 Tage. Kein Datum → kein Badge (M3U, Produktentscheid).
@Suite struct HeroNewBadgeDecisionTests {
    private let now = Date(timeIntervalSince1970: 1_752_624_000)

    @Test func recentAddedDateIsNew() {
        let thirteenDaysAgo = now.addingTimeInterval(-13 * 24 * 3600)
        #expect(HeroNewBadgeDecision.isNew(addedAt: thirteenDaysAgo, now: now))
    }

    @Test func oldAddedDateIsNotNew() {
        let fifteenDaysAgo = now.addingTimeInterval(-15 * 24 * 3600)
        #expect(!HeroNewBadgeDecision.isNew(addedAt: fifteenDaysAgo, now: now))
    }

    @Test func boundaryFourteenDaysIsNotNew() {
        let exactlyFourteen = now.addingTimeInterval(-14 * 24 * 3600)
        #expect(!HeroNewBadgeDecision.isNew(addedAt: exactlyFourteen, now: now))
    }

    @Test func missingDateIsNeverNew() {
        #expect(!HeroNewBadgeDecision.isNew(addedAt: nil, now: now))
    }

    @Test func slightlyFutureDateCountsAsNewButFarFutureDoesNot() {
        // Leichte Panel-Uhrabweichung toleriert; ein Datum weit in der Zukunft ist kein
        // ehrliches Signal (kaputtes Panel) — kein Badge.
        let oneHourAhead = now.addingTimeInterval(3600)
        #expect(HeroNewBadgeDecision.isNew(addedAt: oneHourAhead, now: now))
        // Grenzwert einschließlich: exakt 1 Tag voraus ist noch toleriert.
        let exactlyOneDayAhead = now.addingTimeInterval(24 * 3600)
        #expect(HeroNewBadgeDecision.isNew(addedAt: exactlyOneDayAhead, now: now))
        let oneMonthAhead = now.addingTimeInterval(30 * 24 * 3600)
        #expect(!HeroNewBadgeDecision.isNew(addedAt: oneMonthAhead, now: now))
    }
}
