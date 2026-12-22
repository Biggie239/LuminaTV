import Testing
@testable import IPTVMetadata

/// Sprachfallback für Texte (B-822, Plan 3.4): Deutsch `deu → Anbieter → eng`, Englisch
/// `eng → Anbieter`, leere Texte zählen nicht.
@Suite struct PlotSelectionTests {
    /// Jeder Eingang in vier Zuständen: fehlt, leer, nur Leerraum, vorhanden.
    private enum Slot: CaseIterable, CustomTestStringConvertible {
        case missing, empty, blank, present

        func text(_ name: String) -> String? {
            switch self {
            case .missing: nil
            case .empty: ""
            case .blank: "  \n "
            case .present: name
            }
        }

        var testDescription: String { "\(self)" }
    }

    private struct Case: Sendable, CustomTestStringConvertible {
        let language: MetadataContentLanguage
        let deu: Slot
        let eng: Slot
        let provider: Slot

        var testDescription: String { "\(language) deu=\(deu) eng=\(eng) provider=\(provider)" }
    }

    private static let matrix: [Case] = MetadataContentLanguage.allCases.flatMap { language in
        Slot.allCases.flatMap { deu in
            Slot.allCases.flatMap { eng in
                Slot.allCases.map { Case(language: language, deu: deu, eng: eng, provider: $0) }
            }
        }
    }

    /// Alle 2 × 4 × 4 × 4 Kombinationen gegen eine ausgeschriebene Erwartung (nicht gegen die
    /// Implementierung): erster vorhandener Text in der Reihenfolge der Sprache.
    @Test(arguments: matrix)
    private func theFirstPresentTextInOrderWins(_ input: Case) {
        let texts: [PlotSelection.Language: String] = [
            .deu: input.deu.text("deu"), .eng: input.eng.text("eng")
        ].compactMapValues { $0 }

        let result = PlotSelection.select(
            contentLanguage: input.language, tmdbTexts: texts, providerText: input.provider.text("provider")
        )

        let order: [(Slot, String)] = switch input.language {
        case .german: [(input.deu, "deu"), (input.provider, "provider"), (input.eng, "eng")]
        case .english: [(input.eng, "eng"), (input.provider, "provider")]
        }
        let expected = order.first { $0.0 == .present }?.1
        #expect(result == expected)
    }

    @Test func germanPrefersGermanThenProviderThenEnglish() {
        let all: [PlotSelection.Language: String] = [.deu: "Deutsch", .eng: "English"]
        #expect(PlotSelection.select(contentLanguage: .german, tmdbTexts: all, providerText: "Anbieter") == "Deutsch")
        #expect(PlotSelection.select(contentLanguage: .german, tmdbTexts: [.eng: "English"], providerText: "Anbieter") == "Anbieter")
        #expect(PlotSelection.select(contentLanguage: .german, tmdbTexts: [.eng: "English"], providerText: nil) == "English")
    }

    @Test func englishPrefersEnglishThenProviderAndNeverGerman() {
        let all: [PlotSelection.Language: String] = [.deu: "Deutsch", .eng: "English"]
        #expect(PlotSelection.select(contentLanguage: .english, tmdbTexts: all, providerText: "Provider") == "English")
        #expect(PlotSelection.select(contentLanguage: .english, tmdbTexts: [.deu: "Deutsch"], providerText: "Provider") == "Provider")
        #expect(
            PlotSelection.select(contentLanguage: .english, tmdbTexts: [.deu: "Deutsch"], providerText: nil) == nil,
            "Ein deutscher TMDB-Text ist für englische Inhaltssprache keine Stufe."
        )
    }

    @Test func nothingAvailableYieldsNothing() {
        for language in MetadataContentLanguage.allCases {
            #expect(PlotSelection.select(contentLanguage: language, tmdbTexts: [:], providerText: nil) == nil)
        }
    }

    /// Der Anbietertext gewinnt gegen `eng`, auch wenn er nicht deutsch ist — die Reihenfolge ist
    /// festgelegt und ersetzt B-601 („nur wenn erkennbar in der Inhaltssprache").
    @Test func aForeignProviderTextStillBeatsEnglishForGermanContent() {
        let result = PlotSelection.select(
            contentLanguage: .german, tmdbTexts: [.eng: "English"], providerText: "An English provider text."
        )
        #expect(result == "An English provider text.")
    }

    @Test func theChosenTextIsReturnedUnchanged() {
        let text = "  Mit Rand.\n"
        #expect(PlotSelection.select(contentLanguage: .german, tmdbTexts: [.deu: text], providerText: nil) == text)
    }

    @Test func detailsChooseByContentLanguageFromTheirStoredPair() {
        let details = TMDBTitleDetails(
            tmdbID: 1, mediaType: .movie, plotDeu: "Deutsch", plotEng: "English"
        )
        #expect(details.plot(contentLanguage: .german) == "Deutsch")
        #expect(details.plot(contentLanguage: .english) == "English")
        #expect(details.plot(contentLanguage: .english, providerText: "Anbieter") == "English")

        let onlyEnglish = TMDBTitleDetails(tmdbID: 1, mediaType: .movie, plotEng: "English")
        #expect(onlyEnglish.plot(contentLanguage: .german, providerText: "Anbieter") == "Anbieter")
        #expect(onlyEnglish.plot(contentLanguage: .german) == "English")
    }
}
