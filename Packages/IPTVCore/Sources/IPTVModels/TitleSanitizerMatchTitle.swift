import Foundation

/// **Vergleichstitel und Jahr für die Titel-Kennung** (B-908, Regel 3.2.6) — bewusst neben
/// `TitleSanitizer`, weil hier eine eigene Frage beantwortet wird: *Sind zwei Namen derselbe
/// Titel?* `cleaned`, `displayTitle` und `yearHint` bleiben unverändert, weil die TMDB-Suche und
/// ihre Zwischenspeicher an ihnen hängen.
extension TitleSanitizer {
    /// Der Vergleichstitel: `cleaned`, dann klein, ohne Diakritika, Satzzeichen als Leerzeichen,
    /// Jahresspannen (`(2007-2009)`) entfernt und Leerzeichen zusammengezogen.
    ///
    /// **Idempotent:** Satzzeichen-zu-Leerzeichen kann neue Wörter erzeugen (`Foo-HD`), die ein
    /// zweiter `cleaned`-Lauf wieder fräße. Deshalb läuft die Bereinigung bis zum Fixpunkt; die
    /// Länge sinkt in jedem Durchgang oder bleibt gleich, die Schleife endet also.
    public static func matchTitle(_ title: String) -> String {
        var current = matchTitleOnce(title)
        // Die Obergrenze ist nur ein Sicherheitsnetz; jede Runde verkürzt oder beendet.
        for _ in 0..<8 {
            let next = matchTitleOnce(current)
            if next == current { break }
            current = next
        }
        return current
    }

    /// Das Jahr für die Kennung: das Klammer-Jahr (`yearHint`), sonst das Anfangsjahr einer
    /// Jahresspanne (`(2007-2009)` → 2007). Nur plausible Jahre (1900–2099) zählen.
    /// Die Spanne gilt **nur hier**; `yearHint` selbst bleibt unverändert.
    public static func identityYear(_ title: String) -> Int? {
        if let hint = yearHint(title), plausibleIdentityYears.contains(hint) { return hint }
        return spanStartYear(in: title)
    }

    private static let plausibleIdentityYears = 1900...2099

    /// „Full HD“ und „Ultra HD“ (mit beliebigem Trenner) als Einheit: `cleaned` kennt nur Einzelwörter und ließe „Full“
    /// stehen, sodass „X Full HD (2020)“ wie „X Full (2020)“ und anders als „X FHD (2020)“
    /// gruppierte. Ein bloßes „Full“ (Titelwort) bleibt unberührt.
    private static func joiningMultiWordQualityTags(_ title: String) -> String {
        // Abkürzung: Die Regex läuft nur, wenn „full“ oder „ultra“ vorkommen kann. Byte-Suche
        // statt `range(of:options:)`, das laut Zeitprofil selbst ein Fünftel kostete (B-908 P2);
        // Nicht-ASCII-Text geht immer durch die Regex (siehe `mayContainMultiWordQualityTag`).
        guard mayContainMultiWordQualityTag(title, "full")
            || mayContainMultiWordQualityTag(title, "ultra") else { return title }
        return title.replacing(multiWordQualityPattern()) { match in
            match.output.1.lowercased() == "full" ? "FHD" : "UHD"
        }
    }

    /// **Notwendige Bedingung** für das Mehrwort-Muster: Kommt das kleingeschriebene ASCII-Wort
    /// `needle` (Groß-/Kleinschreibung egal) als Bytefolge in `text` vor — **oder** steht im Text
    /// überhaupt ein Nicht-ASCII-Byte? Letzteres ist bewusst großzügig: Die Regex faltet mit
    /// Unicode-Regeln, und nur reiner ASCII-Text lässt sich ohne Annahme über diese Faltung
    /// ausschließen. Wer ein Nicht-ASCII-Zeichen trägt, läuft immer durch die Regex.
    static func mayContainMultiWordQualityTag(_ text: String, _ needle: StaticString) -> Bool {
        let pattern = needle.withUTF8Buffer { Array($0) }
        let bytes = Array(text.utf8)
        if bytes.contains(where: { $0 >= 0x80 }) { return true }
        guard !pattern.isEmpty, bytes.count >= pattern.count else { return false }
        for start in 0...(bytes.count - pattern.count) {
            var matches = true
            for offset in pattern.indices where bytes[start + offset] | 0x20 != pattern[offset] {
                matches = false
                break
            }
            if matches { return true }
        }
        return false
    }

