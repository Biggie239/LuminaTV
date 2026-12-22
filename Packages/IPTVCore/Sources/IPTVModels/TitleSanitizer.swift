import Foundation

/// Bereinigt Provider-typische Zusatz-Tags aus Playlist-/Panel-Titeln, damit die TMDB-Suche
/// (B-312-Fallback, wenn keine `tmdbID` vorliegt) einen sauberen Suchtitel bekommt. Reine
/// Wert-Transformation ohne I/O — keine Netzwerk-/Panel-Kenntnis, leicht testbar.
///
/// **Wohnt seit B-724 in `IPTVModels`, nicht mehr in `IPTVMetadata`.** Der Importpfad in
/// `IPTVSync` schreibt den Anzeigenamen mit, und `IPTVMetadata` hängt von `IPTVSync` ab, nicht
/// umgekehrt. `IPTVModels` ist das einzige Modul, an dem alle Verbraucher ohnehin schon hängen.
public enum TitleSanitizer {
    /// Bekannte Qualitäts-/Format-Tags, die Provider häufig an-/einfügen (überall im Titel,
    /// auch in Klammern/Brackets). Groß-/Kleinschreibung wird beim Abgleich ignoriert.
    static let qualityTags: Set<String> = [
        "4K", "UHD", "FHD", "HD", "SD", "H264", "H265", "H.264", "H.265", "HEVC", "MULTI", "DUAL", "VOSTFR",
        // B-434 (Audit B-429): Auflösungs-/HDR-/Codec-Formen realer Provider-Titel.
        "HDR", "HDR10", "SDR", "10BIT", "X264", "X265", "1080P", "720P", "2160P", "480P",
    ]

    /// Tag-Wörter, die NUR innerhalb von Klammer-Gruppen als Tags gelten (B-434): bare „Sub"/
    /// „Dub" könnten Titel-Bestandteile sein — „[Multi-Sub]"/„(GER DUB)" sind dagegen eindeutige
    /// Provider-Syntax.
    private static let bracketOnlyTags: Set<String> = ["SUB", "DUB", "VOST", "MULTISUB"]

    /// Nur bekannte, rein alphabetische Sprach-/Länder-Codes gelten als Tags. Die Längenprüfung
    /// allein wäre zu breit: Wörter wie „THE" oder „You" dürfen weder aus Pipe- noch aus
    /// Klammer-Titeln verschwinden.
    private static let languageTagLength = 2...3

    /// Entfernt ein führendes Sprach-/Länder-Tag (`"| EN |"`, `"[DE]"`, `"(GER)"`, `"DE:"`),
    /// Qualitäts-Tags (`4K`, `UHD`, `HD`, `HEVC`, `MULTI`, … — auch in Klammern, an beliebiger
    /// Stelle) sowie einen abschließenden Klammer-Jahrgang, normalisiert Mehrfach-Leerzeichen
    /// und trimmt. Idempotent: ein zweiter Durchlauf über ein bereits bereinigtes Ergebnis
    /// verändert nichts mehr.
    public static func cleaned(_ title: String) -> String {
        let tokens = strippingTagBracketGroups(title)
            .split(separator: " ", omittingEmptySubsequences: true).map(String.init)
        return cleanedName(strippingLeadingTag(tokens).tokens)
    }

    /// Der Teil von `cleaned` hinter den führenden Vorsätzen, geteilt mit `shortTitle` (B-996).
    static func cleanedName(_ withoutLeadingTags: [String]) -> String {
        var tokens = withoutLeadingTags
        // B-760: Steht das Jahr MITTEN im Namen, endet der Werktitel davor — der Rest ist
        // Anbieter-Anhang (Darsteller, Reihe, Sprachhinweis) und hat in einem Suchbegriff
        // nichts verloren. Vor dem Qualitätsfilter, damit der Anhang gar nicht erst mitzählt.
        tokens = truncatingAtEmbeddedYear(tokens)
        tokens = tokens.filter { !isQualityTag($0) }
        // Sprach-Kürzel VOR dem Klammer-Jahr strippen: bei
        // „The Matrix (1999) GER" muss das Jahr am ENDE stehen, damit es fällt —
        // sonst bliebe es im Suchtitel und der Cache-Schlüssel wiche vom kanonischen
        // „titel|jahr"-Format ab.
        tokens = strippingTrailingLanguageCodes(tokens)
        tokens = strippingTrailingRegionalBrackets(tokens)
        tokens = strippingTrailingYearParenthesis(tokens)
        return tokens.joined(separator: " ").trimmingCharacters(in: .whitespaces)
    }

