import Foundation

/// Welche Beschreibung gilt — Sprachfallback für Texte (B-822, Plan 3.4).
///
/// Reine Funktion ohne Zustand und ohne Netz. Die Reihenfolge ist eine Produktentscheidung des
/// Nutzers und ersetzt die B-601-Regel („Anbietertext gewinnt, wenn er erkennbar in der
/// Inhaltssprache ist"), sie stapelt sich nicht darauf:
///
/// - Inhaltssprache **Deutsch**: TMDB `deu` → Anbietertext → TMDB `eng`.
/// - Inhaltssprache **Englisch**: TMDB `eng` → Anbietertext.
///
/// **Leere Texte zählen nicht** — ein leerer oder nur aus Leerraum bestehender Text ist „kein
/// Text" und fällt zur nächsten Stufe durch (Normalisierung wie `nonEmpty` in `TMDBDetailsDTO`).
/// Der Titel gehört nicht hierher: Er bleibt immer der Panel-Titel.
///
/// **Bewusst ohne Sprachprüfung des Anbietertexts:** Der Plan nennt zusätzlich einen Parameter
/// `providerTextMatchesLanguage`. Die festgelegte Reihenfolge braucht ihn nicht — der Anbietertext
/// steht an seiner Stelle, ob er nun deutsch ist oder nicht. `PlotLanguageMatch` bleibt als
/// Baustein bestehen, falls die Produktregel später verschärft wird.
public enum PlotSelection {
    /// Die Sprachen, in denen die Anreicherung Texte führt.
    public enum Language: Sendable, Hashable, CaseIterable {
        case deu
        case eng
    }

    public static func select(
        contentLanguage: MetadataContentLanguage,
        tmdbTexts: [Language: String],
        providerText: String?
    ) -> String? {
        let order: [Candidate] = switch contentLanguage {
        case .german: [.tmdb(.deu), .provider, .tmdb(.eng)]
        case .english: [.tmdb(.eng), .provider]
        }
        for candidate in order {
            let text: String? = switch candidate {
            case .tmdb(let language): tmdbTexts[language]
            case .provider: providerText
            }
            if let text = nonEmpty(text) { return text }
        }
        return nil
    }

    private enum Candidate {
        case tmdb(Language)
        case provider
    }

    private static func nonEmpty(_ text: String?) -> String? {
        guard let text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return text
    }
}
