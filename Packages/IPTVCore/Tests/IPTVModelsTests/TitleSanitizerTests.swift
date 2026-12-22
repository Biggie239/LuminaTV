import Testing
@testable import IPTVModels

@Suite("TitleSanitizer.cleaned()")
struct TitleSanitizerCleanedTests {
    @Test(
        "Typische Provider-Titel-Varianten",
        arguments: [
            ("| EN | The Matrix", "The Matrix"),
            ("DE: Der Pate", "Der Pate"),
            ("[DE] Inception", "Inception"),
            ("(GER) Titanic", "Titanic"),
            ("The Matrix 4K", "The Matrix"),
            ("The Matrix UHD", "The Matrix"),
            ("The Matrix HD", "The Matrix"),
            ("The Matrix (HEVC)", "The Matrix"),
            ("The Matrix [MULTI]", "The Matrix"),
            ("FR: Le Fabuleux Destin d'Amélie Poulain", "Le Fabuleux Destin d'Amélie Poulain"),
            ("The Matrix 4K HEVC MULTI", "The Matrix"),
            ("Titel (2019)", "Titel"),
        ] as [(String, String)]
    )
    func cleansKnownProviderTagVariants(input: String, expected: String) {
        #expect(TitleSanitizer.cleaned(input) == expected)
    }

    @Test func isIdempotent() {
        let inputs = [
            "| EN | The Matrix 4K",
            "[DE] Inception (HEVC)",
            "Titel (2019)",
            "Ganz normaler Titel ohne Tags",
        ]
        for input in inputs {
            let once = TitleSanitizer.cleaned(input)
            let twice = TitleSanitizer.cleaned(once)
            #expect(once == twice, "cleaned() sollte auf bereits bereinigtem Titel stabil bleiben: \(once) != \(twice)")
        }
    }

    @Test func emptyStringStaysEmpty() {
        #expect(TitleSanitizer.cleaned("") == "")
    }

    @Test func plainTitleWithoutTagsIsUnchanged() {
        #expect(TitleSanitizer.cleaned("Der Herr der Ringe") == "Der Herr der Ringe")
    }

    @Test func shortWordEndingInColonIsNotMistakenForLanguageTag() {
        // "Teil" hat 4 Buchstaben — außerhalb des 2–3-Zeichen-Fensters für Sprach-Kürzel, bleibt stehen.
        #expect(TitleSanitizer.cleaned("Teil: Zwei") == "Teil: Zwei")
    }
}

@Suite("TitleSanitizer.yearHint()")
struct TitleSanitizerYearHintTests {
    @Test func extractsYearFromTrailingParenthesis() {
        #expect(TitleSanitizer.yearHint("Titel (2019)") == 2019)
    }

    @Test func extractsYearAfterQualityTagRemovalIsStillFindableOnRawTitle() {
        #expect(TitleSanitizer.yearHint("The Matrix 4K (1999)") == 1999)
    }

    @Test func returnsNilWithoutTrailingYear() {
        #expect(TitleSanitizer.yearHint("Der Herr der Ringe") == nil)
    }

    @Test func returnsNilForNonYearParenthesis() {
        #expect(TitleSanitizer.yearHint("The Matrix (HEVC)") == nil)
    }

    @Test func returnsNilForEmptyString() {
        #expect(TitleSanitizer.yearHint("") == nil)
    }

    @Test func doppelpunktTitelBleibenErhalten() {
        // Legitime Titel mit Doppelpunkt sind KEINE Sprach-Tags:
        // nur versale Whitelist-Kürzel werden gestrippt.
        #expect(TitleSanitizer.cleaned("It: Chapter Two") == "It: Chapter Two")
        #expect(TitleSanitizer.cleaned("De: Film") == "De: Film")          // nicht versal
        #expect(TitleSanitizer.cleaned("XY: Fall") == "XY: Fall")          // versal, aber kein Sprach-Kürzel
        #expect(TitleSanitizer.cleaned("DE: Der Film") == "Der Film")      // echtes Tag strippt weiter
    }

    @Test func jahrVorNachgestelltenQualitaetsTags() {
        // Das Jahr muss auch dann gefunden werden, wenn Qualitäts-Tags
        // dahinter stehen — sonst sucht der TMDB-Fallback ohne Jahr und trifft Remakes.
        #expect(TitleSanitizer.yearHint("Movie (2019) 4K") == 2019)
        #expect(TitleSanitizer.yearHint("[DE] Movie (2019) FHD") == 2019)
        #expect(TitleSanitizer.yearHint("Movie 4K") == nil)
        #expect(TitleSanitizer.cleaned("Movie (2019) 4K") == "Movie")
    }

