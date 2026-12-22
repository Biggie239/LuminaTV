import Foundation

/// Lesen des M3U-Attributs `tvg-chno` (B-893 PR 3): die Sendernummer des Anbieters.
///
/// Sie dient nur der Sortierung der Live-Liste (Sender mit Nummer zuerst, aufsteigend). Erlaubt
/// sind ausschließlich ASCII-Ziffern, getrimmt, mit Wert 1 bis 999.999. Alles andere — leer, `0`,
/// negativ, Dezimalzahlen wie `5.1`, Text, mehr als sechs Stellen — gilt als „keine Nummer",
/// statt einen Sender mit einer Fantasiezahl an den Anfang der Liste zu schieben.
public enum TVGChannelNumber {
    /// Größte erlaubte Nummer. Darüber ist es kein Programmplatz mehr, sondern ein Fremdwert.
    public static let maxValue = 999_999

    public static func number(fromAttribute raw: String?) -> Int? {
        guard let raw else { return nil }
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text.utf8.allSatisfy({ (UInt8(ascii: "0")...UInt8(ascii: "9")).contains($0) })
        else { return nil }
        // Führende Nullen (`012`) zählen nicht als Stellen; so bleibt der Überlauf ausgeschlossen.
        let digits = text.drop(while: { $0 == "0" })
        guard digits.count <= 6, let value = Int(digits), (1...maxValue).contains(value) else { return nil }
        return value
    }
}
