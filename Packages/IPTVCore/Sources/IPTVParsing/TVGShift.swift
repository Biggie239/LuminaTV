import Foundation

/// Umrechnung des M3U-Attributs `tvg-shift` (B-893 PR 2) in Sekunden.
///
/// Bedeutung wie bei Kodi/IPTV Simple: Die XMLTV-Sendungen der Kennung gelten für diesen Sender um
/// N Stunden verschoben — angezeigte Zeit = XMLTV-Zeit + N Stunden. Der Wert steht in Stunden mit
/// Vorzeichen und Dezimalstelle (`+1`, `-2`, `1.5`, `1,5`).
public enum TVGShift {
    /// Größter erlaubter Betrag in Stunden. Alles darüber ist ein Tippfehler der Playlist, kein
    /// Zeitzonenversatz — es wird ignoriert statt das Programm um einen Tag zu verschieben.
    static let maxHours = 14.0

    /// Sekunden Versatz oder `nil` bei leerem Wert, Unsinn und über ±14 Stunden. **`0` bleibt `0`**
    /// (kein `nil`): Ein Eintrag mit `tvg-shift="0"` hebt damit die Kopf-Vorgabe auf. Erst der
    /// Parser macht aus 0 am fertigen Eintrag wieder „kein Versatz".
    public static func seconds(fromAttribute raw: String?) -> Int? {
        guard let raw else { return nil }
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        // Nur Vorzeichen, Ziffern und EIN Dezimaltrenner — `Double(_:)` nähme sonst auch
        // `0x1p3`, `1e1`, `inf` und `nan` an.
        text = text.replacingOccurrences(of: ",", with: ".")
        var body = Substring(text)
        if body.first == "+" || body.first == "-" { body = body.dropFirst() }
        guard !body.isEmpty,
              body.allSatisfy({ $0.isASCII && ($0.isNumber || $0 == ".") }),
              body.filter({ $0 == "." }).count <= 1,
              body.contains(where: \.isNumber),
              let hours = Double(text), abs(hours) <= maxHours else { return nil }
        let seconds = Int((hours * 3600).rounded())
        return seconds
    }
}
