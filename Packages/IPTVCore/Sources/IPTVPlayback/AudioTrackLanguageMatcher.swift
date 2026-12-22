import Foundation
import IPTVModels

/// Ordnet eine bevorzugte Sprache einer konkreten Tonspur zu (B-810).
///
/// Spurennamen aus IPTV-Streams sind unzuverlässig beschriftet — mal „Deutsch", mal „ger", mal
/// „[DE] German". Diese reine Funktion erkennt bekannte Schreibweisen und liefert die erste
/// passende Spur; findet sie keine, bleibt der Aufrufer bei der Player-Vorgabe.
///
/// **Kurze Codes sind gebunden**: Freie Tokens wie `de`/`en`/`es` träfen sonst
/// AlltagsWörter anderer Sprachen („Piste de cinéma", „Stereo en Surround"). Codes bis drei
/// Buchstaben gelten nur als kompletter Name oder in Klammern/Trennern; längere Aliase bleiben
/// freie Tokens und Teilstrings — dieselbe Lehre wie bei `CategoryLanguageTagger`.
public enum AudioTrackLanguageMatcher {

    /// Erste Spur, deren Name zur bevorzugten Sprache passt. `automatic` und leere Listen
    /// liefern `nil` — der Aufrufer ändert dann nichts.
    public static func preferredTrack(
        among tracks: [MediaTrackChoice],
        language: PreferredAudioLanguage
    ) -> MediaTrackChoice? {
        guard language != .automatic, !tracks.isEmpty else { return nil }
        let aliases = Self.aliases(for: language)
        return tracks.first { track in
            matches(trackName: track.name, aliases: aliases)
        }
    }

    /// Ob ein Spurename eines der Aliase trägt — für Tests und AVKit-Auswahl nach Anzeigename.
    public static func matches(trackName: String, language: PreferredAudioLanguage) -> Bool {
        guard language != .automatic else { return false }
        return matches(trackName: trackName, aliases: aliases(for: language))
    }

    /// Ob der VLC-Pfad die Einmal-Marke setzen darf (B-810, PR #528).
    ///
    /// Bei Vorgabe oder Treffer: ja. Bei Fehltreffer: nein — sonst würde eine frühe, unvollständige
    /// Spur-Liste die Einstellung für den Titel verbrauchen, bevor `.esAdded` die Sprache nachreicht.
    public static func shouldMarkPreferredAudioApplied(
        preference: PreferredAudioLanguage,
        matchFound: Bool
    ) -> Bool {
        preference == .automatic || matchFound
    }

    // MARK: - Erkennung

    private static let shortAliasMaxLength = 3

    private static func matches(trackName: String, aliases: Set<String>) -> Bool {
        let normalized = normalize(trackName)
        if aliases.contains(normalized) { return true }

        let shortAliases = aliases.filter { $0.count <= shortAliasMaxLength }
        let longAliases = aliases.filter { $0.count > shortAliasMaxLength }

        if matchesBoundShortCode(in: normalized, shortAliases: shortAliases) { return true }

        let tokens = normalized
            .split { !$0.isLetter && !$0.isNumber }
            .map(String.init)
            .filter { !$0.isEmpty }
        if tokens.contains(where: { longAliases.contains($0) }) { return true }

        return longAliases.contains { alias in
            normalized.contains(alias)
        }
    }

    /// Kurze Codes nur als ganzer Name oder in gebundenen Formen (`[de]`, `(deu)`, `|en|`).
    private static func matchesBoundShortCode(in normalized: String, shortAliases: Set<String>) -> Bool {
        guard !shortAliases.isEmpty else { return false }
        if shortAliases.contains(normalized) { return true }

        let tokens = normalized.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        for token in tokens {
            let (bare, wasBound) = strippingBoundSeparators(token)
            guard wasBound, shortAliases.contains(bare) else { continue }
            return true
        }

        // Ohne Leerzeichen: „Track1(eng)“ / „Audio[DE]“ — gebundene Form irgendwo im String.
        for alias in shortAliases {
            let wrapped = [
                "[\(alias)]", "(\(alias))", "|\(alias)|", "/\(alias)/",
                "-\(alias)-", "_\(alias)_", ".\(alias).",
            ]
            if wrapped.contains(where: { normalized.contains($0) }) { return true }
        }
        return false
    }

    /// Löst umschließende `[]`/`()` sowie führende/abschließende `|`/`-`/`:` — analog
    /// `CategoryLanguageTagger`, damit `[DE]` und `(eng)` als gebundene Kurzcodes zählen.
    private static func strippingBoundSeparators(_ token: String) -> (bare: String, wasBound: Bool) {
        var value = Substring(token)
        var wasBound = false
        for (open, close) in [("[", "]"), ("(", ")")]
        where value.hasPrefix(open) && value.hasSuffix(close) && value.count > 2 {
            value = value.dropFirst().dropLast()
            wasBound = true
        }
        while let first = value.first, first == "|" || first == "-" {
            value = value.dropFirst()
            wasBound = true
        }
        while let last = value.last, last == "|" || last == "-" || last == ":" {
            value = value.dropLast()
            wasBound = true
        }
        return (normalize(String(value)), wasBound)
    }

    private static func normalize(_ raw: String) -> String {
        raw
            .folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .lowercased()
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Bekannte Schreibweisen je Code — einmal normalisiert abgelegt, damit Diakritika nicht als
    /// tote Einträge neben der gefalteten Spurennorm stehen.
    private static func aliases(for language: PreferredAudioLanguage) -> Set<String> {
        let raw: Set<String>
        switch language {
        case .automatic:
            raw = []
        case .de:
            raw = ["de", "deu", "ger", "german", "deutsch", "deutsche", "deutschsprachig", "aleman", "allemand"]
        case .en:
            raw = ["en", "eng", "english", "englisch", "anglais", "ingles", "uk", "us", "usa", "gb"]
        case .fr:
            raw = ["fr", "fra", "fre", "french", "franzosisch", "francais"]
        case .es:
            raw = ["es", "spa", "spanish", "spanisch", "espanol", "castellano"]
        case .it:
            raw = ["it", "ita", "italian", "italienisch", "italiano"]
        case .tr:
            raw = ["tr", "tur", "turkish", "turkisch", "turkce"]
        case .pl:
            raw = ["pl", "pol", "polish", "polnisch", "polski"]
        case .ru:
            raw = ["ru", "rus", "russian", "russisch", "русский"]
        case .nl:
            raw = ["nl", "nld", "dut", "dutch", "niederlandisch", "nederlands", "flemish"]
        case .pt:
            raw = ["pt", "por", "portuguese", "portugiesisch", "portugues", "brazilian", "brasilianisch"]
        case .ar:
            raw = ["ar", "ara", "arabic", "arabisch", "عربي", "العربية"]
        }
        return Set(raw.map(normalize))
    }
}
