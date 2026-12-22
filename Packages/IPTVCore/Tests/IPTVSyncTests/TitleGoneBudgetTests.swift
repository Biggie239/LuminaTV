import Testing
@testable import IPTVSync

/// B-908 G1a, Plan §30.r.11 GV7b und GV14 (Einheit): Das Budget einer Gone-Lesung bucht alles oder nichts, wirft ab dem ersten Abruf über
/// dem Deckel und lässt höchstens `singlePathCap` Kennungen auf den Einzelweg. Die Verwendung am echten Leser (Zählwerte, nie ein
/// Teilergebnis) prüfen `TitleFreeVersionScanTests` und `TitleFavoriteGoneCostTests`.
struct TitleGoneBudgetTests {
    @Test func derDeckelBuchtBisZurGrenzeUndWirftDarueber() throws {
        var budget = TitleGoneBudget(capacity: 3)
        try budget.charge(.versionBlock)
        try budget.charge(.anchorRound, count: 2)
        #expect(budget.spent == 3)
        #expect(throws: TitleGoneBudget.Exceeded(kind: .directoryBlock)) { try budget.charge(.directoryBlock) }
        #expect(budget.spent == 3, "ein abgelehnter Abruf wird nicht gebucht")
    }

    @Test func einBlockMitMehrAbrufenAlsRestBuchtNichts() throws {
        var budget = TitleGoneBudget(capacity: 5)
        try budget.charge(.anchorRound, count: 4)
        #expect(throws: TitleGoneBudget.Exceeded(kind: .anchorRound)) { try budget.charge(.anchorRound, count: 2) }
        #expect(budget.spent == 4, "alles oder nichts: kein Teil von zwei gebucht")
        try budget.charge(.anchorRound)
        #expect(budget.spent == 5)
    }

    @Test func derEinzelwegIstAufZwanzigKennungenBegrenzt() throws {
        var budget = TitleGoneBudget()
        for _ in 0..<TitleGoneBudget.singlePathCap { try budget.beginSinglePathKey() }
        #expect(TitleGoneBudget.singlePathCap == 20)
        #expect(throws: TitleGoneBudget.Exceeded(kind: .singlePath)) { try budget.beginSinglePathKey() }
        #expect(budget.singlePathKeys == 20)
    }

    @Test func derStandardDeckelIstDieKonstante() {
        #expect(TitleGoneBudget().capacity == TitleGoneBudget.limit)
    }
}
