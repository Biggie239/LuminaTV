import Foundation

/// **Führende Anbieter-Präfixe** (B-716, zweiter Anlauf) — bewusst getrennt von den übrigen
/// Erkennungspfaden des `TitleSanitizer`.
///
/// **Warum eine eigene Menge und nicht die vorhandene Whitelist erweitern?** Die Whitelist
/// `colonLanguageCodes` speist gleich vier Pfade: das führende Tag, ein nachgestelltes nacktes
/// Kürzel, Klammer-Gruppen mitten im Titel und die Regionalklammer am Ende. Eine Auszählung an
/// **460.557 echten Titeln** eines realen Anbieters hat gezeigt: **alle** 37.321 Fehlschläge sind
/// **führende** Formen. Wer die geteilte Menge erweitert, trifft trotzdem den ganzen Teilbaum —
/// aus „Inside IS" würde „Inside", aus „(IT)" mitten im Titel verschwände die Klammer. Deshalb
/// wirken die hier ergänzten Kürzel **ausschließlich am Titelanfang**.
///
/// Dieselbe Auszählung liefert die drei Klassen, die hier bedient werden:
/// 1. **Sprachcodes, die schlicht fehlten** (~4.400 Titel): `IT` war nicht enthalten, `ITA` schon.
/// 2. **Anbieter-Kürzel, gar keine Sprachen** (~34.500): `NF - ` allein trifft 27.520 Titel.
/// 3. **Zusammengesetzte Kürzel** (~5.500): `4K-DE`, `DE-BLURAY-DV`.
extension TitleSanitizer {

    /// Sprach-/Länderkürzel, die **nur führend** als Tag gelten.
    ///
    /// Sie stehen bewusst nicht in `colonLanguageCodes`: Dort würden sie auch nachgestellt und in
    /// Klammer-Gruppen greifen, und dafür gibt es keinen gemessenen Anlass.
    ///
    /// **Der Preis ist bekannt und getragen** (Nutzerentscheid 2026-08-26): `IT` und `BE` können
    /// auch echte Titelanfänge sein — „IT - Chapter Two", „BE - COOL". Das ist keine neue
    /// Risikoklasse; das seit jeher enthaltene `ES` trägt sie genauso („ES - Kapitel 2"). Die
    /// Trenner-Pflicht der aufrufenden Formen hält den Schaden klein.
    static let leadingOnlyLanguageCodes: Set<String> = [
        "IT", "ALB", "RS", "SWE", "IS", "LAT", "AFR", "CA", "BE",
    ]

    /// Sprach-Tag am Titelanfang — die Standard-Whitelist **plus** die nur führend gültigen Codes.
    static func isLeadingLanguageTagWord(_ token: String) -> Bool {
        if isLanguageTagWord(token) { return true }
        guard !token.isEmpty, token.allSatisfy(\.isLetter) else { return false }
        return leadingOnlyLanguageCodes.contains(token.uppercased())
    }

    /// **Anbieter-Kürzel** — mit 34.500 Titeln die größte Klasse, und die einzige, die gar keine
    /// Sprachen sind: `NF` (Netflix) allein trifft 27.520 Titel.
    ///
    /// Sie brauchen einen **eigenen Matcher**, weil sie an zwei Regeln der Sprach-Prüfung
    /// scheitern: `D+` und `A+` sind nicht rein alphabetisch, `PRIME` und `IN-PREM` sprengen die
    /// Länge von zwei bis drei Zeichen. Beide Regeln sind an ihrem Platz richtig — sie halten
    /// Titelwörter wie „THE" oder „You" aus der Sprach-Erkennung heraus — und werden deshalb nicht
    /// gelockert, sondern umgangen.
    ///
    /// **Nutzerentscheid 2026-08-26: Die Kürzel verschwinden.** Der Preis ist benannt: Man sieht
    /// der Karte danach nicht mehr an, von welchem Dienst der Titel stammt. Dafür findet die
    /// Bilddatenbank ihn wieder — `NF - Under Paris` hatte nie einen Treffer, und deshalb fehlte
    /// das Poster.
    static let leadingProviderCodes: Set<String> = [
        "NF", "D+", "A+", "PRIME", "MXC", "GO", "IN-PREM",
    ]