    /// **Der sichtbare Titel** (B-716) — bewusst ein anderer Schnitt als `cleaned`.
    ///
    /// `cleaned` baut einen **Suchschlüssel** und darf dafür Information vernichten: Qualität und
    /// Jahr stören die TMDB-Suche, also fallen sie. Ein sichtbarer Titel darf das nicht — sonst
    /// wären „Avatar 4K" und „Avatar FHD" im Raster zwei identische Karten, und die Detailseite
    /// verlöre ihr Jahr. Genau daran scheiterte der erste Anlauf zu B-716.
    ///
    /// Entfernt werden Aufnahme-Kürzel am Anfang (`SD/CAM - `, B-996) und Anbieter-Zusätze zur **Sprache oder Region**: ein führendes
    /// Tag in allen bekannten Formen (`DE |`, `DE - `, `| EN |`, `[DE]`, `(GER)`, `DE:`, `DE|Titel`),
    /// ein nachgestelltes versales Kürzel mit Evidenz („Avatar GER") und jede Klammer aus zwei
    /// bis drei Großbuchstaben am Titelende („The Office (US)", „Elle (2026) (CA)").
    ///
    /// **Nie bis zur Leere:** Bleibt nichts übrig, gilt der Rohtitel. Das ist erreichbar — ein
    /// Eintrag, der nur aus einem Tag besteht, ist bei Anbietern keine Seltenheit.
    ///
    /// Der Rückfall steht **hier** und nicht an den Aufrufstellen: Drei Ansichten hatten ihn im
    /// ersten Anlauf wortgleich kopiert.
    public static func displayTitle(_ title: String) -> String {
        var tokens = title.split(separator: " ", omittingEmptySubsequences: true).map(String.init)
        let führend = strippingLeadingAdditions(tokens)
        tokens = reinsertingQualityTags(führend.tokens, führend.quality)
        // B-760: Dieselbe Grenze wie im Suchschlüssel, nur eine Stelle später — das Jahr
        // bleibt sichtbar (es unterscheidet Fassungen), der Anhang dahinter fällt.
        tokens = truncatingAfterEmbeddedYear(tokens)
        tokens = strippingTrailingLanguageCodes(tokens)
        tokens = strippingTrailingRegionalBrackets(tokens)
        let result = tokens.joined(separator: " ").trimmingCharacters(in: .whitespaces)
        return result.isEmpty ? title : result
    }

    /// Vierstellige Jahreszahl in Klammern am Titel-Ende, z.B. „Titel (2019)" → `2019` —
    /// auch wenn NACH dem Jahr noch Qualitäts-Tags folgen („Movie (2019) 4K"):
    /// geprüft wird das letzte Token nach derselben Tag-Bereinigung wie in `cleaned`,
    /// nicht das rohe Titel-Ende. `nil`, wenn kein Klammer-Jahr vorhanden ist.
    public static func yearHint(_ title: String) -> Int? {
        var tokens = strippingTagBracketGroups(title)
            .split(separator: " ", omittingEmptySubsequences: true).map(String.init)
        tokens = strippingLeadingTag(tokens).tokens
        // B-760: Ein eingebettetes Jahr zuerst — sonst prüft die Suche unten das letzte Token
        // und findet dort den Darstellernamen statt der Jahreszahl.
        if let embedded = embeddedYear(tokens) { return embedded }
        tokens = tokens.filter { !isQualityTag($0) }
        tokens = strippingTrailingLanguageCodes(tokens)
        tokens = strippingTrailingRegionalBrackets(tokens)
        guard let last = tokens.last else { return nil }
        return parenthesizedYear(last)
    }

