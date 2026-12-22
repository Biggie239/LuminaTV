import Testing
@testable import IPTVModels

/// Präfixsprache eines Katalognamens (B-923): Sie wird genau dann gemeldet, wenn `cleaned`
/// das führende Kürzel abgeschnitten hat und es eine Sprache ist.
@Suite struct TitleSanitizerPrefixLanguageTests {

    @Test(arguments: [
        ("DE - Zurück in die Zukunft", "DE"),
        ("DE | Titel", "DE"),
        ("| EN | Titel", "EN"),
        ("|FR| Titel", "FR"),
        ("TR|Titel", "TR"),
        ("[DE] Titel", "DE"),
        ("(GER) Titel", "DE"),
        ("DE: Titel", "DE"),
        ("IT - Titel", "IT"),
        ("ITA - Titel", "IT"),
        ("US - Titel", "EN"),
        ("4K-DE - Titel", "DE"),
        ("DE-BLURAY-DV - Titel", "DE"),
        ("[Multi-Sub] [PL] Titel", "PL"),
    ])
    func fuehrendeFormenMelden(titel: String, erwartet: String) {
        #expect(TitleSanitizer.prefixLanguageCode(titel) == erwartet)
    }

    @Test(arguments: [
        "NF - Under Paris", "D+ - Titel", "PRIME | Titel", "4K-NF - Titel",
        "Titel DE", "Der Pate (DE)", "Titel", "", "DE-EN - Titel", "THE - Titel",
    ])
    func keineSprache(titel: String) {
        #expect(TitleSanitizer.prefixLanguageCode(titel) == nil)
    }

    @Test func nichtFuehrendesTagIstKeinPraefix() {
        // Das führende Wort ist ein Titelwort; das spätere Tag ändert die Präfixsprache nicht.
        #expect(TitleSanitizer.prefixLanguageCode("Avatar | DE | Titel") == nil)
        #expect(TitleSanitizer.prefixLanguageCode("VOD DE ab 2000") == nil)
    }

    /// Gemeldete Sprache ⇒ `cleaned` hat das Kürzel tatsächlich abgeschnitten.
    @Test(arguments: [
        "DE - Zurück in die Zukunft", "| EN | Titel", "TR|Titel", "[DE] Titel", "4K-DE - Titel", "IT - Titel",
    ])
    func gemeldeteSpracheHeisstAbgeschnitten(titel: String) {
        #expect(TitleSanitizer.prefixLanguageCode(titel) != nil)
        let bereinigt = TitleSanitizer.cleaned(titel)
        #expect(bereinigt.split(separator: " ").first.map(String.init) != titel.split(separator: " ").first.map(String.init))
    }

    @Test func strippingLeadingTagMeldetRohesKuerzel() {
        #expect(TitleSanitizer.strippingLeadingTag(["GER", "-", "X"]).language == "GER")
        #expect(TitleSanitizer.strippingLeadingTag(["NF", "-", "X"]).language == nil)
        #expect(TitleSanitizer.strippingLeadingTag(["X", "Y"]).language == nil)
        #expect(TitleSanitizer.strippingLeadingTag(["4K-DE", "-", "X"]).language == "DE")
    }

    @Test func bestehendeErgebnisseBleibenGleich() {
        #expect(TitleSanitizer.cleaned("DE - Zero Fucks Given (2022)") == "Zero Fucks Given")
        #expect(TitleSanitizer.displayTitle("4K-DE - Avatar") == "Avatar 4K")
        #expect(TitleSanitizer.yearHint("DE - X (2022)") == 2022)
        #expect(TitleSanitizer.leadingLanguageCode("[GER] X") == "DE")
    }

    // MARK: - Führende Klammergruppe mit Sprache (B-923)

    @Test(arguments: [
        ("(GER DUB) Zurück in die Zukunft", "DE"),
        ("[GER DUB] Titel", "DE"),
        ("(DE DUB) 4K Titel", "DE"),
        ("  (ENG SUB) Titel", "EN"),
        ("[4K HDR] (GER DUB) Titel", "DE"),
        ("(GER DUB) [4K] Titel", "DE"),
        ("[GER DUB] (GER SUB) Titel", "DE"),
        // Nur der zusammenhängende führende Bereich zählt; ein Sprachhinweis hinter dem Titel ist kein Präfix.
        ("(GER DUB) Titel (ENG SUB)", "DE"),
    ])
    func fuehrendeKlammergruppeMeldetDieSprache(titel: String, erwartet: String) {
        #expect(TitleSanitizer.prefixLanguageCode(titel) == erwartet)
    }

    @Test(arguments: [
        "(DE/EN) Titel", "(DE EN) Titel", "[GER DUB] (ENG SUB) Titel", "(ENG SUB) [GER DUB] Titel",
        "Titel (GER DUB)", "Titel (GER DUB) Folge", "(4K HDR) Titel", "(Multi-Sub) Titel",
    ])
    func klammergruppeOhneEindeutigeFuehrendeSpracheMeldetNichts(titel: String) {
        #expect(TitleSanitizer.prefixLanguageCode(titel) == nil)
    }

    /// Suchtitel, Jahr und Klammertext ändern sich durch die Sprachermittlung nicht (Bytevergleich).
    @Test(arguments: [
        ("(GER DUB) Zurück in die Zukunft", " Zurück in die Zukunft", "Zurück in die Zukunft"),
        ("Titel (GER DUB) [4K] (1985)", "Titel   (1985)", "Titel"),
        ("(DE/EN) Titel", " Titel", "Titel"),
        ("[GER DUB] (ENG SUB) Titel", "  Titel", "Titel"),
        ("(ENG SUB) [GER DUB] Titel", "  Titel", "Titel"),
        ("[4K HDR] (GER DUB) Titel", "  Titel", "Titel"),
        ("(GER DUB) [4K] Titel", "  Titel", "Titel"),
        ("[DE] Titel", "[DE] Titel", "Titel"),
    ])
    func klammergruppeAendertKeinAnderesErgebnis(titel: String, text: String, suchtitel: String) {
        #expect(Array(TitleSanitizer.strippingTagBracketGroups(titel).utf8) == Array(text.utf8))
        #expect(Array(TitleSanitizer.cleaned(titel).utf8) == Array(suchtitel.utf8))
        #expect(TitleSanitizer.yearHint(titel) == (titel.contains("(1985)") ? 1985 : nil))
    }
}