    /// Anbieter-Kürzel am Titelanfang.
    ///
    /// **Versal-Pflicht als Schutz:** Ein kleingeschriebenes `nf` ist ein Titelwort, kein Tag. Die
    /// Trenner-Pflicht der aufrufenden Form trägt den Rest — ohne ` - ` oder `|` gilt gar nichts
    /// als Präfix, sonst verlöre „GO Trabi GO" sein erstes Wort.
    static func isLeadingProviderCode(_ token: String) -> Bool {
        guard !token.isEmpty, token == token.uppercased() else { return false }
        return leadingProviderCodes.contains(token)
    }

    /// Sprach- **oder** Anbieter-Tag am Titelanfang — das, was die führenden Formen abfragen.
    static func isLeadingStripableTag(_ token: String) -> Bool {
        isLeadingLanguageTagWord(token) || isLeadingProviderCode(token)
    }

    // MARK: - Zusammengesetzte Kürzel (~5.500 Titel)

    /// Format-Wörter, die **nur innerhalb eines Kompositums** als Tag zählen — `DE-BLURAY-DV`.
    ///
    /// Bar stehend sind sie bewusst kein Tag: „Blu-ray" kann Teil eines echten Titels sein, und
    /// `DV` ist zweideutig. Innerhalb eines bindestrichverbundenen Kürzels ist die Lage eindeutig.
    static let compositeFormatTags: Set<String> = ["BLURAY", "BLU", "RAY", "DV", "DOLBY", "ATMOS", "PREM"]

    /// Zerlegt ein führendes Kompositum wie `4K-DE` oder `DE-BLURAY-DV`.
    ///
    /// **Die Regel ist bewusst streng — zwei Bedingungen gleichzeitig:**
    /// 1. **Alle** Teilstücke müssen bekannte Tags sein (Sprache, Qualität oder Format).
    /// 2. Mindestens eines muss ein **Anker** sein — eine Sprache oder eine Qualität.
    ///
    /// Ohne Bedingung 1 fiele `X-MEN` (weil `X` kurz ist), ohne Bedingung 2 fiele `BLU-RAY` als
    /// eigenständiger Titel. Ziffern sind nie Tags, deshalb überlebt `K-19` ebenso wie `WALL-E`.
    ///
    /// **Zurück kommt alles, was den Titel unterscheidbar macht** — Qualitäts- *und* Formatanteile,
    /// in ihrer ursprünglichen Reihenfolge. Bei `DE-BLURAY-DV` sind das `BLURAY` und `DV`: Eine
    /// Blu-ray-Fassung ist eine andere Fassung als die gewöhnliche, und genau diese Unterscheidung
    /// zu erhalten ist der Zweck der ganzen Funktion (1.585 gemessene Titelpaare hängen daran).
    /// **Nur die Sprachanteile fallen ersatzlos** — sie sagen nichts über die Fassung.
    ///
    /// Der Anzeigetitel setzt das Zurückgegebene hinter den Namen, der Suchtitel verwirft es.
    /// `nil` heißt: kein Kompositum, Token unangetastet lassen.
    static func decomposedLeadingCompositeTag(_ token: String) -> [String]? {
        guard token.contains("-"), token == token.uppercased() else { return nil }
        let teile = token.split(separator: "-", omittingEmptySubsequences: false).map(String.init)
        guard teile.count >= 2, !teile.contains(where: \.isEmpty) else { return nil }

        var qualitaeten: [String] = []
        var hatAnker = false
        for teil in teile {
            let gross = teil.uppercased()
            if qualityTags.contains(gross) {
                qualitaeten.append(gross)
                hatAnker = true
            } else if isLeadingLanguageTagWord(teil) {
                hatAnker = true
            } else if compositeFormatTags.contains(gross) {
                qualitaeten.append(gross)
            } else {
                // Ein einziges unbekanntes Teilstück genügt, um das Token in Ruhe zu lassen.
                return nil
            }
        }
        return hatAnker ? qualitaeten : nil
    }