    /// Kanonischer Sprach-Code des erkannten Sprach-Tags eines Gruppen-/Kanaltitels (B-441,
    /// erweitert in B-449) — dieselben Tag-Formen wie beim Strippen (`| EN |`, `DE |`, `[DE]`/
    /// `(GER)`, `DE:`), nur wird der Code EXTRAHIERT statt entfernt und über `canonicalLanguage`
    /// normalisiert. `nil`, wenn kein bekanntes Sprach-Tag vorliegt (euro-zentrische
    /// Whitelist-Grenze B-434 gilt weiter; mehrwortige Klammer-Tags wie „(GER DUB)" bleiben v1
    /// bewusst unerkannt → nur unter „Alle").
    ///
    /// **STRENGE Titel-Erkennung** — für die Sprach-Filter-Pillen über GRUPPEN-/KATEGORIENAMEN
    /// bewusst die PERMISSIVERE `languageCode(forGroupName:)` verwenden (dieselbe
    /// Funktion für beide Zwecke war ein Zielkonflikt — Titel-Bereinigung
    /// braucht die strenge Evidenzprüfung, Kategorienamen nicht).
    ///
    /// B-449 (Gerätetest 2026-07-12): die ursprüngliche Fassung prüfte NUR das FÜHRENDE Token —
    /// reale Provider-Kategorien tragen den Sprach-Code aber oft NICHT führend, sondern als
    /// nacktes Token irgendwo im Titel (z. B. „VOD DE ab 2000", „Sport DE"). Deshalb wird jetzt
    /// jedes Leerzeichen-Token der Reihe nach geprüft — bar, in Klammern oder mit Doppelpunkt.
    /// Klammer-/Doppelpunkt-Formen sind durch die Interpunktion selbst evident; ein NACKTES Token
    /// braucht zusätzlich zur Versal-Pflicht Kontext-EVIDENZ (siehe `hasEvidenceForEmbeddedTag`) —
    /// sonst läse ein komplett versaler, eingebetteter Titel wie „THE LAST OF US" oder „US OPEN"
    /// das Whitelist-Wort „US" fälschlich als Sprach-Tag.
    public static func leadingLanguageCode(_ title: String) -> String? {
        let tokens = strippingTagBracketGroups(title)
            .split(separator: " ", omittingEmptySubsequences: true).map(String.init)
        for (index, token) in tokens.enumerated() {
            if let word = bareLanguageWord(token, in: tokens, at: index, allowEdgePositions: false)
                ?? bracketedLanguageWord(token)
                ?? colonLanguageWord(token) {
                return canonicalLanguage(word)
            }
        }
        return nil
    }

    /// PERMISSIVE Sprach-Erkennung für die Sprach-Filter-Pillen über GRUPPEN-/KATEGORIENAMEN
    /// (B-449) — eigenständig von `leadingLanguageCode`, weil beide
    /// Zwecke gegensätzliche Anforderungen haben: Titel-Bereinigung darf ein eingebettetes
    /// Whitelist-Wort in einem natürlichsprachigen Titel („THE LAST OF US") NICHT als Sprache
    /// lesen, Kategorienamen sind aber KEINE Filmtitel, sondern kurze, gezielt konstruierte
    /// Labels wie „VOD DE", „SPORT EN", „KIDS DE", „DE SPORT" — dort ist ein alleinstehendes,
    /// GROSSGESCHRIEBENES Whitelist-Kürzel am ANFANG oder am ENDE des Namens OHNE zusätzliche
    /// Evidenz (Kleinschreibung/Ziffer/Trennzeichen daneben) ein Sprach-Tag. Dazwischen gilt
    /// weiterhin dieselbe Evidenz-Prüfung wie bei `leadingLanguageCode` (deckt z. B.
    /// „VOD DE ab 2000" über die Kleinschreibung von „ab" ab). Bewusst akzeptierter Preis: ein
    /// Kategoriename, der zufällig auf ein Länderkürzel-Wort endet (z. B. eine Sport-Gruppe
    /// „US OPEN"), erzeugt hier ebenfalls einen kosmetisch falschen Treffer — bei kurzen
    /// Kategorienamen ohne echten Fließtext-Kontext ist dieses Restrisiko in Kauf genommen.
    /// Euro-zentrische Whitelist-Grenze (B-434) gilt unverändert.
    public static func languageCode(forGroupName groupName: String) -> String? {
        let tokens = strippingTagBracketGroups(groupName)
            .split(separator: " ", omittingEmptySubsequences: true).map(String.init)
        for (index, token) in tokens.enumerated() {
            if let word = bareLanguageWord(token, in: tokens, at: index, allowEdgePositions: true)
                ?? bracketedLanguageWord(token)
                ?? colonLanguageWord(token) {
                return canonicalLanguage(word)
            }
        }
        return nil
    }

