import Foundation

/// **Text hinter dem Klammer-Jahr** (B-760) — bewusst neben `TitleSanitizer`, damit die
/// Bereinigung unter ihrer Längengrenze bleibt, und weil hier eine eigene Frage beantwortet
/// wird: *Wo endet der Werktitel?*
///
/// Ein Teilkatalog des großen Testanbieters hängt hinter das Erscheinungsjahr weiteren Text —
/// Darsteller (`The Hunted (2003) BENICIO DEL TORO`), Reihen (`… JAMES BOND 16`) oder
/// Sprachhinweise (`… (UKRAINIAN ENG-SUB)`). Das kostete **doppelt**: `yearHint` prüft nur das
/// LETZTE Token, fand dort den Darstellernamen und lieferte deshalb gar kein Jahr; und der
/// ganze Rattenschwanz ging als Suchbegriff an die Bilddatenbank.
///
/// **Ausgezählt und ausprobiert am 2026-09-02, nicht geschätzt:** 5.619 eindeutige Suchnamen
/// tragen diese Form. Eine Stichprobe von 300 kam mit dem heutigen Verhalten auf **2,0 %**
/// Plakate, mit dieser Regel auf **96,7 %**. Die zweite Testquelle kennt die Form nicht
/// (0 von 16.695 Suchnamen) — dort kann die Regel nichts kaputt machen.
///
/// **Der Zuschnitt ist eng gehalten**, weil ein Schnitt mitten im Titel mehr zerstören kann als
/// ein weggelassenes Endtoken: Es braucht einen Titel VOR dem Jahr, eine plausible Jahreszahl
/// und einen Rest, der keine Folgennummer ist.
extension TitleSanitizer {
    /// Der Suchschlüssel endet vor dem Jahr — Jahr und Anhang fallen beide.
    static func truncatingAtEmbeddedYear(_ tokens: [String]) -> [String] {
        guard let index = embeddedYearIndex(tokens) else { return tokens }
        return Array(tokens[..<index])
    }

    /// Der sichtbare Titel endet hinter dem Jahr — nur der Anhang fällt. Das Jahr gehört zur
    /// Auskunft und unterscheidet Fassungen (dieselbe Begründung wie in `displayTitle`).
    ///
    /// **Eine Qualitätsangabe aus dem Anhang wird gerettet**, nicht weggeschnitten: `The Pitt
    /// (2025) 4K` wird zu `The Pitt 4K (2025)`, nicht zu `The Pitt (2025)`. Ohne diese Rettung
    /// verlören allein bei den Testquellen 3.277 Zeilen ihre Qualitätsangabe und 1.226 Filme
    /// bekämen einen Namen, den ein anderer Eintrag schon trägt — genau der Zielkonflikt, für
    /// den B-716 `reinsertingQualityTags` eingeführt hat.
    static func truncatingAfterEmbeddedYear(_ tokens: [String]) -> [String] {
        guard let index = embeddedYearIndex(tokens) else { return tokens }
        return reinsertingQualityTags(Array(tokens[...index]), qualityTags(inTail: tokens[(index + 1)...]))
    }

    /// **Welche Fassungsangaben im Anhang stecken** — einzeln stehende Tokens und
    /// Klammergruppen, die *ausschließlich* aus Qualitätsangaben bestehen.
    ///
    /// Die Gruppenregel ist nötig, weil das Trennen an Leerzeichen Gruppen zerreißt:
    /// `(FHD HEVC)` wird zu `(FHD` und `HEVC)`, `(MULTI SUB)` zu `(MULTI` und `SUB)`. Beide
    /// beginnen mit einem Wort aus der Qualitätsliste — aber nur die erste Gruppe *ist* eine
    /// Fassungsangabe. Würde man Bruchstücke einzeln retten, entstünde `The Dink MULTI (2026)`;
    /// verwürfe man Gruppen ganz, verlören 542 Zeilen ihre Auflösung und 153 Filme hießen wie
    /// ein anderer Eintrag. Dieselbe Regel wie bei den zusammengesetzten Präfixen aus B-716:
    /// ein Kompositum fällt nur, wenn **alle** Teile bekannte Tags sind.
    private static func qualityTags(inTail tail: ArraySlice<String>) -> [String] {
        var found: [String] = []
        var group: [String] = []
        for token in tail {
            let opensGroup = token.hasPrefix("(") || token.hasPrefix("[")
            let closesGroup = token.hasSuffix(")") || token.hasSuffix("]")
            if group.isEmpty, opensGroup, !closesGroup {
                group = [token]
                continue
            }
            if !group.isEmpty {
                group.append(token)
                guard closesGroup else { continue }
                if group.allSatisfy(isQualityTag) { found += group.map(bareQualityTag) }
                group = []
                continue
            }
            if isQualityTag(token) { found.append(bareQualityTag(token)) }
        }
        // Eine nie geschlossene Gruppe ist kein Kompositum, sondern ein kaputter Titel.
        return found
    }

    /// `(4K)` → `4K`. `reinsertingQualityTags` vergleicht gegen versale, klammerlose Tokens.
    private static func bareQualityTag(_ token: String) -> String {
        token.trimmingCharacters(in: CharacterSet(charactersIn: "()[]|:")).uppercased()
    }