    // MARK: - B-434: Härtung gegen echte Provider-Muster (Audit B-429)

    @Test func pipeGetrenntesSprachPraefixOhneFuehrendesPipe() {
        // Häufige Provider-Form „DE | Titel" — Sprachwort + Pipe als getrennte Tokens.
        #expect(TitleSanitizer.cleaned("DE | Der Film") == "Der Film")
        #expect(TitleSanitizer.cleaned("GER | Serie XY") == "Serie XY")
        // Kein Sprachwort → unangetastet (Pipe kann Teil eines Titels sein).
        #expect(TitleSanitizer.cleaned("Alpha | Omega") == "Alpha | Omega")
    }

    @Test func bindestrichGetrenntesSprachPraefix() {
        // B-523: reale Xtream-Titel „DE - Titel" — Sprachwort + Bindestrich (mit umgebenden
        // Leerzeichen) als getrennte Tokens; kam sonst mit in den bereinigten TMDB-Suchtitel
        // → kein Treffer, Poster fehlte.
        #expect(TitleSanitizer.cleaned("DE - Zero Fucks Given (2022)") == "Zero Fucks Given")
        #expect(TitleSanitizer.cleaned("DE - Der Film") == "Der Film")
        #expect(TitleSanitizer.cleaned("GER - Serie XY") == "Serie XY")
        // Das Jahr wird trotzdem separat als Suchhinweis gefunden.
        #expect(TitleSanitizer.yearHint("DE - Zero Fucks Given (2022)") == 2022)
        // Kein Sprachwort → unangetastet (Bindestrich kann Titelbestandteil sein).
        #expect(TitleSanitizer.cleaned("Alpha - Omega") == "Alpha - Omega")
        // Versal, aber kein Sprach-Kürzel → bleibt.
        #expect(TitleSanitizer.cleaned("THE - Movie") == "THE - Movie")
        // „Spider-Man" ist EIN Token (kein umgebendes Leerzeichen) → unberührt.
        #expect(TitleSanitizer.cleaned("Spider-Man") == "Spider-Man")
    }

    @Test func unbekannteKurzworteBleibenInPipeUndKlammernErhalten() {
        // Nur bekannte Sprachcodes sind Tags. Sonst würden echte Titelbestandteile
        // wie „THE | Movie" oder ein Klammer-Zusatz mit drei Buchstaben verschwinden.
        #expect(TitleSanitizer.cleaned("THE | Movie") == "THE | Movie")
        #expect(TitleSanitizer.cleaned("Film (The)") == "Film (The)")
        #expect(TitleSanitizer.cleaned("Film [You]") == "Film [You]")
    }

