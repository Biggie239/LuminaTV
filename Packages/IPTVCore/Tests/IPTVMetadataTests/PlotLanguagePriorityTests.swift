import Testing
import Foundation
@testable import IPTVMetadata

/// Der echte Spracherkenner. Bewusst nur die Unterscheidung, die die App treffen muss (Deutsch
/// gegen Englisch) — und die dokumentierte sichere Richtung im Zweifel.
@Suite struct PlotLanguageMatchTests {
    @Test func aGermanTextMatchesTheGermanContentLanguage() {
        let plot = """
        Ein ehemaliger Polizist kehrt in seine Heimatstadt zurück und stößt dort auf einen alten \
        Kriminalfall, den niemand aufklären wollte.
        """

        #expect(PlotLanguageMatch.matches(plot, contentLanguage: .german))
        #expect(!PlotLanguageMatch.matches(plot, contentLanguage: .english))
    }

    @Test func anEnglishTextMatchesTheEnglishContentLanguage() {
        let plot = """
        A former police officer returns to his home town and stumbles upon an old criminal case \
        that nobody ever wanted to solve.
        """

        #expect(PlotLanguageMatch.matches(plot, contentLanguage: .english))
        #expect(!PlotLanguageMatch.matches(plot, contentLanguage: .german))
    }

    /// Eine dritte Sprache passt zu KEINER Inhaltssprache — wichtig, weil ein französisches
    /// System englische TMDB-Texte bekommt: Der französische Anbietertext muss dort verlieren,
    /// sonst widerspräche die Regel sich selbst.
    @Test func aThirdLanguageMatchesNeither() {
        let plot = """
        Un ancien policier retourne dans sa ville natale et découvre une vieille affaire criminelle \
        que personne n'a jamais voulu résoudre.
        """

        #expect(!PlotLanguageMatch.matches(plot, contentLanguage: .german))
        #expect(!PlotLanguageMatch.matches(plot, contentLanguage: .english))
    }

    /// Leerer oder reiner Leerraum-Text ergibt keine Übereinstimmung — der Aufrufer behandelt das
    /// ohnehin als „nicht vorhanden", aber der Erkenner darf hier nicht raten.
    @Test(arguments: ["", "   ", "\n\t "])
    func blankTextNeverMatches(plot: String) {
        #expect(!PlotLanguageMatch.matches(plot, contentLanguage: .german))
        #expect(!PlotLanguageMatch.matches(plot, contentLanguage: .english))
    }

    /// Reine Eigennamen tragen keine Sprachinformation — hier fällt die Entscheidung bewusst auf
    /// „passt nicht", also auf den TMDB-Text. Das ist die sichere Richtung des Produktentscheids.
    @Test func aNameOnlyLineDoesNotClaimALanguage() {
        #expect(!PlotLanguageMatch.matches("Berlin Kaplan Ronaldo", contentLanguage: .german))
    }
}
