import Foundation
import IPTVModels

/// B-519: Positionsunabhängige Erkennung der Sprach-/Länder-/Regions-Marke in einem
/// Kategorie-/Gruppennamen — für die Sprach-Filter-Pillen (B-441). EIGENES, breites Vokabular,
/// bewusst getrennt vom TMDB-Strip-Pfad in `TitleSanitizer` (dort würde `IT` einen echten
/// Filmtitel „It: Chapter Two" strippen). Provider-Code-Modell: nur echte Schreibvarianten
/// verschmelzen (`USA→US`, `CRO→HR`), `DE`/`AT`/`CH` und `US`/`UK`/`EN` bleiben getrennt.
/// Reine Funktionen (Swift-6-sicher, kein Zustand).
public enum CategoryLanguageTagger {

    /// Kanonischer Code des ersten erkannten Markers, sonst `nil`. Scannt alle per Leerzeichen
    /// getrennten Tokens; ein am Token klebender Trenner (`|DE|`, `US|`, `-DK`, `[DE]`, `DE:`) ist
    /// starke Evidenz; ein nacktes versales Vokabular-Token braucht Kontext-Evidenz (Rand-Position,
    /// Nachbar mit Kleinbuchstabe/Ziffer, oder Trenner-Nachbar).
    public static func code(forGroupName name: String) -> String? {
        let tokens = name.split(separator: " ", omittingEmptySubsequences: true).map(String.init)
        for (index, token) in tokens.enumerated() {
            if let raw = markerCode(token, in: tokens, at: index) {
                return aliasMap[raw] ?? raw
            }
        }
        return nil
    }

    /// Vorkommende Codes eines Bestands, nach Häufigkeit absteigend (Tie-Break alphabetisch) —
    /// für die Pillen-Reihenfolge (häufigster zuerst → DE/EN/US vorne).
    public static func rankedCodes(forGroupNames names: [String]) -> [String] {
        var counts: [String: Int] = [:]
        for name in names {
            if let detected = code(forGroupName: name) { counts[detected, default: 0] += 1 }
        }
        return counts.keys.sorted { lhs, rhs in
            let countLHS = counts[lhs] ?? 0, countRHS = counts[rhs] ?? 0
            return countLHS != countRHS ? countLHS > countRHS : lhs < rhs
        }
    }

    /// Kategoriename ohne führende Sprach-/Länder-Marke, für die Reihenüberschriften der
    /// Startseite: „DE | Action“, „DE: Action“, „[DE] Action“, „|DE| Action“, „DE - Action“ und
    /// „DE Action“ werden zu „Action“. Nur eine Marke GANZ VORNE aus demselben Vokabular wie
    /// `code(forGroupName:)`, nur in Versalien und nur zwei bis drei Buchstaben; Marken mitten oder am Ende bleiben stehen.
    /// Bliebe nichts übrig („DE“), kommt der Name unverändert zurück.
    public static func displayName(strippingLeadingMarkerFrom name: String) -> String {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        var rest = Substring(trimmed)
        rest = rest.drop { leadingMarkerSeparators.contains($0) }
        let letters = rest.prefix { $0.isLetter }
        let upper = letters.uppercased()
        // Nur kurze Codes (2–3 Buchstaben): Regionen wie „ASIA“ oder „MULTI“ tragen Inhalt.
        guard (2...3).contains(letters.count), String(letters) == upper, vocabulary.contains(upper) else {
            return name
        }
        let afterMarker = rest.dropFirst(letters.count)
        // Direkt angeklebte Buchstaben gehören zum Wort („DEUTSCH“), nicht zur Marke.
        guard let next = afterMarker.first, leadingMarkerSeparators.contains(next) else {
            return name
        }
        let remainder = afterMarker.drop { leadingMarkerSeparators.contains($0) }
        return remainder.isEmpty ? name : String(remainder)
    }

    /// Wie `displayName(strippingLeadingMarkerFrom:)` für mehrere gleichzeitig gezeigte Namen,
    /// in derselben Reihenfolge. Würden zwei verschiedene Namen danach gleich lauten („DE | Action“
    /// und „EN | Action“), behalten beide ihre Marke; sonst wären die Reihen nicht zu unterscheiden.
    public static func displayNames(strippingLeadingMarkersFrom names: [String]) -> [String] {
        let stripped = names.map { displayName(strippingLeadingMarkerFrom: $0) }
        var originals: [String: Set<String>] = [:]
        for (name, shown) in zip(names, stripped) {
            originals[shown, default: []].insert(name)
        }
        return zip(names, stripped).map { name, shown in
            (originals[shown]?.count ?? 0) > 1 ? name : shown
        }
    }

