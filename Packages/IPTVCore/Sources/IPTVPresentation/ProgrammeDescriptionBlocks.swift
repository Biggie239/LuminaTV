import Foundation

/// Zerlegt eine Sendungsbeschreibung in Leseblöcke (B-890).
///
/// **Wozu:** Auf Apple TV rückt der Fokus blockweise durch den Text; ein einziger sehr langer
/// Absatz (der Feed kennt keine Längengrenze) wäre sonst nicht bis zum Ende lesbar. Dieselben
/// Blöcke setzt das iPhone-Blatt als Absätze.
///
/// **Regel, in dieser Reihenfolge:** ① Zeilenumbrüche trennen Absätze. ② Ein Absatz über der
/// Grenze wird an Satzgrenzen zerlegt und Sätze werden bis zur Grenze zusammengepackt. ③ Ein
/// einzelner Satz über der Grenze wird an Wortgrenzen geteilt. ④ Ein einzelnes Wort über der
/// Grenze wird zeichenweise geteilt (kein Zeichen geht verloren).
///
/// **Zusage:** Es geht kein sichtbares Zeichen verloren; nur Randleerraum der Blöcke und leere
/// Zeilen entfallen. Gezählt wird in `Character`s, damit Umlaute und Emoji nie zerrissen werden.
public enum ProgrammeDescriptionBlocks {
    /// „Rund 400 Zeichen" je Block.
    public static let defaultMaxLength = 400

    public static func split(_ text: String, maxLength: Int = defaultMaxLength) -> [String] {
        let limit = max(1, maxLength)
        var blocks: [String] = []
        let paragraphs = text.split(omittingEmptySubsequences: true, whereSeparator: \.isNewline)
        for paragraph in paragraphs {
            let trimmed = paragraph.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            if trimmed.count <= limit {
                blocks.append(trimmed)
            } else {
                blocks.append(contentsOf: packSentences(of: trimmed, limit: limit))
            }
        }
        return blocks
    }

    /// Sätze eines langen Absatzes bis zur Grenze zusammenpacken.
    private static func packSentences(of paragraph: String, limit: Int) -> [String] {
        var sentences: [String] = []
        paragraph.enumerateSubstrings(
            in: paragraph.startIndex..<paragraph.endIndex, options: .bySentences
        ) { _, _, enclosing, _ in
            // Der umschließende Bereich trägt auch den Leerraum nach dem Satz — nichts geht verloren.
            sentences.append(String(paragraph[enclosing]))
        }
        var blocks: [String] = []
        var current = ""
        func flush() {
            let trimmed = current.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { blocks.append(trimmed) }
            current = ""
        }
        for sentence in sentences {
            if sentence.count > limit {
                flush()
                blocks.append(contentsOf: splitAtWords(sentence, limit: limit))
            } else if (current + sentence).trimmingCharacters(in: .whitespacesAndNewlines).count > limit {
                flush()
                current = sentence
            } else {
                current += sentence
            }
        }
        flush()
        return blocks
    }

    /// Einen überlangen Satz an Wortgrenzen teilen; ein überlanges Wort zeichenweise.
    private static func splitAtWords(_ sentence: String, limit: Int) -> [String] {
        var blocks: [String] = []
        var current = ""
        func flush() {
            let trimmed = current.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { blocks.append(trimmed) }
            current = ""
        }
        // Wörter samt folgendem Leerraum, damit die Teile lückenlos zusammenpassen.
        var tokens: [String] = []
        var token = ""
        var previousWasSpace = false
        for character in sentence {
            let isSpace = character.isWhitespace
            if previousWasSpace && !isSpace {
                tokens.append(token)
                token = ""
            }
            token.append(character)
            previousWasSpace = isSpace
        }
        if !token.isEmpty { tokens.append(token) }

        for word in tokens {
            if word.trimmingCharacters(in: .whitespacesAndNewlines).count > limit {
                flush()
                var chunk = ""
                for character in word.trimmingCharacters(in: .whitespacesAndNewlines) {
                    if chunk.count == limit { blocks.append(chunk); chunk = "" }
                    chunk.append(character)
                }
                current = chunk
            } else if (current + word).trimmingCharacters(in: .whitespacesAndNewlines).count > limit {
                flush()
                current = word
            } else {
                current += word
            }
        }
        flush()
        return blocks
    }
}