    /// Bar stehendes, versales Sprach-Kürzel als eigenständiges Token (B-449, später
    /// verschärft) — geteilte Grundlage für `leadingLanguageCode` (streng) und
    /// `languageCode(forGroupName:)` (permissiv am Anfang/Ende, siehe `allowEdgePositions`). Die
    /// Versal-Pflicht allein reicht nicht als Evidenz (auch eingebettete Titel-Wörter wie „US" in
    /// „US OPEN" sind versal); zusätzlich muss `hasEvidenceForEmbeddedTag` bestätigen, dass es
    /// sich um ein Provider-Tag und nicht um ein Titel-Wort handelt.
    private static func bareLanguageWord(
        _ token: String, in tokens: [String], at index: Int, allowEdgePositions: Bool
    ) -> String? {
        guard token == token.uppercased(), isLanguageTagWord(token) else { return nil }
        guard hasEvidenceForEmbeddedTag(tokens, at: index, allowEdgePositions: allowEdgePositions) else {
            return nil
        }
        return token
    }

    /// Evidenz, dass ein nacktes Token an `index` wirklich ein Provider-Tag ist statt eines
    /// eingebetteten Titel-Worts (B-449) — dieselbe Grund-Idee wie
    /// `hasEvidenceForTrailingTag`, hier auf eine beliebige Token-Position verallgemeinert: ein
    /// ANDERES Token trägt einen Kleinbuchstaben (gemischt geschriebener Titel, z. B.
    /// „Sport DE"/„VOD DE ab 2000") ODER eine Ziffer (Jahr-/Qualitäts-Tag in der Nähe, z. B.
    /// „FILME EN 4K") ODER ein Nachbar-Token ist ein reines Trennzeichen (`|`/`-`, z. B.
    /// „DE | Sport"/„DE - SPORT"). Mit `allowEdgePositions` (nur
    /// `languageCode(forGroupName:)`) zählt zusätzlich die ANFANGS-/END-Position selbst als
    /// Evidenz — kurze Kategorienamen wie „VOD DE"/„SPORT EN"/„KIDS DE" haben sonst keine der
    /// obigen Evidenzen — UND ein ANDERES Token ist ein bekannter Qualitäts-Tag aus `qualityTags`
    /// (z. B. „UHD"/„FHD"/„HD" in „FILME DE UHD"/„SERIEN EN FHD").
    /// Beide zusätzlichen Regeln sind BEWUSST hinter `allowEdgePositions` gegated und wirken NUR
    /// im permissiven Gruppenname-Pfad — die strenge `leadingLanguageCode` darf NICHT aufgeweicht
    /// werden, sonst läse ein voll versaler Titel wie „THE LAST OF US HD" über den `HD`-Nachbarn
    /// fälschlich „US" als Sprache. Ein komplett versaler, rein
    /// alphabetischer Titel ohne jede Evidenz („THE LAST OF US", „US OPEN") hat bei
    /// `allowEdgePositions == false` KEINE Evidenz und bleibt unerkannt.
    private static func hasEvidenceForEmbeddedTag(_ tokens: [String], at index: Int, allowEdgePositions: Bool) -> Bool {
        if allowEdgePositions, index == 0 || index == tokens.count - 1 { return true }
        let others = tokens.enumerated().filter { $0.offset != index }.map(\.element)
        if containsLowercaseLetter(others[...]) { return true }
        if others.contains(where: { $0.contains(where: \.isNumber) }) { return true }
        if allowEdgePositions, others.contains(where: { qualityTags.contains($0.uppercased()) }) { return true }
        let separators: Set<String> = ["|", "-"]
        if index > 0, separators.contains(tokens[index - 1]) { return true }
        if index + 1 < tokens.count, separators.contains(tokens[index + 1]) { return true }
        return false
    }

