import Foundation

/// **Nachgestellte Regionalklammern** (B-725) — bewusst neben `TitleSanitizer`, damit die
/// Bereinigung unter ihrer Längengrenze bleibt.
///
/// Die Endklammer ist kein Sprach-Tag. Eine Liste, die `US` und `UK` kennt, aber nicht
/// `CA`, `GB` oder `KR`, hat genau diese Titel das Poster gekostet: Die Klammer blieb das
/// letzte Token, und das Jahr davor wurde unsichtbar.
extension TitleSanitizer {
    /// Jede Klammer aus zwei bis drei Großbuchstaben am Titelende fällt — ohne Liste.
    /// Nur das letzte Token: Führende Tags, nackte Endkürzel und die Sprach-Pillen bleiben
    /// an der strengen Sprachliste. Preis: Eine Endklammer, die zum Titel gehört, fällt mit.
    static func strippingTrailingRegionalBrackets(_ tokens: [String]) -> [String] {
        var tokens = tokens
        while tokens.count > 1, let last = tokens.last, isTrailingRegionalBracket(last) {
            tokens.removeLast()
        }
        return tokens
    }

    /// `(CA)` / `[KR]` — zwei bis drei versale Buchstaben, sonst nichts. Länge und Versal
    /// reichen hier, weil die Stelle (Titelende) die Evidenz trägt, nicht eine Länderliste.
    private static func isTrailingRegionalBracket(_ token: String) -> Bool {
        for (open, close) in [("[", "]"), ("(", ")")]
            where token.hasPrefix(open) && token.hasSuffix(close) && token.count > 2 {
            let inner = String(token.dropFirst().dropLast())
            if (2...3).contains(inner.count),
               inner == inner.uppercased(),
               inner.allSatisfy(\.isLetter) {
                return true
            }
        }
        return false
    }
}
