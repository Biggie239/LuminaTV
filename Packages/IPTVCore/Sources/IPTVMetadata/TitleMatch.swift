import Foundation
import IPTVModels

/// Wann ein **Suchtreffer** als Zuordnung zählt — die B-809-Exaktregel, quellenneutral
/// formuliert (B-822; seit B-902 PR 8 nur noch von TMDB genutzt).
///
/// Unverändert: nur titelgleiche Treffer (nie der Fuzzy-Ersttreffer), bei Gleichnamigen
/// entscheidet das Jahr, Gleichstand ergibt keine Zuordnung. Neu: Titelgleichheit gilt auch gegen
/// die Übersetzungen `deu`/`eng` und die Aliasse des Treffers, nicht nur gegen den Primärnamen.
/// Im Spike kamen 21 %
/// (Filme) bzw. 24 % (Serien) der eindeutigen Treffer ausschließlich darüber zustande; die
/// Übersetzungen stehen schon in der Suchantwort. `score` trägt die Suche nicht — es gibt daher
/// keinen Tie-Breaker außer dem Jahr.
public enum TitleMatch {
    /// Gefaltete Form für den Titelvergleich: Groß-/Kleinschreibung, Diakritika, `ß` → `ss`,
    /// `&` → `and`, Satzzeichen und Mehrfach-Leerraum fallen weg. Buchstaben anderer Schriften
    /// (kyrillisch, CJK) bleiben erhalten.
    public static func folded(_ text: String) -> String {
        let prepared = text
            .replacingOccurrences(of: "ß", with: "ss")
            .replacingOccurrences(of: "&", with: " and ")
            .folding(options: [.diacriticInsensitive, .caseInsensitive, .widthInsensitive], locale: nil)
        let kept = prepared.unicodeScalars.map { scalar -> Character in
            CharacterSet.alphanumerics.contains(scalar) ? Character(scalar) : " "
        }
        return String(kept).split(separator: " ").joined(separator: " ")
    }

    /// Der Katalogtitel wird wie bei TMDB zuerst bereinigt (`|DE|`-Tags, Jahr, Qualitäts-Tags),
    /// dann gefaltet. Die Kandidatennamen kommen vom Dienst und werden nur gefaltet.
    public static func normalizedQuery(_ raw: String) -> String {
        folded(TitleSanitizer.cleaned(raw))
    }

    /// Der beste eindeutige Treffer zu `query`, oder `nil` — quellenneutral (B-902).
    ///
    /// - Doppelte (gleiche Nummer) zählen einmal. Die Medienart filtert der Aufrufer
    ///   (TMDB sucht je Art getrennt).
    /// - Mit `year`: genau ein titelgleicher Treffer dieses Jahres gewinnt; mehrere → `nil`.
    ///   Gibt es keinen Treffer dieses Jahres, geht es unter allen titelgleichen weiter (der
    ///   Anbieter nennt manchmal ein falsches Jahr).
    /// - Ohne Jahrestreffer gewinnt nur ein einziger titelgleicher Treffer.
    ///
    /// **Der Matcher prüft das Jahr nicht als Bedingung.** Ein titelgleicher Einzeltreffer mit ganz
    /// anderem Jahr wird angenommen, wie bisher (die Trefferquote sinkt nicht). Ob TMDB damit
    /// Anbieterdaten verdrängen darf, entscheidet beim Lesen `TMDBMatchQuality` (Plan 5.2).
    public static func best<Candidate: TitleMatchCandidate>(
        query: String, year: Int?, in hits: [Candidate]
    ) -> Candidate? {
        let needle = normalizedQuery(query)
        guard !needle.isEmpty else { return nil }

        // Erst den Namen prüfen, dann nach Nummer entdoppeln: Sonst hinge das Ergebnis davon ab,
        // welche von zwei Zeilen derselben Nummer zuerst kommt.
        var seen = Set<Int>()
        let exact = hits
            .filter { $0.matchNames.contains { folded($0) == needle } }
            .filter { seen.insert($0.matchID).inserted }

        if let year {
            let sameYear = exact.filter { $0.matchYear == year }
            if sameYear.count == 1 { return sameYear[0] }
            if sameYear.count > 1 { return nil }
        }
        return exact.count == 1 ? exact[0] : nil
    }
}

/// Was der Matcher von einem Suchtreffer wissen muss — heute von TMDB geliefert.
public protocol TitleMatchCandidate {
    /// Die Nummer des Werks bei der Quelle (zum Entdoppeln).
    var matchID: Int { get }
    var matchYear: Int? { get }
    /// Alle Namen, gegen die der Katalogtitel exakt verglichen wird.
    var matchNames: [String] { get }
}
