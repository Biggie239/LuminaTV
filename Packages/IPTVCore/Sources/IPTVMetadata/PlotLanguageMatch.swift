import Foundation
import NaturalLanguage

/// B-601 — erkennt, ob ein Anbietertext bereits in der Inhaltssprache der App verfasst ist.
///
/// **Wofür:** Die Vorrangregel aus B-518 („Anbietertexte behalten Vorrang") führte bei einer
/// englischsprachigen Oberfläche zu deutschen Beschreibungen, weil Xtream-Panels ihren Plot in
/// ihrer eigenen Sprache liefern. Produktentscheid: Der TMDB-Text gewinnt — **außer** der
/// Anbietertext passt erkennbar zur Sprache, dann bleibt er (der Anbieter beschreibt oft genau
/// die angebotene Fassung).
///
/// **Vollständig auf dem Gerät, kein Netz:** `NLLanguageRecognizer` ist Systembestandteil.
///
/// **Die Schwelle ist bewusst asymmetrisch:** Nur eine *sichere* Übereinstimmung lässt den
/// Anbietertext stehen; alles darunter fällt auf TMDB zurück. Das ist die Richtung, die dem
/// Produktentscheid entspricht — und beide Fehlerrichtungen sind harmlos: Ein deutscher Text, der
/// fälschlich als fremd gilt, wird durch den deutschen TMDB-Text ersetzt (richtige Sprache,
/// andere Formulierung); ein fremder Text, der fälschlich als passend gilt, ergibt exakt den
/// heutigen Zustand. Die Änderung kann also nie schlechter sein als vorher.
public enum PlotLanguageMatch {
    /// Ab dieser Wahrscheinlichkeit der dominanten Hypothese gilt die Erkennung als belastbar.
    /// Für die hier einzig relevante Unterscheidung Deutsch/Englisch trägt sie schon bei ein bis
    /// drei Sätzen; unsicher bleiben nur Einzeiler aus überwiegend Eigennamen — und die fallen
    /// bewusst auf TMDB.
    static let minimumConfidence = 0.6

    /// Mehr Text macht die Erkennung nicht besser, nur teurer — die Entscheidung fällt bei
    /// Detailseiten im Kernpfad.
    static let maximumInspectedCharacters = 500

    /// `true`, wenn der Text sicher in der aktuellen Inhaltssprache verfasst ist.
    public static func matchesCurrentContentLanguage(_ text: String) -> Bool {
        matches(text, contentLanguage: .current)
    }

    /// Test-Naht: dieselbe Entscheidung gegen eine übergebene Inhaltssprache.
    static func matches(_ text: String, contentLanguage: MetadataContentLanguage) -> Bool {
        let sample = String(text.prefix(maximumInspectedCharacters))
        guard !sample.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }

        let recognizer = NLLanguageRecognizer()
        recognizer.processString(sample)
        guard let dominant = recognizer.dominantLanguage else { return false }
        // Gegen die INHALTSSPRACHE prüfen, nicht gegen das rohe Gebietsschema: Die App kennt nur
        // Deutsch und Englisch für Inhalte (siehe `MetadataContentLanguage`). Ein französisches System
        // bekommt englische TMDB-Texte — ein französischer Anbietertext muss dort also als
        // „passt nicht" gelten, sonst widerspräche die Regel sich selbst.
        guard dominant.rawValue == contentLanguage.recognizerLanguageCode else { return false }

        let confidence = recognizer.languageHypotheses(withMaximum: 1)[dominant] ?? 0
        return confidence >= minimumConfidence
    }
}

extension MetadataContentLanguage {
    /// Sprachcode ohne Regionsteil — `NLLanguageRecognizer` liefert `de`/`en`, nicht `de-DE`.
    var recognizerLanguageCode: String {
        switch self {
        case .german: "de"
        case .english: "en"
        }
    }
}