    @Test func mehrwortigeTagKlammernWerdenEntfernt() {
        // Klammer-Gruppen, die NUR aus Tags bestehen, fallen komplett — auch mehrwortig.
        #expect(TitleSanitizer.cleaned("Der Film [Multi-Sub]") == "Der Film")
        #expect(TitleSanitizer.cleaned("Der Film (GER DUB)") == "Der Film")
        #expect(TitleSanitizer.cleaned("Der Film [4K HDR]") == "Der Film")
        // Klammern mit ECHTEM Inhalt bleiben (Untertitel-Zusätze sind Titel-Bestandteil).
        #expect(TitleSanitizer.cleaned("Birds of Prey (and the Fantabulous Emancipation)") ==
                "Birds of Prey (and the Fantabulous Emancipation)")
        #expect(TitleSanitizer.cleaned("Mission (Teil Zwei)") == "Mission (Teil Zwei)")
    }

    @Test func einzelnesLaenderkuerzelInKlammernFaellt() {
        // B-716: Ein einzelnes Länderkürzel in Klammern am Ende fällt immer. Preis, benannt:
        // „The Office (US)" und „The Office (UK)" können auf dieselbe TMDB-Fassung matchen —
        // ein falsches Poster statt keinem.
        #expect(TitleSanitizer.cleaned("The Office (US)") == "The Office")
        #expect(TitleSanitizer.cleaned("Shameless (UK)") == "Shameless")
        #expect(TitleSanitizer.cleaned("Ghosts (US)") == "Ghosts")
        // Führende Sprach-Präfixe fallen weiter.
        #expect(TitleSanitizer.cleaned("(GER) Titanic") == "Titanic")
        #expect(TitleSanitizer.cleaned("[DE] Inception") == "Inception")
        // Mehrwort-Tag-Gruppen mit Länderkürzel bleiben Provider-Syntax und fallen.
        #expect(TitleSanitizer.cleaned("Der Film (US DUB)") == "Der Film")
    }

    @Test func pipeOhneLeerzeichenFaelltAlsFuehrendesSprachTag() {
        // B-716: „DE|Titel" ist ein Token. Ohne diese Form blieb das Kürzel im Suchtitel.
        #expect(TitleSanitizer.cleaned("DE|Breaking Bad") == "Breaking Bad")
        #expect(TitleSanitizer.cleaned("GER|Serie XY") == "Serie XY")
        #expect(TitleSanitizer.cleaned("DE| Titel") == "Titel")
        // Kein Sprachwort vor dem Pipe → unangetastet.
        #expect(TitleSanitizer.cleaned("Alpha|Omega") == "Alpha|Omega")
    }

    @Test func nachgestellteVersaleSprachKuerzelFallen() {
        #expect(TitleSanitizer.cleaned("Avatar GER") == "Avatar")
        #expect(TitleSanitizer.cleaned("Der Film DE") == "Der Film")
        // Gemischt geschrieben = Titelwort, kein Tag.
        #expect(TitleSanitizer.cleaned("Follow Us") == "Follow Us")
        // Nie bis zur Leere strippen: ein einzelnes Kürzel bleibt stehen.
        #expect(TitleSanitizer.cleaned("US") == "US")
    }

    @Test func vollVersaleTitelMitKuerzelEndungBleibenErhalten() {
        // Provider verSALen Titel oft komplett — endet so ein echter
        // Titel auf ein Whitelist-Kürzel, darf er NICHT gekürzt werden. Erst ein gemischt
        // geschriebener Rest ist Evidenz für ein angehängtes Tag.
        #expect(TitleSanitizer.cleaned("THE LAST OF US") == "THE LAST OF US")
        #expect(TitleSanitizer.cleaned("THIS IS US") == "THIS IS US")
        // Gegenprobe: gemischt geschriebener Titel + versales Kürzel strippt weiterhin.
        #expect(TitleSanitizer.cleaned("The Last Kingdom DE") == "The Last Kingdom")
    }

    @Test func versalerTitelMitKlammerJahrVorSprachSuffix() {
        // Bei voll versalen Titeln ist ein Klammer-Jahr DIREKT vor dem
        // Sprachkürzel selbst genug Evidenz, dass das Kürzel ein Provider-Tag ist — sonst sähe
        // `yearHint` das `GER` statt `(1999)` und der titel|jahr-Pfad verfehlte das Jahr.
        #expect(TitleSanitizer.cleaned("THE MATRIX (1999) GER") == "THE MATRIX")
        #expect(TitleSanitizer.yearHint("THE MATRIX (1999) GER") == 1999)
        // Ohne Klammer-Jahr bleibt der voll versale Titel unangetastet (keine Evidenz) —
        // weder ein Whitelist-Kürzel am Ende noch ein nacktes Jahr genügen.
        #expect(TitleSanitizer.cleaned("BLADE RUNNER 2049 US") == "BLADE RUNNER 2049 US")
    }

    @Test func aufloesungsTagsFallen() {
        #expect(TitleSanitizer.cleaned("Der Film 1080p") == "Der Film")
        #expect(TitleSanitizer.cleaned("Der Film 2160p HDR") == "Der Film")
        #expect(TitleSanitizer.cleaned("Serie 720P") == "Serie")
    }

    @Test func haertungBleibtIdempotent() {
        let einmal = TitleSanitizer.cleaned("DE | Der Film [Multi-Sub] 1080p GER")
        #expect(einmal == "Der Film")
        #expect(TitleSanitizer.cleaned(einmal) == einmal)
    }

    @Test func sprachKuerzelHinterKlammerJahr() {
        // Kürzel NACH dem Jahr — beides muss fallen, Jahr bleibt Hinweis.
        #expect(TitleSanitizer.cleaned("The Matrix (1999) GER") == "The Matrix")
        #expect(TitleSanitizer.yearHint("The Matrix (1999) GER") == 1999)
        #expect(TitleSanitizer.cleaned("The Matrix (1999) 4K GER") == "The Matrix")
        #expect(TitleSanitizer.yearHint("The Matrix (1999) 4K GER") == 1999)
    }

    @Test func jahrOhneKlammernBleibtBewusstTitelBestandteil() {
        // Bewusst NICHT gestrippt (Audit-Entscheid): „Wonder Woman 1984"/„Blade Runner 2049"
        // sind Titel — ein nacktes Jahr als Hinweis würde die TMDB-Suche in die Irre führen.
        #expect(TitleSanitizer.cleaned("Wonder Woman 1984") == "Wonder Woman 1984")
        #expect(TitleSanitizer.yearHint("Wonder Woman 1984") == nil)
    }
}

