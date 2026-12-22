import Foundation

/// Initialen eines Senders als Ersatz für ein fehlendes oder unerreichbares Logo (B-900).
///
/// **Warum nicht einfach die ersten Buchstaben.** Live-Namen bleiben bei uns bewusst roh
/// (`TitleSanitizer.catalogTitle(_:isLive:)`, B-716) und tragen bei IPTV-Anbietern fast immer
/// ein Länder- oder Paketpräfix: „DE| SKY SPORT AUSTRIA 1 FHD*“, „- NO EVENT STREAMING - | 8K
/// EXCLUSIVE | DE: LEAGUES FOOTBALL PPV 5“. Naiv genommen hieße fast jeder deutsche Sender „DS“.
///
/// Regel, bewusst schlicht:
/// 1. Nur der Teil nach dem **letzten** `|` zählt — dort steht der eigentliche Name.
/// 2. Ein führendes Kürzel aus zwei bis drei Buchstaben mit Doppelpunkt („DE:“) fällt weg.
/// 3. Qualitätsangaben (`TitleSanitizer.isQualityTag`: HD, FHD, 4K, HEVC …) und Wörter ohne
///    Buchstaben oder Ziffern am Anfang (Hochstellungen wie „ᴿᴬᵂ“, Satzzeichen) fallen weg.
/// 4. Zwei Wörter oder mehr: je der erste Buchstabe der ersten beiden. Ein Wort: seine ersten
///    zwei Zeichen. Alles in Großbuchstaben.
/// 5. Bleibt nichts übrig: `nil` — dann zeigt die Kachel das allgemeine TV-Symbol.
public enum ChannelInitials {
    public static func make(from name: String) -> String? {
        var core = Substring(name)
        if let lastBar = core.lastIndex(of: "|") {
            core = core[core.index(after: lastBar)...]
        }
        var words = core
            .split(whereSeparator: { $0.isWhitespace })
            .map(String.init)
        if let first = words.first, isRegionPrefix(first) {
            words.removeFirst()
        }
        let usable = words.filter { word in
            guard let head = word.unicodeScalars.first, startsWithLetterOrDigit(head) else {
                return false
            }
            return !TitleSanitizer.isQualityTag(word)
        }
        guard let first = usable.first else { return nil }
        let initials: String
        if usable.count >= 2 {
            initials = String(first.prefix(1)) + String(usable[1].prefix(1))
        } else {
            initials = String(first.filter { $0.isLetter || $0.isNumber }.prefix(2))
        }
        let result = initials.uppercased()
        return result.isEmpty ? nil : result
    }

    /// „DE:“, „UK:“, „USA:“ — zwei bis drei Buchstaben und ein abschließender Doppelpunkt.
    private static func isRegionPrefix(_ word: String) -> Bool {
        guard word.hasSuffix(":") else { return false }
        let letters = word.dropLast()
        return (2...3).contains(letters.count) && letters.allSatisfy(\.isLetter)
    }

    /// Nur echte Buchstaben und Dezimalziffern zählen als Anfang. Hochgestellte Zeichen („ᴿᴬᵂ“,
    /// „⁶⁰ᶠᵖˢ“ — Kategorien „Lm“ und „No“) stehen bei IPTV-Anbietern für Kennzeichen wie „RAW“
    /// oder „60 fps“, nicht für den Namen.
    private static func startsWithLetterOrDigit(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.properties.generalCategory {
        case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .otherLetter, .decimalNumber:
            true
        default:
            false
        }
    }
}
