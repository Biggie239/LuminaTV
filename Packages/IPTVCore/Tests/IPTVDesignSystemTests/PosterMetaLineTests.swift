import Testing
@testable import IPTVDesignSystem

/// DES-0012 — die Meta-Zeile unter dem Plakat zeigt nie einen hängenden Trenner.
@Suite struct PosterMetaLineTests {
    @Test func joinsBothPartsWithSeparator() {
        #expect(PosterMetaLine.text(parts: ["Drama", "2024"]) == "Drama · 2024")
    }

    @Test func dropsEmptyYear() {
        #expect(PosterMetaLine.text(parts: ["Filme", ""]) == "Filme")
    }

    @Test func dropsEmptyGenre() {
        #expect(PosterMetaLine.text(parts: ["", "2024"]) == "2024")
    }

    @Test func dropsNilAndWhitespaceOnlyParts() {
        #expect(PosterMetaLine.text(parts: ["Jetzt", nil]) == "Jetzt")
        #expect(PosterMetaLine.text(parts: ["Jetzt", "  "]) == "Jetzt")
    }

    @Test func returnsNilWithoutAnyText() {
        #expect(PosterMetaLine.text(parts: ["", nil, " "]) == nil)
        #expect(PosterMetaLine.text(parts: []) == nil)
    }

    @Test func liveLineKeepsAirTime() {
        #expect(PosterMetaLine.text(parts: ["Jetzt", "20:15"]) == "Jetzt · 20:15")
    }
}