    /// Das eingebettete Jahr — die Zahl, die `yearHint` am Titelende nicht finden kann.
    static func embeddedYear(_ tokens: [String]) -> Int? {
        guard let index = embeddedYearIndex(tokens) else { return nil }
        return plausibleParenthesizedYear(tokens[index])
    }

    /// Position des ersten eingebetteten Klammer-Jahres.
    ///
    /// **Das erste gewinnt**, nicht das letzte: `Idiots Deluxe (1945) (Color) THREE STOOGES`
    /// endet beim ersten Jahr; jede weitere Klammer dahinter gehört schon zum Anhang. Dieselbe
    /// Wahl trifft `SeriesGrouping.derive` beim Episodenmarker, und aus demselben Grund —
    /// Bestimmtheit.
    private static func embeddedYearIndex(_ tokens: [String]) -> Int? {
        // Mindestens ein Token davor UND eines dahinter: ohne Titel bliebe nichts übrig,
        // ohne Anhang ist es das bekannte Jahr am Titelende (B-724/B-725, unverändert).
        guard tokens.count > 2 else { return nil }
        for index in 1..<(tokens.count - 1) where plausibleParenthesizedYear(tokens[index]) != nil {
            guard !containsEpisodeMarker(tokens[(index + 1)...]) else { return nil }
            // Vor dem Jahr muss ein echter Titel stehen, nicht nur eine Qualitätsangabe:
            // `4K (2006) JAMES BOND 22` ergäbe sonst einen leeren Suchbegriff — und ein leerer
            // Suchschlüssel heißt „gar nicht erst nachschlagen", nicht „ohne Jahr suchen".
            guard tokens[..<index].contains(where: { !isQualityTag($0) }) else { return nil }
            return index
        }
        return nil
    }

    /// `"(2019)"` → `2019`; alles außerhalb von 1900–2099 → `nil`.
    ///
    /// Strenger als die Prüfung am Titelende, und das mit Absicht: Dort kostet ein Fehlgriff
    /// ein überflüssig entferntes Endtoken, hier den halben Titel. `Apollo (13) Mission` und
    /// `Zimmer (1234) im Hotel` sollen unangetastet bleiben.
    private static func plausibleParenthesizedYear(_ token: String) -> Int? {
        guard token.hasPrefix("("), token.hasSuffix(")") else { return nil }
        let inner = token.dropFirst().dropLast()
        guard inner.count == 4, let year = Int(inner), (1900...2099).contains(year) else { return nil }
        return year
    }

    /// **Die Folgennummer wiegt schwerer als das Plakat.** Steht hinter dem Jahr noch
    /// `S01 E01`, ist der Rest kein Anbieter-Anhang, sondern die Angabe, für die eine
    /// Episodenzeile überhaupt da ist — etwa im Download-Regal. Dann bleibt der Titel, wie
    /// er ist. Der Serienweg verliert dadurch nichts: Er trennt den Serientitel schon vor
    /// dieser Bereinigung am Marker ab (`SeriesGrouping.derive`).
    ///
    /// Geprüft wird der **zusammengefügte** Rest, nicht Token für Token: `S01 E01` steht in
    /// den echten Playlists mit Leerzeichen zwischen Staffel und Folge.
    private static func containsEpisodeMarker(_ tail: ArraySlice<String>) -> Bool {
        let text = tail.joined(separator: " ")
        // Vorfilter (B-908 P2, Zeitprofil): Das Regex-Literal wird bei jedem Aufruf neu übersetzt
        // und kostete im Import-Vorlauf rund ein Fünftel. Der Vorfilter ist nachweislich notwendig
        // (`mayContainEpisodeMarker`): Das Ergebnis bleibt exakt gleich, nur seltener teuer.
        guard mayContainEpisodeMarker(text) else { return false }
        return text.firstMatch(of: episodeMarkerPattern()) != nil
    }

    /// **Notwendige Bedingung** für `episodeMarkerPattern`: ein `S`/`s`, auf das direkt eine
    /// ASCII-Ziffer folgt — **oder** ein Nicht-ASCII-Zeichen irgendwo im Text. Letzteres ist
    /// bewusst großzügig: `\d` der Regex ist eine Unicode-Klasse, und nur reiner ASCII-Text lässt
    /// sich ohne Annahme darüber ausschließen. Nicht-ASCII-Text geht immer durch die Regex.
    static func mayContainEpisodeMarker(_ text: String) -> Bool {
        var previousWasS = false
        for byte in text.utf8 {
            if byte >= 0x80 { return true }
            if previousWasS, byte >= 0x30, byte <= 0x39 { return true }
            previousWasS = byte == 0x53 || byte == 0x73
        }
        return false
    }

    // swiftlint:disable large_tuple
    /// Dasselbe Muster wie `SeriesGrouping.derive` — dort liegt es im höheren Modul, hier
    /// wird es gebraucht, bevor es das gibt. Funktion statt `static let`, weil `Regex` unter
    /// strict concurrency nicht `Sendable` ist.
    private static func episodeMarkerPattern() -> Regex<(Substring, Substring, Substring)> {
        /[Ss](\d{1,2})[\s._-]{0,3}[Ee](\d{1,3})/
    }
    // swiftlint:enable large_tuple
}