/// B-441/B-449: erkannter Sprach-Code aus dem Gruppentitel (für die Sprach-Filter-Pillen) — nicht
/// mehr nur am führenden Token, siehe Doc an `leadingLanguageCode`.
@Suite("TitleSanitizer.leadingLanguageCode()")
struct TitleSanitizerLanguageCodeTests {
    @Test(
        "Erkannte Sprach-Tags → kanonischer Code",
        arguments: [
            ("DE | Sport", "DE"),
            ("| EN | Movies", "EN"),
            ("[GER] Filme", "DE"),
            ("(FR) Cinéma", "FR"),
            ("ENG: Series", "EN"),
            ("(US) Sports", "EN"),
            ("(4K) DE | Action", "DE"),
            // B-449 (Gerätetest 2026-07-12): reale Provider-Kategorien tragen den Code oft NICHT
            // führend — bares Token irgendwo im Titel.
            ("Sport DE", "DE"),
            ("VOD DE ab 2000", "DE"),
            ("FILME EN 4K", "EN"),
            ("DE - SPORT", "DE"),
        ]
    )
    func detectsLanguageTag(_ input: String, _ expected: String) {
        #expect(TitleSanitizer.leadingLanguageCode(input) == expected)
    }

    @Test(
        "Kein Sprach-Tag → nil",
        arguments: [
            "It: Chapter Two",
            "The Office",
            "Nachrichten",
            "",
            // Klein geschriebenes „de" (franz. „von") ist kein Tag — nur versale bare Tokens
            // zählen (B-449-Versal-Pflicht gegen natürlichsprachige Kleinwörter).
            "Le Roi de France",
            // Komplett versale Titel, in denen ein Whitelist-Wort ZUFÄLLIG
            // Teil des Titels ist (kein Provider-Tag) — ohne Kleinbuchstaben/Ziffer/Trennzeichen
            // in der Nähe fehlt die Evidenz (`hasEvidenceForEmbeddedTag`), also kein Treffer.
            "THE LAST OF US",
            "US OPEN",
            // Die Qualitäts-Tag-Evidenz gilt NUR im permissiven
            // Gruppenname-Pfad (`allowEdgePositions`) — hier, im strengen Pfad, darf ein
            // benachbarter Qualitäts-Tag „HD" das eingebettete „US" weiterhin NICHT als Sprache
            // freischalten (Regressions-Guard).
            "THE LAST OF US HD",
        ]
    )
    func returnsNilWithoutLanguageTag(_ input: String) {
        #expect(TitleSanitizer.leadingLanguageCode(input) == nil)
    }
}

/// B-449: permissive Sprach-Erkennung für die Sprach-Filter-Pillen
/// über GRUPPEN-/KATEGORIENAMEN — eigenständig von `leadingLanguageCode` (Titel-Bereinigung
/// bleibt streng, siehe dessen Suite oben), weil Kategorienamen wie „VOD DE"/„SPORT EN" ein
/// alleinstehendes Kürzel am Anfang/Ende OHNE Kleinschreibung/Ziffer/Trennzeichen tragen.
@Suite("TitleSanitizer.languageCode(forGroupName:)")
struct TitleSanitizerGroupLanguageCodeTests {
    @Test(
        "Erkannte Sprach-Tags in Kategorienamen → kanonischer Code",
        arguments: [
            ("VOD DE", "DE"),
            ("SPORT EN", "EN"),
            ("KIDS DE", "DE"),
            ("DE SPORT", "DE"),
            ("VOD DE ab 2000", "DE"),
            // Weiterhin gültig: alle Formen der strengen Erkennung bleiben auch hier erkannt.
            ("DE | Sport", "DE"),
            ("[GER] Filme", "DE"),
            // Ein Qualitäts-Tag als Nachbar-Token zählt im
            // permissiven Gruppenname-Pfad ebenfalls als Evidenz — das Kürzel steht hier
            // mittig zwischen zwei rein versalen Nicht-Sprach-Wörtern.
            ("FILME DE UHD", "DE"),
            ("SERIEN EN FHD", "EN"),
        ]
    )
    func detectsLanguageTagInGroupName(_ input: String, _ expected: String) {
        #expect(TitleSanitizer.languageCode(forGroupName: input) == expected)
    }