    /// Zeichen, die eine führende Marke vom eigentlichen Namen trennen.
    private static let leadingMarkerSeparators: Set<Character> = [
        " ", "|", ":", "-", "–", "—", "[", "]", "(", ")", "/", "_", ".", "•", "·",
    ]

    // MARK: - Erkennung

    private static func markerCode(_ token: String, in tokens: [String], at index: Int) -> String? {
        let (bare, hadBoundSeparator) = strippingBoundSeparators(token)
        let upper = bare.uppercased()
        guard bare.count >= 2, bare.allSatisfy(\.isLetter), bare == upper, vocabulary.contains(upper) else {
            return nil
        }
        // Ein am Token klebender Trenner ist starke Evidenz für ein Provider-Tag.
        if hadBoundSeparator { return upper }
        // Nacktes versales Token: Rand-Position ODER Nachbar-Evidenz nötig (sonst Titel-Wort).
        if index == 0 || index == tokens.count - 1 { return upper }
        let others = tokens.enumerated().filter { $0.offset != index }.map(\.element)
        if others.contains(where: { $0.contains(where: \.isLowercase) }) { return upper }
        if others.contains(where: { $0.contains(where: \.isNumber) }) { return upper }
        if others.contains(where: { qualityEvidenceTags.contains($0.uppercased()) }) { return upper }
        if index > 0, separatorTokens.contains(tokens[index - 1]) { return upper }
        if index + 1 < tokens.count, separatorTokens.contains(tokens[index + 1]) { return upper }
        return nil
    }

    /// Löst ein umschließendes `[]`/`()`-Paar sowie führende `|`/`-` und abschließende `|`/`-`/`:`
    /// ab. Liefert den nackten Kern und ob tatsächlich ein Bindungs-Trenner anlag.
    private static func strippingBoundSeparators(_ token: String) -> (bare: String, hadBoundSeparator: Bool) {
        var value = Substring(token)
        var hadSeparator = false
        for (open, close) in [("[", "]"), ("(", ")")]
        where value.hasPrefix(open) && value.hasSuffix(close) && value.count > 2 {
            value = value.dropFirst().dropLast()
            hadSeparator = true
        }
        while let first = value.first, first == "|" || first == "-" {
            value = value.dropFirst()
            hadSeparator = true
        }
        while let last = value.last, last == "|" || last == "-" || last == ":" {
            value = value.dropLast()
            hadSeparator = true
        }
        return (String(value), hadSeparator)
    }

    private static let separatorTokens: Set<String> = ["|", "-"]

    /// Buchstaben-only Qualitäts-Tags als Nachbar-Evidenz für einen Mittel-Code (B-449-Muster
    /// „FILME DE UHD"/„SERIEN EN HD"). Digit-haltige Tags (`4K`/`1080P`/`10BIT`) deckt bereits die
    /// Ziffer-Regel oben ab — hier nur die rein alphabetischen.
    private static let qualityEvidenceTags: Set<String> = ["UHD", "FHD", "HD", "SD", "HDR", "SDR", "HEVC"]

    // MARK: - Daten (kuratiert aus den echten Anbieter-Playlists, B-519-Design)

    /// Nur echte Schreibvarianten desselben Konzepts.
    private static let aliasMap: [String: String] = [
        "USA": "US", "CRO": "HR", "SRB": "RS", "GER": "DE", "ENG": "EN", "RUS": "RU",
        "POL": "PL", "POR": "PT", "NLD": "NL", "FRA": "FR", "ESP": "ES", "ITA": "IT",
        "TUR": "TR", "ARA": "AR", "GB": "UK",
    ]

    /// Kuratierte, bekannte Codes (kanonische + Alias-Quellformen). Müll-/Content-Codes wie
    /// `SPT`/`WC`/`BEE`/`NA` sind bewusst NICHT enthalten → fallen unter „Alle".
    private static let vocabulary: Set<String> = [
        "DE", "EN", "US", "UK", "GB", "AR", "NL", "ES", "FR", "IT", "TR", "PL", "PT", "RU", "RO",
        "BG", "GR", "HU", "CZ", "DK", "BE", "AT", "CH", "AL", "IR", "HR", "RS", "SR", "MK", "KR", "MA",
        "AZ", "AFG", "BIH", "BH", "BA", "CA", "BR", "AU", "NZ", "KO", "UKR", "CY", "FI",
        "LT", "BY", "IS", "NP", "SE", "NO",
        "LAT", "AFR", "ASIA", "EXYU", "CRB", "EU", "MULTI",
        "USA", "CRO", "SRB", "GER", "ENG", "RUS", "POL", "POR", "NLD", "FRA", "ESP", "ITA",
        "TUR", "ARA",
    ]
}