    // MARK: - Klammer-Gruppen aus reinen Tags (B-434)

    /// Entfernt `(...)`/`[...]`-Gruppen, deren Inhalt AUSSCHLIESSLICH aus Tags besteht
    /// (Qualität, Sprach-Kürzel, Sub/Dub-Formen) — auch mehrwortig (`[Multi-Sub]`,
    /// `(GER DUB)`, `[4K HDR]`). Gruppen mit echtem Inhalt (Untertitel-Zusätze,
    /// Klammer-Jahr) bleiben unangetastet.
    static func strippingTagBracketGroups(_ title: String) -> String {
        var result = title
        for (open, close) in [("(", ")"), ("[", "]")] {
            var output = ""
            var remainder = Substring(result)
            while let openIndex = remainder.firstIndex(of: Character(open)) {
                guard let closeIndex = remainder[openIndex...].firstIndex(of: Character(close)) else { break }
                let inner = remainder[remainder.index(after: openIndex)..<closeIndex]
                if !isRemovableTagGroup(inner) {
                    output += remainder[..<remainder.index(after: closeIndex)]
                } else {
                    output += remainder[..<openIndex]
                }
                remainder = remainder[remainder.index(after: closeIndex)...]
            }
            output += remainder
            result = output
        }
        return result
    }

    /// Ob `strippingTagBracketGroups` diese Gruppe entfernt: nur Tag-Wörter, und kein einzelnes
    /// Sprachkürzel — führende Einzel-Klammern (`[GER] Titel`) bleiben stehen, damit die
    /// Sprach-Erkennung sie noch sieht. Eine Endklammer aus zwei bis drei Großbuchstaben entfernt
    /// `strippingTrailingRegionalBrackets` (B-725).
    private static func isRemovableTagGroup(_ inner: Substring) -> Bool {
        let words = tagGroupWords(inner)
        guard !words.isEmpty, words.allSatisfy(isTagWord) else { return false }
        return !(words.count == 1 && isLanguageTagWord(words[0]))
    }

    private static func tagGroupWords(_ inner: Substring) -> [String] {
        inner.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
    }

    /// Die Sprache des **zusammenhängenden führenden Bereichs** entfernter Tag-Gruppen im Original
    /// (B-923): `(GER DUB) Titel` verliert die Gruppe, die Sprache bliebe sonst unsichtbar. Runde und
    /// eckige Gruppen zählen gemeinsam in Eingabereihenfolge; genau **eine** kanonische Sprache
    /// ergibt sie, mehrere (`(DE/EN)`, `[GER DUB] (ENG SUB)`) oder keine ergeben `nil`. Gruppen in
    /// der Mitte oder am Ende zählen nicht. Der Text der Bereinigung bleibt davon unberührt.
    static func leadingTagGroupLanguage(_ title: String) -> String? {
        var languages = Set<String>()
        var raw: String?
        var rest = Substring(title)
        while let start = rest.firstIndex(where: { !$0.isWhitespace }), "([".contains(rest[start]) {
            let close: Character = rest[start] == "(" ? ")" : "]"
            guard let end = rest[start...].firstIndex(of: close) else { break }
            let inner = rest[rest.index(after: start)..<end]
            guard isRemovableTagGroup(inner) else { break }
            for word in tagGroupWords(inner) where isLanguageTagWord(word) {
                languages.insert(canonicalLanguage(word))
                raw = word
            }
            rest = rest[rest.index(after: end)...]
        }
        return languages.count == 1 ? raw : nil
    }

