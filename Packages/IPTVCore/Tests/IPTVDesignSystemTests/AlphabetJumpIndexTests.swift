import Foundation
import Testing
@testable import IPTVDesignSystem

/// B-533 ② Task 4 (TDD, Step 1 — erst FAILING, dann grün machen): Kern-Logik der A–Z-
/// Sprungleiste. Die Sonde ist hier ein synthetisches, BEREITS in Bucket-Reihenfolge sortiertes
/// Namens-Array (`#` vor A…Z, dann A…Z aufsteigend) — exakt die Sortier-Annahme, die
/// `AlphabetJumpIndex` an seinen Aufrufer (paginierte `nameAsc`-Query) stellt, siehe Typ-Doku.
@Suite("AlphabetJumpIndex")
struct AlphabetJumpIndexTests {
    /// Zählt echte Sonden-Aufrufe (Cache-Treffer im Produktionscode zählen bewusst NICHT extra)
    /// — braucht einen Actor, da die Sonde `@Sendable` ist und aus `AlphabetJumpIndex.build`
    /// heraus wiederholt aufgerufen wird.
    private actor CallCounter {
        private(set) var count = 0
        func increment() { count += 1 }
    }

    private func makeProbe(
        names: [String], counter: CallCounter
    ) -> @Sendable (Int) async -> String? {
        { offset in
            await counter.increment()
            guard names.indices.contains(offset) else { return nil }
            return names[offset]
        }
    }

    @Test("Findet die erste Position je vorhandenem Anfangsbuchstaben")
    func findsFirstPositionPerLetter() async {
        let names = ["Alpha", "Apple", "Banana", "Banana2", "Banana3", "Cherry", "Zebra"]
        let letters = await AlphabetJumpIndex.build(
            totalCount: names.count, probe: makeProbe(names: names, counter: CallCounter())
        )
        #expect(letters.map(\.symbol) == ["A", "B", "C", "Z"])
        #expect(letters.map(\.offset) == [0, 2, 5, 6])
    }

    @Test("Fehlende Buchstaben tauchen nicht im Ergebnis auf")
    func skipsMissingLetters() async {
        let names = (0..<60).map { index -> String in
            if index < 20 { return "Alpha\(index)" }
            if index < 40 { return "Mango\(index)" }
            return "Zebra\(index)"
        }
        let letters = await AlphabetJumpIndex.build(
            totalCount: names.count, probe: makeProbe(names: names, counter: CallCounter())
        )
        #expect(letters.map(\.symbol) == ["A", "M", "Z"])
        #expect(letters.map(\.offset) == [0, 20, 40])
    }

    @Test("Eine einzelne Karte liefert genau einen Buchstaben an Offset 0")
    func singleElementList() async {
        let letters = await AlphabetJumpIndex.build(
            totalCount: 1, probe: makeProbe(names: ["Only Channel"], counter: CallCounter())
        )
        #expect(letters == [AlphabetJumpIndex.Letter(symbol: "O", offset: 0)])
    }

    @Test("Eine leere Liste liefert eine leere Sprungleiste ohne Sonden-Aufruf")
    func emptyList() async {
        let counter = CallCounter()
        let letters = await AlphabetJumpIndex.build(
            totalCount: 0, probe: makeProbe(names: [], counter: counter)
        )
        #expect(letters.isEmpty)
        #expect(await counter.count == 0)
    }

    @Test("Ziffern- und Symbol-Namen fallen in den #-Bucket vor A")
    func hashBucketForDigitsAndSymbols() async {
        let names = ["123 Kanal", "3sat", "9Live", "Alpha", "Beta"]
        let letters = await AlphabetJumpIndex.build(
            totalCount: names.count, probe: makeProbe(names: names, counter: CallCounter())
        )
        #expect(letters.map(\.symbol) == ["#", "A", "B"])
        #expect(letters.map(\.offset) == [0, 3, 4])
    }

    @Test("Akzentuierte lateinische Anfangsbuchstaben werden auf ihren Basisbuchstaben gefaltet")
    func foldsDiacriticsToBaseLetter() async {
        let names = ["Alpha", "Übungskanal"]
        let letters = await AlphabetJumpIndex.build(
            totalCount: names.count, probe: makeProbe(names: names, counter: CallCounter())
        )
        #expect(letters == [
            AlphabetJumpIndex.Letter(symbol: "A", offset: 0),
            AlphabetJumpIndex.Letter(symbol: "U", offset: 1)
        ])
    }

    @Test("Nicht-lateinische Anfangszeichen sortieren hinter Z und bekommen keinen Sprungpunkt")
    func nonLatinNamesSortAfterZWithoutJumpPoint() async {
        // B-724 (gemessen am 2026-08-27): Die Fixture folgt jetzt der ECHTEN Kollation der
        // Datenbank (`CatalogSortCollationTests`) — kyrillische Titel stehen HINTER den
        // lateinischen, nicht davor. Vorher stand hier die umgekehrte Reihenfolge mit dem
        // Hinweis, sie folge nur der Annahme des Algorithmus; genau diese Annahme war falsch und
        // verdeckte, dass der Schwanz Buchstaben vor sich kosten kann.
        let names = ["Alpha", "Beta", "Экран Раз"]
        let letters = await AlphabetJumpIndex.build(
            totalCount: names.count, probe: makeProbe(names: names, counter: CallCounter())
        )
        // Kein `#` für den hinteren Cluster (Nutzerentscheid) — aber A und B bleiben erhalten.
        #expect(letters == [
            AlphabetJumpIndex.Letter(symbol: "A", offset: 0),
            AlphabetJumpIndex.Letter(symbol: "B", offset: 1)
        ])
    }

    @Test("Sonden-Aufrufe bleiben innerhalb des dokumentierten O(26·log n)-Budgets")
    func probeCountStaysWithinDocumentedBudget() async {
        let total = 10_000
        let names = (0..<total).map { index -> String in
            let letterIndex = min(25, index * 26 / total)
            let letter = Character(UnicodeScalar(65 + letterIndex)!)
            return "\(letter)Channel\(String(format: "%05d", index))"
        }
        let counter = CallCounter()
        _ = await AlphabetJumpIndex.build(
            totalCount: total, probe: makeProbe(names: names, counter: counter)
        )
        let calls = await counter.count
        let budget = 26 * (Int(ceil(log2(Double(total)))) + 1)
        #expect(calls <= budget)
    }
}
