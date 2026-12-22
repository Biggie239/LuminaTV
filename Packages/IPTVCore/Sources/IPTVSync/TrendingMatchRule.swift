import Foundation
import IPTVModels

/// Reine Abgleichsregeln der Trend-Reihen (B-780, Plan Abschnitt 2) — keine SwiftData-, keine
/// TMDB-Kenntnis, nur Zeichenketten und Jahre. Getrennt von `TrendingCatalogMatcher`, damit die
/// Regel selbst ohne Modellcontainer testbar ist (Muster: `AutoRefreshPolicy` neben
/// `AutoRefreshArbiter`).
public enum TrendingMatchRule {
    /// Ein exakter Suchbegriff — bereits `TitleSanitizer.cleaned` + `lowercased()`, damit beide
    /// Seiten des Vergleichs (Nadel und Katalogzeile) dieselbe Normalisierung tragen.
    public struct Needle: Sendable, Hashable {
        public let cleanedTitle: String

        /// Baut eine Nadel aus einem ROHEN Titel — bereinigt und kleinschreibt selbst.
        /// `nil` bei leerem bereinigtem Titel (kein sinnvoller Suchbegriff, z. B. ein Titel, der
        /// nur aus einem Provider-Tag besteht).
        public init?(rawTitle: String) {
            let cleaned = TitleSanitizer.cleaned(rawTitle).lowercased()
            guard !cleaned.isEmpty else { return nil }
            self.cleanedTitle = cleaned
        }

        /// Baut eine Nadel aus einer BEREITS bereinigten, kleingeschriebenen Form — für Aufrufer,
        /// die diese Normalisierung schon durchlaufen haben (z. B. `TitleSearchKey.parse`, dessen
        /// `cleanedTitle` selbst aus `TitleSanitizer.cleaned(...).lowercased()` stammt). Kein
        /// zweiter Bereinigungsdurchlauf nötig — `TitleSanitizer.cleaned` ist zwar idempotent,
        /// ein erneuter Aufruf wäre aber unnötige Arbeit an einer heißen Stelle.
        public init?(alreadyCleanedTitle: String) {
            guard !alreadyCleanedTitle.isEmpty else { return nil }
            self.cleanedTitle = alreadyCleanedTitle
        }

        /// Längstes Leerzeichen-Token — das Kennwort für den Vorfilter (Plan, Befund B): Ein
        /// Qualitäts-Tag mitten im Titel („Avatar 4K The Way of Water") zerreißt die GANZE Nadel
        /// als Teilstring, das längste Wort übersteht das.
        var keyword: String {
            let tokens: [Substring] = cleanedTitle.split(
                separator: Character(" "), omittingEmptySubsequences: true
            )
            return tokens.max(by: { $0.count < $1.count }).map(String.init) ?? cleanedTitle
        }
    }

    /// Vorfilter: Enthält der roh-kleingeschriebene Katalogname eines der Kennwörter? MUSS vor
    /// jedem `TitleSanitizer.cleaned`/`yearHint`-Aufruf laufen — sonst kostet ein Scan über eine
    /// 50.000-Zeilen-Scheibe 50.000 Tokenisierungen für nichts.
    public static func passesKeywordPrefilter(rawNameLowercased: String, needles: Set<Needle>) -> Bool {
        needles.contains { !$0.keyword.isEmpty && rawNameLowercased.contains($0.keyword) }
    }

    /// Film-Regel (Entwurf: „streng, bereinigter Titel UND Jahr ±1"). Ohne verwertbares Jahr —
    /// weder im Katalognamen (`TitleSanitizer.yearHint`) noch über den Alias-Schlüssel
    /// (`aliasYearFallback`, Befund A) — gilt der Titel als Lücke (Plan-Entscheidung 1), auch
    /// wenn der Titel selbst passt.
    public static func matchesMovie(
        rawName: String, needles: Set<Needle>, expectedYear: Int?, aliasYearFallback: Int?
    ) -> Bool {
        guard let expectedYear else { return false }
        let cleaned = TitleSanitizer.cleaned(rawName).lowercased()
        guard needles.contains(where: { $0.cleanedTitle == cleaned }) else { return false }
        guard let catalogYear = TitleSanitizer.yearHint(rawName) ?? aliasYearFallback else { return false }
        return abs(catalogYear - expectedYear) <= 1
    }

    /// Serien-Regel: bereinigter Titel exakt, ohne Jahr (Entwurf: die Jahresregel für Serien
    /// entfällt bewusst — Serien-Titel im Katalog tragen praktisch nie ein Jahr).
    public static func matchesSeries(rawName: String, needles: Set<Needle>) -> Bool {
        let cleaned = TitleSanitizer.cleaned(rawName).lowercased()
        return needles.contains(where: { $0.cleanedTitle == cleaned })
    }
}