    /// Tag-Wort im Klammer-Kontext: Qualitäts-Tag, Sprach-/Länder-Kürzel oder Sub/Dub-Form.
    private static func isTagWord(_ word: String) -> Bool {
        let upper = word.uppercased()
        return qualityTags.contains(upper) || bracketOnlyTags.contains(upper) || isLanguageTagWord(word)
    }

    // MARK: - Sprach-/Länder-Tag (führend)

    static func isLanguageTagWord(_ token: String) -> Bool {
        guard languageTagLength.contains(token.count),
              !token.isEmpty,
              token.allSatisfy(\.isLetter) else {
            return false
        }
        return colonLanguageCodes.contains(token.uppercased())
    }

    static func isBracketedLanguageTag(_ token: String) -> Bool { bracketedLanguageWord(token) != nil }

    /// Inneres Sprach-Wort eines `[DE]`/`(GER)`-Tokens, sonst `nil` (B-441: Extrakt-Pfad, geteilt
    /// mit dem Strip-Pfad `isBracketedLanguageTag`).
    static func bracketedLanguageWord(_ token: String) -> String? {
        for (open, close) in [("[", "]"), ("(", ")")] where token.hasPrefix(open) && token.hasSuffix(close) && token.count > 2 {
            let inner = String(token.dropFirst().dropLast())
            if isLanguageTagWord(inner) { return inner }
        }
        return nil
    }

    /// Whitelist echter Sprach-/Länder-Kürzel — Grundlage ALLER Tag-Formen (Doppelpunkt, Klammer,
    /// Pipe, nachgestellt). „It: Chapter Two" ist ein legitimer Titel und darf nicht als Sprach-Tag
    /// gelesen werden; ebenso dürfen kurze Titel-Wörter wie „THE | Movie" oder
    /// „Film (You)" nicht verschwinden. Nur ein bekannter Code aus dieser Menge zählt als Tag — die
    /// reine Längenprüfung (2–3 Buchstaben) wäre zu breit. Die Doppelpunkt-Form verlangt zusätzlich
    /// Versalschreibung, weil Panels ihre Tags praktisch immer versal setzen („DE:", „EN:").
    private static let colonLanguageCodes: Set<String> = [
        "DE", "GER", "EN", "ENG", "FR", "FRA", "ES", "ESP", "ITA", "TR", "TUR", "AR", "ARA",
        "NL", "NLD", "PL", "POL", "RU", "RUS", "PT", "POR", "US", "UK", "USA", "SE", "NO",
        "DK", "FI", "GR", "HU", "CZ", "RO", "BG", "HR", "SR", "AL",
    ]

    static func isColonSuffixedLanguageTag(_ token: String) -> Bool { colonLanguageWord(token) != nil }

    /// Sprach-Wort eines `DE:`-Tokens (versal, Whitelist), sonst `nil` (B-441: Extrakt-Pfad,
    /// geteilt mit dem Strip-Pfad `isColonSuffixedLanguageTag`).
    static func colonLanguageWord(_ token: String) -> String? {
        guard token.hasSuffix(":"), token.count > 1 else { return nil }
        let word = String(token.dropLast())
        guard word == word.uppercased(), colonLanguageCodes.contains(word) else { return nil }
        return word
    }

    /// Kanonische Sprach-Zuordnung (B-441): Synonyme/Länder-Codes auf EINEN Code je Sprache
    /// zusammenfassen, damit die Sprach-Pillen nicht in DE/GER/EN/ENG/US/UK zerfallen. Es ist ein
    /// SPRACH-Filter, kein Länder-Filter → englische Länder-Codes (US/USA/UK) fallen mit EN zusammen.
    private static let canonicalLanguageMap: [String: String] = [
        "GER": "DE", "ENG": "EN", "US": "EN", "USA": "EN", "UK": "EN",
        "FRA": "FR", "ESP": "ES", "ITA": "IT", "TUR": "TR", "ARA": "AR",
        "NLD": "NL", "POL": "PL", "RUS": "RU", "POR": "PT"
    ]

    static func canonicalLanguage(_ raw: String) -> String {
        let upper = raw.uppercased()
        return canonicalLanguageMap[upper] ?? upper
    }

