import Testing
@testable import IPTVSync

/// Tests für die reine Verlauf-Logik „Zuletzt gesucht" (B-460 Phase 5). Deckt Einfügen (vorn,
/// dedupliziert, gedeckelt), Entfernen und den Leerstring-Guard ab.
@Suite struct RecentSearchHistoryTests {
    @Test func insertsNewQueryAtFront() {
        let updated = RecentSearchHistory.adding("tatort", to: ["28 years later"])
        #expect(updated == ["tatort", "28 years later"])
    }

    @Test func movesExistingQueryToFrontInsteadOfDuplicating() {
        let updated = RecentSearchHistory.adding(
            "tatort", to: ["daniela katzenberger", "tatort", "bundesliga heute"]
        )
        #expect(updated == ["tatort", "daniela katzenberger", "bundesliga heute"])
    }

    @Test func dedupesCaseInsensitivelyButKeepsNewCasing() {
        let updated = RecentSearchHistory.adding("Tatort", to: ["tatort"])
        #expect(updated == ["Tatort"])
    }

    @Test func trimsWhitespaceBeforeInserting() {
        let updated = RecentSearchHistory.adding("  tatort  ", to: [])
        #expect(updated == ["tatort"])
    }

    @Test func ignoresBlankQuery() {
        let updated = RecentSearchHistory.adding("   ", to: ["tatort"])
        #expect(updated == ["tatort"])
    }

    @Test func capsAtLimitDroppingOldestFirst() {
        let history = ["a", "b", "c", "d", "e", "f", "g", "h"]
        let updated = RecentSearchHistory.adding("neu", to: history, limit: 8)
        #expect(updated == ["neu", "a", "b", "c", "d", "e", "f", "g"])
        #expect(updated.count == 8)
    }

    @Test func removesQueryCaseInsensitively() {
        let updated = RecentSearchHistory.removing("TATORT", from: ["tatort", "bundesliga heute"])
        #expect(updated == ["bundesliga heute"])
    }

    @Test func removingUnknownQueryLeavesHistoryUnchanged() {
        let updated = RecentSearchHistory.removing("unbekannt", from: ["tatort"])
        #expect(updated == ["tatort"])
    }
}