    /// Fügt mitgeführte Qualitäts-Tags **hinter dem Namen, vor einem Klammer-Jahr** wieder ein.
    ///
    /// Diese Stelle ist der Grund, warum das Präfix nicht einfach abgeschnitten wird: `4K-DE - X`
    /// und `HD-DE - X` würden sonst beide zu `X` — bei 1.585 gemessenen Titelpaaren wären das
    /// zwei identisch benannte Karten. Die Zielform ist keine Erfindung, sondern die, die der
    /// Anbieter selbst schreibt: `Under Paris 4K (2024)`.
    ///
    /// **Doppelte fallen weg:** Trägt der Rest die Qualität schon, wird sie nicht ein zweites Mal
    /// angehängt — sonst wäre die Funktion nicht idempotent.
    static func reinsertingQualityTags(_ tokens: [String], _ qualitaeten: [String]) -> [String] {
        guard !qualitaeten.isEmpty, !tokens.isEmpty else { return tokens }
        let vorhanden = Set(tokens.map { $0.uppercased() })
        let neue = qualitaeten.filter { !vorhanden.contains($0) }
        guard !neue.isEmpty else { return tokens }

        if let jahrIndex = tokens.firstIndex(where: isYearParenthesis) {
            return Array(tokens[..<jahrIndex]) + neue + Array(tokens[jahrIndex...])
        }
        return tokens + neue
    }

    /// Vierstelliges Jahr in Klammern, z. B. `(2024)`.
    private static func isYearParenthesis(_ token: String) -> Bool {
        guard token.hasPrefix("("), token.hasSuffix(")"), token.count == 6 else { return false }
        return token.dropFirst().dropLast().allSatisfy(\.isNumber)
    }

    // MARK: - Die führenden Formen selbst

    /// Ergebnis von `strippingLeadingTag`.
    struct LeadingTagResult {
        let tokens: [String]
        let quality: [String]
        let language: String?

        init(_ tokens: [String], _ quality: [String], _ language: String?) {
            self.tokens = tokens
            self.quality = quality
            self.language = language
        }
    }