    /// Funktion statt `static let`, weil `Regex` unter strict concurrency nicht `Sendable` ist.
    private static func multiWordQualityPattern() -> Regex<(Substring, Substring)> {
        // Trenner wie bei `VersionQuality.detect`: alles, was weder Buchstabe noch Ziffer ist
        // („Full HD“, „Full-HD“, „Full – HD“, „Ultra / HD“).
        /\b(full|ultra)[^\p{L}\p{N}]+hd\b/.ignoresCase()
    }

    private static func matchTitleOnce(_ title: String) -> String {
        let cleaned = removingYearSpans(cleaned(joiningMultiWordQualityTags(title)))
        let folded = cleaned.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil).lowercased()
        var result = ""
        var lastWasSpace = true
        for character in folded {
            if character.isLetter || character.isNumber {
                result.append(character)
                lastWasSpace = false
            } else if !lastWasSpace {
                result.append(" ")
                lastWasSpace = true
            }
        }
        return result.trimmingCharacters(in: .whitespaces)
    }

    /// `(2007-2009)`, `(2007–2009)`, `(2007 - )`, `[2007-]`: Klammer um zwei Jahre mit
    /// Strich (auch Halbgeviert/Geviert), das zweite Jahr darf fehlen.
    ///
    /// **Die Semantik ist die des Regex-Musters** (`yearSpanPattern`, Regelfassung 1 der Kennung):
    /// `\d` und `\s` sind Unicode-Klassen, auch `(2007-٢٠٠٩)` ist eine Spanne. Ein handgeschriebener
    /// Scanner änderte das still; deshalb entscheidet die Regex, und davor steht nur
    /// ein **nachweislich notwendiger** Vorfilter (`mayContainYearSpan`), der das Zeitprofil hält.
    static func yearSpanMatches(in text: String) -> [(range: Range<String.Index>, start: Int)] {
        guard mayContainYearSpan(text) else { return [] }
        return text.matches(of: yearSpanPattern()).compactMap { match in
            guard let start = Int(match.output.1), plausibleIdentityYears.contains(start) else { return nil }
            return (match.range, start)
        }
    }

    /// **Notwendig** für `yearSpanPattern`: eine öffnende Klammer, danach (Leerraum und) ein
    /// Jahresziffern-Zeichen, danach einer der drei Striche — in dieser Reihenfolge der
    /// Unicode-Skalare. Reiner ASCII-Text braucht dafür eine ASCII-Ziffer; jedes Nicht-ASCII-Zeichen
    /// zählt großzügig als mögliche Ziffer, damit die Regex über Unicode-Ziffern entscheidet und
    /// nicht dieser Vorfilter.
    static func mayContainYearSpan(_ text: String) -> Bool {
        var seenBracket = false
        var seenDigit = false
        for scalar in text.unicodeScalars {
            switch scalar {
            case "(", "[":
                seenBracket = true
            case "-", "\u{2013}", "\u{2014}":
                if seenDigit { return true }
            default:
                if seenBracket, !seenDigit, scalar.value >= 0x80 || ("0"..."9").contains(scalar) {
                    seenDigit = true
                }
            }
        }
        return false
    }

    /// Funktion statt `static let`, weil `Regex` unter strict concurrency nicht `Sendable` ist.
    private static func yearSpanPattern() -> Regex<(Substring, Substring)> {
        /[(\[]\s*(\d{4})\s*[-–—]\s*(?:\d{4})?\s*[)\]]/
    }

    static func removingYearSpans(_ text: String) -> String {
        var result = text
        for span in yearSpanMatches(in: text).reversed() {
            result.replaceSubrange(span.range, with: " ")
        }
        return result
    }

    private static func spanStartYear(in text: String) -> Int? {
        yearSpanMatches(in: text).first?.start
    }
}