    // MARK: - Qualitäts-Tag (überall)

    /// Modul-intern statt dateiprivat, seit B-760 auch `TitleSanitizerEmbeddedYear` fragen muss,
    /// ob ein Token eine Qualitätsangabe ist — sonst fiele die Qualität hinter dem Jahr weg und
    /// zwei Fassungen desselben Films hießen wieder gleich (die Zusage aus B-716).
    static func isQualityTag(_ token: String) -> Bool {
        let stripped = token.trimmingCharacters(in: CharacterSet(charactersIn: "()[]|:"))
        guard !stripped.isEmpty else { return false }
        return qualityTags.contains(stripped.uppercased())
    }

    // MARK: - Nachgestellte Sprach-Kürzel (B-434)

    /// Entfernt abschließende VERSALE Whitelist-Sprachkürzel („Avatar GER", „Der Film DE") —
    /// nie bis zur Leere (mindestens ein Token bleibt), gemischt Geschriebenes („Follow Us")
    /// bleibt Titel-Bestandteil.
    ///
    /// Zusätzliches Evidenz-Kriterium: Ein versales Kürzel allein
    /// genügt NICHT, weil Provider Titel oft komplett verSALen — „THE LAST OF US" / „THIS IS US"
    /// enden dann auf ein Whitelist-Kürzel (`US`), sind aber echte Titel. Evidenz für ein
    /// angehängtes Tag ist entweder ein gemischt geschriebener Rest ODER ein Klammer-Jahr direkt
    /// vor dem Kürzel (siehe `hasEvidenceForTrailingTag`). Voll versale Titel OHNE solche Evidenz
    /// bleiben unangetastet (bewusster Miss statt Titel-Korruption).
    private static func strippingTrailingLanguageCodes(_ tokens: [String]) -> [String] {
        var tokens = tokens
        while tokens.count > 1, let last = tokens.last,
              last == last.uppercased(), colonLanguageCodes.contains(last),
              hasEvidenceForTrailingTag(tokens) {
            tokens.removeLast()
        }
        return tokens
    }

    /// Evidenz, dass das letzte Token ein angehängtes Provider-Tag ist (nicht Titel-Bestandteil):
    /// entweder ein gemischt geschriebener Rest (ein Kleinbuchstabe hebt das versale Kürzel ab)
    /// ODER — für voll versale Titel — ein Klammer-Jahr UNMITTELBAR vor dem Kürzel („THE MATRIX
    /// (1999) GER"): das Jahr am Ende ist selbst Beleg genug, dass das
    /// Whitelist-Kürzel dahinter ein Tag ist. Ein nacktes Jahr („BLADE RUNNER 2049 US") zählt
    /// bewusst NICHT — nur ein Klammer-Jahr ist eindeutig.
    private static func hasEvidenceForTrailingTag(_ tokens: [String]) -> Bool {
        let rest = tokens.dropLast()
        if containsLowercaseLetter(rest) { return true }
        if let beforeLast = rest.last, parenthesizedYear(beforeLast) != nil { return true }
        return false
    }

    /// `true`, sobald irgendein Token einen Kleinbuchstaben enthält (Evidenz für einen
    /// gemischt geschriebenen Titel — siehe `strippingTrailingLanguageCodes`).
    private static func containsLowercaseLetter(_ tokens: ArraySlice<String>) -> Bool {
        tokens.contains { $0.contains { $0.isLowercase } }
    }

    // MARK: - Jahr in Klammern (abschließend)

    private static func strippingTrailingYearParenthesis(_ tokens: [String]) -> [String] {
        guard let last = tokens.last, parenthesizedYear(last) != nil else { return tokens }
        return Array(tokens.dropLast())
    }

    /// `"(2019)"` → `2019`; alles andere → `nil`.
    private static func parenthesizedYear(_ token: String) -> Int? {
        guard token.hasPrefix("("), token.hasSuffix(")") else { return nil }
        let inner = token.dropFirst().dropLast()
        guard inner.count == 4 else { return nil }
        return Int(inner)
    }
}