    /// Entfernt ein führendes Tag und meldet dabei **mitgeführte Qualitäts-Angaben** (B-716):
    /// Bei `4K-DE - Avatar` fällt das ganze Kürzel, aber `4K` gehört zum Titel und darf nicht
    /// verlorengehen — sonst wären `4K-DE - X` und `HD-DE - X` hinterher dieselbe Karte.
    /// Der Suchtitel ignoriert die Rückgabe, der Anzeigetitel setzt sie hinter den Namen.
    ///
    /// **B-923:** `language` ist das rohe Kürzel der entfernten Form (nicht normalisiert). `nil`,
    /// wenn nichts entfernt wurde, bei Anbieter-Kürzeln (`NF`, `D+`) und bei einem Kompositum, das
    /// nicht genau eine Sprache trägt (`DE-EN`). Die Tokenfolge selbst ist davon unberührt.
    static func strippingLeadingTag(_ tokens: [String]) -> LeadingTagResult {
        guard let first = tokens.first else { return LeadingTagResult(tokens, [], nil) }

        // Form "4K-DE - Titel" / "DE-BLURAY-DV - Titel" (B-716) — ein bindestrichverbundenes
        // Kompositum vor dem Trenner. Muss VOR den einfachen Formen stehen: `isLeadingStripableTag`
        // kennt das ganze Token nicht, deshalb käme sonst keine Form zum Zug.
        if tokens.count >= 3, tokens[1] == "|" || tokens[1] == "-",
           let qualitaeten = decomposedLeadingCompositeTag(first) {
            return LeadingTagResult(Array(tokens.dropFirst(2)), qualitaeten, compositeLanguage(first))
        }

        // Form "| EN | Titel" — drei separate, per Leerzeichen getrennte Tokens.
        if first == "|", tokens.count >= 3, tokens[2] == "|", isLeadingStripableTag(tokens[1]) {
            return LeadingTagResult(Array(tokens.dropFirst(3)), [], languageWord(tokens[1]))
        }
        // Form "|EN| Titel" — das Kürzel klebt an den Pipes, der Rest folgt nach einem Leerzeichen.
        if first.hasPrefix("|"), first.hasSuffix("|"), first.count > 2 {
            let inner = String(first.dropFirst().dropLast())
            if isLeadingStripableTag(inner), inner == inner.uppercased() {
                return LeadingTagResult(Array(tokens.dropFirst()), [], languageWord(inner))
            }
        }
        // Form "DE | Titel" / "DE - Titel" (B-434 / B-523) — Sprachwort + Trenner (Pipe ODER
        // Bindestrich mit umgebenden Leerzeichen) als getrennte Tokens. Der Bindestrich kam bei
        // realen Xtream-Titeln wie „DE - Zero Fucks Given (2022)" sonst mit in den bereinigten
        // TMDB-Suchtitel → kein Treffer, Poster fehlte (B-523). „Spider-Man" o. ä. ist EIN Token
        // (kein umgebendes Leerzeichen um den Bindestrich) und bleibt davon unberührt.
        if tokens.count >= 3, tokens[1] == "|" || tokens[1] == "-",
           isLeadingStripableTag(first), first == first.uppercased() {
            return LeadingTagResult(Array(tokens.dropFirst(2)), [], languageWord(first))
        }
        // Form "DE|Titel" (B-716) — Kürzel und Titel kleben ohne Leerzeichen am Pipe.
        // Ohne diese Form bleibt „DE|Breaking Bad" ein Token und die Suche geht leer aus.
        if let pipe = first.firstIndex(of: "|") {
            let code = String(first[..<pipe])
            if isLeadingStripableTag(code), code == code.uppercased() {
                let rest = String(first[first.index(after: pipe)...])
                if rest.isEmpty { return LeadingTagResult(Array(tokens.dropFirst()), [], languageWord(code)) }
                return LeadingTagResult([rest] + Array(tokens.dropFirst()), [], languageWord(code))
            }
        }
        // Form "[DE] Titel" / "(GER) Titel" / "DE: Titel" — ein einzelnes Token.
        if let word = bracketedLanguageWord(first) ?? colonLanguageWord(first) {
            return LeadingTagResult(Array(tokens.dropFirst()), [], word)
        }
        return LeadingTagResult(tokens, [], nil)
    }

    /// Das Token als Sprachkürzel, sonst `nil` (Anbieter-Kürzel sind keine Sprache).
    private static func languageWord(_ token: String) -> String? {
        isLeadingLanguageTagWord(token) ? token : nil
    }

    /// Die Sprache eines Kompositums — nur, wenn es genau **eine** (kanonische) Sprache trägt.
    /// Qualitäts-Teilstücke zählen zuerst als Qualität, wie in `decomposedLeadingCompositeTag`.
    private static func compositeLanguage(_ token: String) -> String? {
        var sprachen = Set<String>()
        var roh: String?
        for teil in token.split(separator: "-").map(String.init)
        where !qualityTags.contains(teil.uppercased()) && isLeadingLanguageTagWord(teil) {
            sprachen.insert(canonicalLanguage(teil))
            roh = teil
        }
        return sprachen.count == 1 ? roh : nil
    }

    /// Kanonischer Sprachcode des **führenden** Tags, das `cleaned` abschneidet (B-923) — über
    /// dieselbe Tokenfolge wie `cleaned` (Klammer-Gruppen, dann führende Form). `nil` ohne Sprache:
    /// kein führendes Tag, Anbieter-Kürzel, mehrdeutiges Kompositum. Anders als `leadingLanguageCode`
    /// prüft sie nur das führende Token und nur Formen, die der Suchtitel wirklich entfernt.
    public static func prefixLanguageCode(_ title: String) -> String? {
        let tokens = strippingTagBracketGroups(title)
            .split(separator: " ", omittingEmptySubsequences: true).map(String.init)
        // Eine entfernte führende Klammergruppe (`(GER DUB) Titel`) trägt die Sprache, wenn danach
        // kein eigenes führendes Tag mehr steht.
        guard let raw = strippingLeadingTag(tokens).language ?? leadingTagGroupLanguage(title) else { return nil }
        return canonicalLanguage(raw)
    }
}
