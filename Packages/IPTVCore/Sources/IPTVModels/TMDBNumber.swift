import Foundation

/// **Die TMDB-Nummer eines Anbieter-Eintrags** (B-908, Regel 3.2.1) — als reine Funktion.
///
/// Panels liefern die Nummer verunstaltet: `835767-`, `/793961`, `0`, leer. Der frühere
/// Dekodierer warf alles weg, was sich nicht als Zahl lesen ließ; hier zählt der **eine
/// zusammenhängende Ziffernblock**. Zwei getrennte Blöcke (`12/34`) ergeben bewusst keine
/// Nummer, weil ein bloßes Herausfiltern der Ziffern daraus die fremde Nummer 1234 machen würde.
public enum TMDBNumber {
    /// Die Nummer hinter einem Rohwert, sonst `nil`.
    ///
    /// - `0`, leer und alles ohne Ziffer ergeben keine Nummer.
    /// - Genau ein zusammenhängender Ziffernblock zählt; Zeichen davor und dahinter werden
    ///   ignoriert (`835767-`, `/793961`).
    /// - Ein Nachkommateil aus lauter Nullen (`123.0`) ist dieselbe Zahl wie vorher
    ///   (der alte Dekodierer las ihn über `Double`) und bleibt deshalb gültig.
    /// - Eine Zahl, die nicht in `Int` passt, ergibt keine Nummer.
    public static func normalized(_ raw: String) -> Int? {
        var text = Substring(raw.trimmingCharacters(in: .whitespacesAndNewlines))
        // `123.0` / `123.00`: derselbe Wert wie `123`, kein zweiter Block.
        if let dot = text.firstIndex(of: "."),
           text[text.index(after: dot)...].allSatisfy({ $0 == "0" }),
           text[text.index(after: dot)...].isEmpty == false,
           text[..<dot].allSatisfy(\.isASCIIDigit), !text[..<dot].isEmpty {
            text = text[..<dot]
        }
        var block = ""
        var closed = false
        var previous: Character?
        for character in text {
            if character.isASCIIDigit {
                if closed { return nil }
                // Ein Minus vor dem Block ist ein Vorzeichen, kein Zierzeichen — auch durch
                // Leerraum abgesetzt: „-5“ und „- 5“ sind negative Zahlen, nicht die fremde
                // Nummer 5.
                if block.isEmpty, previous == "-" || previous == "−" { return nil }
                block.append(character)
            } else if !block.isEmpty {
                closed = true
            }
            // `previous` ist das letzte Zeichen vor dem Block, das kein Leerraum ist.
            if !character.isWhitespace { previous = character }
        }
        guard !block.isEmpty, let value = Int(block), value > 0 else { return nil }
        return value
    }

    /// Eine bereits als Zahl gelieferte Nummer: nur positive Werte zählen.
    public static func normalized(_ number: Int) -> Int? {
        number > 0 ? number : nil
    }

    /// Eine als Gleitkommazahl gelieferte Nummer: nur ganzzahlige, positive Werte zählen.
    /// `123.0` ist 123, `123.5` ist keine Nummer, genau wie der Text `"123.5"`.
    public static func normalized(_ number: Double) -> Int? {
        guard number.isFinite, number == number.rounded(.towardZero), let value = Int(exactly: number) else {
            return nil
        }
        return normalized(value)
    }
}

private extension Character {
    /// Nur `0`–`9`; `isNumber` ließe auch arabisch-indische Ziffern und Brüche zu.
    var isASCIIDigit: Bool { ("0"..."9").contains(self) }
}

/// **Das `tmdb`-Feld eines Anbieter-Datensatzes, so wie der Import es liest** — einzige
/// Dekodierregel für Text, Ganzzahl, Gleitkomma, Boolean und `null`. Der
/// Xtream-Dekodierer und die Messung nutzen genau diesen Typ, damit derselbe Datensatz
/// überall dieselbe Nummer ergibt.
public struct TMDBNumberField: Decodable, Sendable, Equatable {
    public let value: Int?

    public init(value: Int?) {
        self.value = value
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            value = nil
        } else if (try? container.decode(Bool.self)) != nil, (try? container.decode(Int.self)) == nil {
            // JSON-`true`/`false` ist keine Nummer (Foundation läse `true` sonst als 1).
            value = nil
        } else if let intValue = try? container.decode(Int.self) {
            value = TMDBNumber.normalized(intValue)
        } else if let stringValue = try? container.decode(String.self) {
            value = TMDBNumber.normalized(stringValue)
        } else if let doubleValue = try? container.decode(Double.self) {
            value = TMDBNumber.normalized(doubleValue)
        } else {
            value = nil
        }
    }
}
