import Foundation

/// B-822 PR 5a-2 — die EINE Regel, wann eine vom Anbieter gelieferte Wertung als Wertung gilt.
///
/// Der Anbieter schickt die Wertung als Zeichenkette in beliebiger Schreibweise (`"7.5"`, `"7,5"`,
/// `"8"`, `"0"`, `""`, mal Text). Die Regel steht hier und nicht an zwei Orten: Beim Import
/// entscheidet sie, was in die Katalogzeile kommt, beim Anzeigen (`PosterRatingBadge`) schützt
/// dieselbe Regel vor alten oder von Hand gebauten Werten.
///
/// - Gültig ist ein Wert größer 0 bis einschließlich 10.
/// - Das Komma zählt als Dezimalpunkt.
/// - Gespeichert und angezeigt wird immer mit genau einer Nachkommastelle (`"8"` wird `"8.0"`).
/// - Mehr Nachkommastellen werden kaufmännisch auf eine gerundet (`"7.335"` wird `"7.3"`,
///   `"7.25"` wird `"7.3"`; Nutzerentscheid 2026-10-15). Ergibt die Rundung `0.0`, gibt es keine Wertung.
/// - `0`, Werte über 10, leere Werte, Text und Exponentenschreibweise ergeben `nil`: lieber kein
///   Abzeichen als eines, das etwas anderes behauptet, als der Anbieter meinte.
public enum ProviderRating {
    public static func normalized(_ raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else { return nil }
        let parts = trimmed.split(
            omittingEmptySubsequences: false, whereSeparator: { $0 == "." || $0 == "," }
        )
        guard parts.count <= 2,
              let whole = parts.first, !whole.isEmpty, whole.allSatisfy(\.isASCIIDigit)
        else { return nil }
        if parts.count == 2 {
            guard let fraction = parts.last, !fraction.isEmpty,
                  fraction.allSatisfy(\.isASCIIDigit) else { return nil }
        }
        let canonical = trimmed.replacingOccurrences(of: ",", with: ".")
        // `Decimal` statt `Double`: Binär ist 7.25 genau darstellbar und `%.1f` rundete zur geraden
        // Ziffer (7.2); kaufmännisch heißt 7.3.
        guard var value = Decimal(string: canonical, locale: Locale(identifier: "en_US_POSIX")),
              value > 0, value <= 10 else { return nil }
        var rounded = Decimal()
        NSDecimalRound(&rounded, &value, 1, .plain)
        guard rounded > 0 else { return nil }
        return String(format: "%.1f", NSDecimalNumber(decimal: rounded).doubleValue)
    }
}

private extension Character {
    var isASCIIDigit: Bool { ("0"..."9").contains(self) }
}
