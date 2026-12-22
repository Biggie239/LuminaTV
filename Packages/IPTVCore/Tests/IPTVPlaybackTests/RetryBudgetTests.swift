import Foundation
import Testing
@testable import IPTVPlayback

/// B-930 D2-3b, Tabelle B: Budget (Abschnitt 5, G8).
@Suite("Neuansatz-Budget")
struct RetryBudgetTests {
    @Test("Deckel: drei Versuche, der vierte beginnt nicht")
    func capIsThree() {
        var budget = RetryBudget()
        #expect(RetryBudget.maxAttempts == PlaybackStallWatch.maxRecoveriesWithoutProgress)
        #expect([budget.consume(), budget.consume(), budget.consume()] == [true, true, true])
        #expect(budget.isExhausted)
        let result1 = budget.consume()
        #expect(!result1)
        #expect(budget.used == 3)
    }

    @Test("Fortschritt am Ort mit Ausgabebeleg setzt zurück; die Uhr allein nie")
    func resetNeedsLocationAndOutput() {
        var budget = RetryBudget()
        _ = budget.consume()
        budget.noteProgress(location: .seconds(100), outputGrew: true)
        #expect(budget.used == 1)
        // Weiter vorn, aber ohne Bild und Ton: kein Zurücksetzen (Uhr läuft bei stehenden Zählern).
        let result2 = budget.noteProgress(location: .seconds(110), outputGrew: false)
        #expect(!result2)
        #expect(budget.used == 1)
        // Ausgabe wächst, Ort steht: kein Zurücksetzen.
        let result3 = budget.noteProgress(location: .seconds(110.2), outputGrew: true)
        #expect(!result3)
        #expect(budget.used == 1)
        // Beides: zurück auf null.
        let result4 = budget.noteProgress(location: .seconds(120), outputGrew: true)
        #expect(result4)
        #expect(budget.used == 0)
    }

    @Test("Rücksprung nach dem Neuansatz und Erreichen derselben Stelle zählen nicht als Fortschritt")
    func sameSpotDoesNotReset() {
        var budget = RetryBudget()
        budget.noteProgress(location: .seconds(500), outputGrew: true)
        _ = budget.consume()
        budget.noteProgress(location: .seconds(100), outputGrew: true)
        budget.noteProgress(location: .seconds(499.8), outputGrew: true)
        #expect(budget.used == 1)
        #expect(budget.furthest == .seconds(500))
        budget.noteProgress(location: .seconds(501), outputGrew: true)
        #expect(budget.used == 0)
    }

    @Test("Nutzersprung setzt das Budget nicht zurück, nur die Marke; erst belegter Fortschritt danach")
    func userSeekDoesNotReset() {
        var budget = RetryBudget()
        _ = budget.consume()
        _ = budget.consume()
        budget.noteUserSeek(to: .seconds(3_000))
        #expect(budget.used == 2)
        #expect(budget.furthest == .seconds(3_000))
        // Landung am Ziel selbst ist kein Fortschritt über die Marke hinaus.
        let result5 = budget.noteProgress(location: .seconds(3_000.2), outputGrew: true)
        #expect(!result5)
        #expect(budget.used == 2)
        let result6 = budget.noteProgress(location: .seconds(3_005), outputGrew: true)
        #expect(result6)
        #expect(budget.used == 0)
    }

    @Test("Anteile (TS) werden eigenständig verglichen; verschiedene Arten sind nicht vergleichbar")
    func fractionsAndMixedKinds() {
        var budget = RetryBudget()
        budget.noteProgress(location: .fraction(0.40), outputGrew: true)
        _ = budget.consume()
        let result7 = budget.noteProgress(location: .fraction(0.402), outputGrew: true)
        #expect(!result7)
        let result8 = budget.noteProgress(location: .fraction(0.45), outputGrew: true)
        #expect(result8)
        _ = budget.consume()
        // Wechsel der Art setzt nichts zurück.
        let result9 = budget.noteProgress(location: .seconds(10), outputGrew: true)
        #expect(!result9)
        #expect(budget.used == 1)
        // Unbrauchbare Werte ändern nichts.
        let result10 = budget.noteProgress(location: .seconds(.nan), outputGrew: true)
        #expect(!result10)
        let result11 = budget.noteProgress(location: .fraction(-1), outputGrew: true)
        #expect(!result11)
        #expect(budget.used == 1)
    }

    @Test("reset vergisst alles")
    func resetForgets() {
        var budget = RetryBudget()
        _ = budget.consume()
        budget.noteUserSeek(to: .seconds(5))
        budget.reset()
        #expect(budget == RetryBudget())
    }
}
