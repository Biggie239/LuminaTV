import Foundation

/// **Der Kurztitel** (B-996) — nur der Name des Werks, für die persönlichen Listen „Weiterschauen“ und Favoriten.
///
/// Bewusst neben `displayTitle`: Der Katalog zeigt Jahr und Qualität, weil sie Fassungen
/// unterscheiden, und speichert diesen Titel zum Sortieren. Wer seine eigene Auswahl ansieht, sucht
/// den Film; dort sind Jahr, Region, Sprache und Qualität nur Ballast.
extension TitleSanitizer {
    /// Wie `cleaned`, zusätzlich ohne Jahresspanne (`(2007-2009)`) und ohne führende
    /// Fassungs-Kürzel (`SD/CAM - `). Nie bis zur Leere: Bleibt nichts übrig, gilt `displayTitle`.
    public static func shortTitle(_ title: String) -> String {
        let tokens = strippingTagBracketGroups(removingYearSpans(title))
            .split(separator: " ", omittingEmptySubsequences: true).map(String.init)
        let result = cleanedName(strippingLeadingAdditions(tokens).tokens)
        return result.isEmpty ? displayTitle(title) : result
    }

    /// Nur die führenden Vorsätze (`DE | `, `SD/CAM - `, auch beide hintereinander) fallen, der Rest bleibt
    /// Wort für Wort stehen: für Folgentitel, deren Serien- und Folgenteil nicht trennbar sind.
    public static func removingLeadingTags(_ title: String) -> String {
        let tokens = title.split(separator: " ", omittingEmptySubsequences: true).map(String.init)
        let rest = strippingLeadingAdditions(tokens).tokens
        return rest.isEmpty ? title : rest.joined(separator: " ")
    }

    /// Alle führenden Vorsätze in beliebiger Reihenfolge (`HD - DE - SD/CAM - `) samt der Qualität, die sie
    /// trugen. Der Katalogtitel setzt die Qualität hinter den Namen (B-716), die übrigen Aufrufer verwerfen sie.
    ///
    /// Fassungs-Kürzel fallen beliebig oft, ein Sprach- oder Anbieter-Tag nur **einmal**: In „DE - IT - Kapitel 2“
    /// gehört „IT“ zum Namen.
    static func strippingLeadingAdditions(_ tokens: [String]) -> (tokens: [String], quality: [String]) {
        var rest = tokens
        var quality: [String] = []
        var removedLanguage = false
        while true {
            let release = strippingLeadingReleaseTag(rest)
            if release.tokens.count < rest.count {
                rest = release.tokens
                quality += release.quality
                continue
            }
            guard !removedLanguage else { break }
            let language = strippingLeadingTag(rest)
            guard language.tokens != rest else { break }
            rest = language.tokens
            quality += language.quality
            removedLanguage = true
        }
        return (rest, quality)
    }

    /// Aufnahme-Kürzel, die nur am Titelanfang vor einem Trenner zählen.
    private static let releaseTags: Set<String> = ["CAM", "HDCAM", "TS", "HDTS"]

    /// `SD/CAM - Titel`, `CAM | Titel`, `HD - Titel`: ein versales erstes Token, dessen durch
    /// Schrägstrich getrennte Teile **alle** bekannte Kürzel sind und mindestens eines die Fassung nennt.
    /// Der Trenner ist Pflicht: „CAM“ oder „TS“ ohne ihn kann ein Titelwort sein.
    ///
    /// Nennt das Kürzel eine Aufnahme (`CAM`), fällt es ganz weg (Nutzerentscheid 2026-12-20, B-996). Eine reine
    /// Qualität (`HD - `) kommt als `quality` zurück, damit der Katalog Fassungen weiter unterscheidet.
    private static func strippingLeadingReleaseTag(_ tokens: [String]) -> (tokens: [String], quality: [String]) {
        guard tokens.count >= 3, tokens[1] == "-" || tokens[1] == "|",
              let first = tokens.first, first == first.uppercased() else { return (tokens, []) }
        let parts = first.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        let isRelease: (String) -> Bool = { qualityTags.contains($0) || releaseTags.contains($0) }
        guard parts.contains(where: isRelease),
              parts.allSatisfy({ isRelease($0) || isLeadingLanguageTagWord($0) }) else { return (tokens, []) }
        let quality = parts.contains(where: releaseTags.contains) ? [] : parts.filter(qualityTags.contains)
        return (Array(tokens.dropFirst(2)), quality)
    }
}
