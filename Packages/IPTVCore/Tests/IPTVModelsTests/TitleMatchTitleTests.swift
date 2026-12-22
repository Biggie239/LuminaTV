import Testing
@testable import IPTVModels

/// B-908, Regel 3.2.6: Vergleichstitel und Kennungsjahr. Alle Titel sind ausgedacht.
@Suite struct TitleMatchTitleTests {
    struct Case {
        let name: String
        let title: String
        let year: Int?

        init(_ name: String, _ title: String, _ year: Int?) {
            self.name = name
            self.title = title
            self.year = year
        }
    }

    /// (Anbietername, erwarteter Vergleichstitel, erwartetes Kennungsjahr)
    private static let cases: [Case] = [
        Case("DE - Zebra Street (2018)", "zebra street", 2018),
        Case("EN - Zebra Street (2018) (US)", "zebra street", 2018),
        Case("4K-DE - Proud Harbor (2026) (PL)", "proud harbor", 2026),
        Case("BLURAY-DE - Kleine Insel (2019)", "kleine insel", 2019),
        Case("NF - Nordlicht (2020)", "nordlicht", 2020),
        Case("DE - Kimchi Nächte (2024) (KR)", "kimchi nachte", 2024),
        Case("Mondtal (2007-2009)", "mondtal", 2007),
        Case("DE - Mondtal (2007–2009) (US)", "mondtal", 2007),
        Case("Mondtal (2007-)", "mondtal", 2007),
        Case("Wolkenreiter (2012) ANDY GARCIA", "wolkenreiter", 2012),
        Case("Sternstaub (2015) (MULTI SUB)", "sternstaub", 2015),
        Case("Eisenbahn (2020) (4K)", "eisenbahn", 2020),
        Case("Eisenbahn 4K (2020)", "eisenbahn", 2020),
        Case("Ohne Jahr", "ohne jahr", nil),
        Case("Tom & Jerry: Der Film (2021)", "tom jerry der film", 2021),
        Case("Café Société (2016)", "cafe societe", 2016),
        Case("Blade Runner 2049", "blade runner 2049", nil),
    ]

    @Test(arguments: cases)
    func vergleichstitelUndJahr(row: Case) {
        #expect(TitleSanitizer.matchTitle(row.name) == row.title)
        #expect(TitleSanitizer.identityYear(row.name) == row.year)
    }

    @Test func idempotent() {
        let names = Self.cases.map(\.name) + ["Foo-HD (2020)", "A.B.C", "   ", "((HD))"]
        for name in names {
            let once = TitleSanitizer.matchTitle(name)
            #expect(TitleSanitizer.matchTitle(once) == once, "\(name)")
        }
    }

    @Test func bestehendeFunktionenBleibenUnveraendert() {
        // Die Spanne gilt nur für die Kennung; `yearHint` und `cleaned` kennen sie weiterhin nicht.
        #expect(TitleSanitizer.yearHint("Mondtal (2007-2009)") == nil)
        #expect(TitleSanitizer.cleaned("Mondtal (2007-2009)") == "Mondtal (2007-2009)")
    }

    @Test func unplausiblesJahrZaehltNicht() {
        #expect(TitleSanitizer.identityYear("Zahl (1234)") == nil)
        #expect(TitleSanitizer.identityYear("Zahl (3000-3001)") == nil)
    }

    @Test func namensschluesselBrauchtJahrUndTitel() {
        #expect(TitleIdentity.nameKey(for: "DE - Zebra Street (2018)") == "zebra street|2018")
        #expect(TitleIdentity.nameKey(for: "Zebra Street") == nil)
        #expect(TitleIdentity.nameKey(for: "(2018)") == nil)
    }
    /// Die Spannen-Erkennung ist ein Zeichen-Scanner; dieselbe Sprache wie das frühere Muster.
    @Test(arguments: [
        ("Mondtal [2007 - ]", Optional(2007)), ("Mondtal (2007 — 2009)", 2007), ("DE - Mondtal (2007-2009)", 2007),
        ("Mondtal (2007-2009", nil), ("Mondtal (20071-2009)", nil), ("Mondtal (1800-1900)", nil),
        ("Mondtal (abc-2009) (2010-2012)", 2010), ("Mondtal (2007-200)", nil), ("Mondtal ( 2007-2009 )", 2007),
    ])
    func spannenScannerFolgtDemFrueherenMuster(name: String, expected: Int?) {
        #expect(TitleSanitizer.identityYear(name) == expected)
    }

    @Test func zweiSpannenWerdenBeideEntfernt() {
        #expect(TitleSanitizer.matchTitle("Mondtal (2001-2003) Teil (2004-2006)") == "mondtal teil")
    }
}
