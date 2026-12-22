import Testing
import IPTVMetadata

/// B-519: positionsunabhängige Erkennung der Sprach-/Länder-Marke in Kategoriennamen.
/// Muster an echten Anbieter-Playlists (Anbieter A = Pipe-Präfix, Anbieter B = Suffix/Mitte).
@Suite struct CategoryLanguageTaggerTests {
    // Pipe-Formen (Anbieter A)
    @Test func pipeEnclosedPrefix() {
        #expect(CategoryLanguageTagger.code(forGroupName: "|DE| SERIEN") == "DE")
        #expect(CategoryLanguageTagger.code(forGroupName: "|EN| ENGLISH SERIES") == "EN")
        #expect(CategoryLanguageTagger.code(forGroupName: "|MULTI| NETFLIX SERIES") == "MULTI")
    }
    @Test func pipeTrailingOnly() {
        #expect(CategoryLanguageTagger.code(forGroupName: "US| FLO NETWORK") == "US")
        #expect(CategoryLanguageTagger.code(forGroupName: "LAT| MEXICO VIP") == "LAT")
    }
    // Suffix (Anbieter B), inkl. ohne Leerzeichen
    @Test func dashSuffix() {
        #expect(CategoryLanguageTagger.code(forGroupName: "Germany - DE") == "DE")
        #expect(CategoryLanguageTagger.code(forGroupName: "Denmark -DK") == "DK")
        #expect(CategoryLanguageTagger.code(forGroupName: "Arabia - AR") == "AR")
    }
    // Mitte mit Evidenz (Nachbar mit Kleinbuchstabe/Ziffer)
    @Test func middleWithEvidence() {
        #expect(CategoryLanguageTagger.code(forGroupName: "SERIE DE Kids") == "DE")
        #expect(CategoryLanguageTagger.code(forGroupName: "VOD DE 4K") == "DE")
        #expect(CategoryLanguageTagger.code(forGroupName: "VOD EN Movies") == "EN")
    }
    // Mitte mit Qualitäts-Tag-Nachbar als Evidenz (B-449-Muster; Regressionsschutz).
    // Buchstaben-only Qualitäts-Tags (UHD/FHD/HD/HDR) — die Digit-Tags (4K) deckt schon `middleWithEvidence`.
    @Test func middleWithQualityTagEvidence() {
        #expect(CategoryLanguageTagger.code(forGroupName: "FILME DE UHD") == "DE")
        #expect(CategoryLanguageTagger.code(forGroupName: "SERIEN EN HD") == "EN")
        #expect(CategoryLanguageTagger.code(forGroupName: "MOVIES EN HDR") == "EN")
    }
    // Dokumentierte Codes GB (Alias auf UK) und ASIA (Region) sind im Vokabular.
    @Test func gbAliasAndAsiaRegion() {
        #expect(CategoryLanguageTagger.code(forGroupName: "GB| BRITISH SERIES") == "UK")
        #expect(CategoryLanguageTagger.code(forGroupName: "ASIA| DRAMA") == "ASIA")
    }
    // Struktur-Regression: Das neue Vokabular MUSS eine Obermenge der alten
    // TitleSanitizer-Whitelist (`colonLanguageCodes`) sein — sonst verlieren Bestandsanbieter mit
    // diesen Codes (z. B. CZ, SR) ihre Pille. Jeder alte Code muss weiterhin einen Code liefern.
    // Schließt die Klasse „beim Port einzelne Codes vergessen" strukturell ab.
    @Test func carriesForwardAllPreviouslySupportedCodes() {
        let previouslySupported = [
            "DE", "GER", "EN", "ENG", "FR", "FRA", "ES", "ESP", "ITA", "TR", "TUR", "AR", "ARA",
            "NL", "NLD", "PL", "POL", "RU", "RUS", "PT", "POR", "US", "UK", "USA", "SE", "NO",
            "DK", "FI", "GR", "HU", "CZ", "RO", "BG", "HR", "SR", "AL",
        ]
        for legacyCode in previouslySupported {
            // Pipe-Form macht die Marke eindeutig (starke Evidenz), positionsunabhängig.
            #expect(
                CategoryLanguageTagger.code(forGroupName: "\(legacyCode)| Test") != nil,
                "Bestands-Code \(legacyCode) darf nicht aus den Pillen fallen"
            )
        }
    }
    // Alias (nur echte Schreibvarianten)
    @Test func aliasesCollapse() {
        #expect(CategoryLanguageTagger.code(forGroupName: "America - USA") == "US")
        #expect(CategoryLanguageTagger.code(forGroupName: "Croatia - CRO") == "HR")
        #expect(CategoryLanguageTagger.code(forGroupName: "Serbien - SRB") == "RS")
        #expect(CategoryLanguageTagger.code(forGroupName: "(GER) Tatort") == "DE")
    }
    // Getrennt gelassen: gleiche Sprache, verschiedene Codes
    @Test func distinctCountriesStaySeparate() {
        #expect(CategoryLanguageTagger.code(forGroupName: "Germany - DE") == "DE")
        #expect(CategoryLanguageTagger.code(forGroupName: "Austria - AT") == "AT")
        #expect(CategoryLanguageTagger.code(forGroupName: "Schweiz - CH") == "CH")
        // Kurd (B) darf nicht zu Korea (A) werden.
        #expect(CategoryLanguageTagger.code(forGroupName: "Kurd - KR") == "KR")
    }
    // Klammer/Doppelpunkt
    @Test func bracketAndColon() {
        #expect(CategoryLanguageTagger.code(forGroupName: "[DE] Filme") == "DE")
        #expect(CategoryLanguageTagger.code(forGroupName: "DE: Sport") == "DE")
    }
    // Keine Marke / Müll-Codes / Fehlalarm-Schutz
    @Test func noMarkerAndNoise() {
        #expect(CategoryLanguageTagger.code(forGroupName: "Adult") == nil)
        #expect(CategoryLanguageTagger.code(forGroupName: "FOR ADULTS") == nil)
        #expect(CategoryLanguageTagger.code(forGroupName: "International Sport Mix") == nil)
        #expect(CategoryLanguageTagger.code(forGroupName: "VIP: SPORT CHANNELS") == nil)
        // Müll-Code SPT ist kein Vokabular-Eintrag.
        #expect(CategoryLanguageTagger.code(forGroupName: "SPT| RADIO") == nil)
        // Reines Länderwort ohne Code bleibt nil (nur Codes zählen).
        #expect(CategoryLanguageTagger.code(forGroupName: "DENMARK CHANNELS") == nil)
    }

    // Pillen-Reihenfolge: nach Häufigkeit (desc), Tie-Break alphabetisch
    @Test func rankedCodesByFrequencyThenAlphabetical() {
        let names = [
            "|DE| SERIEN", "|DE| NETFLIX", "|DE| FILME 4K",   // DE x3
            "|EN| ENGLISH SERIES", "|EN| REALITY SHOWS",       // EN x2
            "US| FLO NETWORK",                                  // US x1
            "Adult",                                            // kein Code
        ]
        #expect(CategoryLanguageTagger.rankedCodes(forGroupNames: names) == ["DE", "EN", "US"])
    }
    @Test func rankedCodesTieBreakAlphabetical() {
        // AR und RU je 1x → alphabetisch.
        #expect(CategoryLanguageTagger.rankedCodes(forGroupNames: ["Arabia - AR", "Russia - RU"]) == ["AR", "RU"])
    }

    // Startseiten-Reihen: führende Marke aus der Überschrift (Nutzerwunsch 2026-12-15)
    @Test func displayNameStripsLeadingMarkerInAllProviderForms() {
        for name in ["DE | Action", "DE: Action", "[DE] Action", "|DE| Action", "DE - Action", "DE Action", "GER| Action"] {
            #expect(CategoryLanguageTagger.displayName(strippingLeadingMarkerFrom: name) == "Action")
        }
    }
    @Test func displayNameKeepsNamesWithoutLeadingMarker() {
        // Marke hinten oder in der Mitte, Kleinschreibung, angeklebte Buchstaben, Region, nur Marke.
        let unchanged = ["Action DE", "FILME DE UHD", "De Niro Filme", "DEUTSCH Filme", "ASIA Filme", "DE", "Adult"]
        for name in unchanged {
            #expect(CategoryLanguageTagger.displayName(strippingLeadingMarkerFrom: name) == name)
        }
    }
    @Test func displayNamesKeepTheMarkerWhenTwoNamesWouldCollide() {
        let names = ["DE | Action", "EN | Action", "DE | Komödie", "Doku"]
        #expect(CategoryLanguageTagger.displayNames(strippingLeadingMarkersFrom: names)
            == ["DE | Action", "EN | Action", "Komödie", "Doku"])
    }
}
