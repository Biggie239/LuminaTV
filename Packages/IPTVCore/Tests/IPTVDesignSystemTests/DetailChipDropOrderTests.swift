import Testing
@testable import IPTVDesignSystem

/// B-839 — Wegfall-Reihenfolge der Meta-Chips (iPhone, iPad und Apple TV nutzen dieselbe):
/// zuerst Genre, dann Laufzeit, dann Jahr; Bewertung und Altersfreigabe bleiben immer.
@Suite struct DetailChipDropOrderTests {
    private let all = ["rating", "year", "runtime", "age", "genre"]

    private func dropping(_ count: Int, from chips: [String]? = nil) -> [String] {
        DetailChipDropOrder.dropping(count, from: chips ?? all, id: { $0 })
    }

    @Test func dropsGenreThenRuntimeThenYear() {
        #expect(dropping(0) == ["rating", "year", "runtime", "age", "genre"])
        #expect(dropping(1) == ["rating", "year", "runtime", "age"])
        #expect(dropping(2) == ["rating", "year", "age"])
        #expect(dropping(3) == ["rating", "age"])
    }

    @Test func ratingAndAgeNeverDrop() {
        for count in 0...10 {
            let kept = dropping(count)
            #expect(kept.contains("rating"))
            #expect(kept.contains("age"))
        }
    }

    @Test func missingChipsLetTheRestMoveUpInOrder() {
        // Kein Genre: der erste Schritt entfernt nichts, der zweite die Laufzeit.
        let noGenre = ["rating", "year", "runtime", "age"]
        #expect(dropping(1, from: noGenre) == noGenre)
        #expect(dropping(2, from: noGenre) == ["rating", "year", "age"])
    }
}