    @Test(
        "Kein Sprach-Tag im Kategorienamen → nil",
        arguments: [
            "Sport",
            "Nachrichten",
            "",
        ]
    )
    func returnsNilWithoutLanguageTagInGroupName(_ input: String) {
        #expect(TitleSanitizer.languageCode(forGroupName: input) == nil)
    }
}

/// B-716: Der **sichtbare** Titel ist ein anderer Schnitt als der Suchschlüssel. Er entfernt nur
/// Anbieter-Zusätze zu Sprache und Region; alles, was zwei Einträge unterscheidbar macht, bleibt.
@Suite struct TitleSanitizerDisplayTitleTests {
    @Test func entferntFuehrendeSprachTagsInAllenFormen() {
        #expect(TitleSanitizer.displayTitle("DE | Breaking Bad") == "Breaking Bad")
        #expect(TitleSanitizer.displayTitle("DE - Zero Fucks Given") == "Zero Fucks Given")
        #expect(TitleSanitizer.displayTitle("DE|Breaking Bad") == "Breaking Bad")
        #expect(TitleSanitizer.displayTitle("[DE] Inception") == "Inception")
        #expect(TitleSanitizer.displayTitle("(GER) Titanic") == "Titanic")
        #expect(TitleSanitizer.displayTitle("DE: Tatort") == "Tatort")
        #expect(TitleSanitizer.displayTitle("|EN| ITALIAN MOVIES / ENG SUB") == "ITALIAN MOVIES / ENG SUB")
        #expect(
            TitleSanitizer.displayTitle("EN - Shango La Pistola I fallibile (1970) (ITALIAN ENG-SUB)")
                == "Shango La Pistola I fallibile (1970)"
        )
    }

    @Test func entferntNachgestellteSprachUndRegionKuerzel() {
        #expect(TitleSanitizer.displayTitle("Avatar GER") == "Avatar")
        #expect(TitleSanitizer.displayTitle("The Office (US)") == "The Office")
        #expect(TitleSanitizer.displayTitle("Shameless (UK)") == "Shameless")
    }

    /// **Der Kern der Entscheidung zu B-716.** Der Suchschlüssel wirft Qualitätsangaben weg, weil
    /// TMDB sie nicht kennt. Im Raster wären danach mehrere Fassungen desselben Films optisch
    /// identisch, und genau das darf nicht passieren.
    @Test func qualitaetsangabenBleibenSichtbar() {
        #expect(TitleSanitizer.displayTitle("Avatar 4K") == "Avatar 4K")
        #expect(TitleSanitizer.displayTitle("Avatar FHD") == "Avatar FHD")
        #expect(TitleSanitizer.displayTitle("Avatar HD") == "Avatar HD")
        // Zur Gegenprobe: Der Suchschlüssel macht daraus weiterhin denselben Titel.
        #expect(TitleSanitizer.cleaned("Avatar 4K") == TitleSanitizer.cleaned("Avatar FHD"))
    }

    /// Das Erscheinungsjahr ist auf einer Detailseite eine Auskunft, in der TMDB-Suche dagegen
    /// ein Störfaktor — deshalb fällt es dort und bleibt hier.
    @Test func klammerJahrBleibtSichtbar() {
        #expect(TitleSanitizer.displayTitle("The Matrix (1999)") == "The Matrix (1999)")
        // Gegenprobe: Der Suchschlüssel entfernt es weiterhin.
        #expect(TitleSanitizer.cleaned("The Matrix (1999)") == "The Matrix")
    }

    @Test func sprachTagUndJahrZusammen() {
        #expect(TitleSanitizer.displayTitle("DE | The Matrix (1999)") == "The Matrix (1999)")
        #expect(TitleSanitizer.displayTitle("The Office (US) (2005)") == "The Office (US) (2005)")
    }

    /// Voll versale Titel ohne Evidenz bleiben unangetastet — dieselbe Grenze wie beim
    /// Suchschlüssel.
    @Test func vollVersalerTitelOhneEvidenzBleibt() {
        #expect(TitleSanitizer.displayTitle("THE LAST OF US") == "THE LAST OF US")
        #expect(TitleSanitizer.displayTitle("THIS IS US") == "THIS IS US")
    }

    @Test func niemalsBisZurLeere() {
        #expect(TitleSanitizer.displayTitle("DE") == "DE")
        #expect(TitleSanitizer.displayTitle("(US)") == "(US)")
        #expect(TitleSanitizer.displayTitle("") == "")
    }

    @Test func idempotent() {
        let once = TitleSanitizer.displayTitle("DE | The Office (US)")
        #expect(TitleSanitizer.displayTitle(once) == once)
    }
}
