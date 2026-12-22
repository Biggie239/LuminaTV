import Foundation
import Testing
@testable import IPTVDesignSystem

/// **Das aufgezählte Eingabe-Alphabet der A–Z-Sprungleiste** (B-724, gemessen am 2026-08-27).
///
/// `AlphabetJumpIndex` sucht seine Sprungmarken mit einer Untergrenzen-Binärsuche. Die steht und
/// fällt damit, dass der Bucket-Rang über die sortierte Sequenz MONOTON steigt — und sortiert
/// wird nicht hier, sondern in der Datenbank (`SortDescriptor(\.sortTitle)`). Dass deren
/// Reihenfolge exakt `localizedStandardCompare` entspricht, belegt `CatalogSortCollationTests`
/// gegen einen echten Speicher; dieser Suite reicht deshalb derselbe Vergleich in Foundation.
///
/// **Warum als Klassenliste und nicht als Einzelfälle** (Projektlehre „Alphabet statt
/// Einzelfall"): Die Fehlerklasse ist nicht „Titel X wird falsch einsortiert", sondern „es gibt
/// Titelformen, deren Kollationsplatz ihrem Bucket widerspricht". Wer die nachreicht, sobald eine
/// auffällt, repariert dieselbe Sache mehrfach. Deshalb steht hier die Liste der Formen, die
/// dieser Bestand kennt — inklusive der Mischungen, denn ein echter Katalog trägt mehrere
/// gleichzeitig.
///
/// **Was der Test NICHT verlangt:** einen eigenen Sprungpunkt für den nicht-lateinischen Schwanz.
/// Kyrillische, griechische, arabische und ostasiatische Titel sortieren hinter „Z"; die Leiste
/// bietet für diesen hinteren Cluster bewusst keinen Punkt an (Nutzerentscheid 2026-08-27
/// „bleibt wie es ist"). **Was er sehr wohl verlangt:** dass davor kein Buchstabe verlorengeht.
/// Genau das war der zweite Fehler — in der Klasse „griechisch" fiel das `Z` aus der Leiste, weil
/// der Schwanz denselben Rang trug wie „#" und die Folge damit zurückfiel.
@Suite("AlphabetJumpIndex: Eingabe-Alphabet")
struct JumpIndexAlphabetTests {
    struct Klasse: Sendable, CustomStringConvertible {
        let name: String
        let titel: [String]
        var description: String { name }
    }

    /// Sauberer Grundbestand: gewöhnliche lateinische Titel über das Alphabet verteilt.
    private static let grundbestand = [
        "Alpha", "Bravo", "Charlie", "Delta", "Echo", "Lima", "Mango",
        "Nordwind", "Sierra", "Tango", "Uniform", "Zulu"
    ]

    static let klassen: [Klasse] = [
        Klasse(name: "nur Grundbestand", titel: []),
        Klasse(name: "Kleinschreibung am Anfang", titel: ["avatar klein", "mango klein", "zebra klein"]),
        Klasse(name: "Umlaute und Akzente", titel: ["Ärger in Berlin", "Über Berlin", "Östlich", "École", "Ñandú"]),
        Klasse(name: "Ligaturen und Sonderformen", titel: ["Æon Flux", "Øst", "Œuvre", "ßeta"]),
        Klasse(name: "führende Ziffern", titel: ["300", "9 Songs", "4K-DE - House of the Dragon (2022)"]),
        Klasse(name: "führende Satzzeichen", titel: ["|DE| Zorro", "#Alive", "...And Justice for All", "'71", "(500) Days of Summer", "- Testkanal"]),
        // Der Fall, der B-724 gebrochen hat: Xtream übernimmt Anbieternamen ungetrimmt.
        Klasse(name: "führendes Leerzeichen", titel: [" Leerzeichen vorn"]),
        Klasse(name: "nur Leerraum", titel: ["   "]),
        Klasse(name: "kyrillisch", titel: ["Экран Раз", "Восток"]),
        Klasse(name: "griechisch", titel: ["Αθήνα"]),
        Klasse(name: "arabisch", titel: ["العربية"]),
        Klasse(name: "chinesisch und japanisch", titel: ["東京", "北京"]),
        Klasse(name: "Emoji", titel: ["\u{1F3AC} Kino"]),
        // Ein echter Katalog trägt mehrere Klassen gleichzeitig — einzeln geprüft übersieht man
        // genau die Wechselwirkung.
        Klasse(name: "Ziffern vorn UND kyrillisch hinten", titel: ["300", "9 Songs", "42", "Экран Раз", "Восток", "Заря"]),
        Klasse(name: "Satzzeichen vorn UND chinesisch hinten", titel: ["|DE| Zorro", "#Alive", "(500) Days", "東京", "北京", "上海"]),
        Klasse(name: "alles gemischt", titel: ["300", "|DE| Zorro", "#Alive", " Leerzeichen vorn", "Экран Раз", "Αθήνα", "東京", "\u{1F3AC} Kino"])
    ]

    private static let anker = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ")

    /// Die Bucket-Regel als LINEARE Referenz: „#" vor A, „A"…„Z", oder `nil` für den Cluster
    /// hinter „Z" (fremde Schriften, ohne eigenen Sprungpunkt). Sie zählt schlicht, wie viele
    /// Anker vor dem Titel liegen — dieselbe Frage, die die Binärsuche mit Halbierung beantwortet.
    /// Genau darin liegt der Wert des Tests: Stimmen beide Wege nicht überein, ist die Folge
    /// nicht steigend, und die Halbierung liefert beliebige Positionen.
    private static func bucket(_ name: String) -> String? {
        guard let first = name.first else { return "#" }
        let count = anker.reduce(into: 0) { treffer, letter in
            if String(letter).localizedStandardCompare(name) != .orderedDescending { treffer += 1 }
        }
        guard count > 0 else { return "#" }
        if count == anker.count {
            let folded = String(first).folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil)
            guard let scalar = folded.uppercased().unicodeScalars.first?.value,
                  (65...90).contains(scalar) else { return nil }
        }
        return String(anker[count - 1])
    }

    /// Der Vertrag der Leiste über einer sortierten Sequenz: Jeder vorkommende Buchstabe bekommt
    /// einen Punkt an seinem ERSTEN Vorkommen; `#` bekommt genau dann einen, wenn die Liste mit
    /// einem `#`-Titel beginnt (der vordere Cluster — der hintere bleibt bewusst ohne Punkt).
    private static func erwarteteMarken(_ sorted: [String]) -> Set<String> {
        var seen: Set<String> = []
        var result: Set<String> = []
        for (offset, name) in sorted.enumerated() {
            guard let symbol = bucket(name) else { continue }
            if symbol == "#" {
                if offset == 0 { result.insert("#@0") }
                continue
            }
            guard !seen.contains(symbol) else { continue }
            seen.insert(symbol)
            result.insert("\(symbol)@\(offset)")
        }
        return result
    }

    private static func gefundeneMarken(_ sorted: [String]) async -> Set<String> {
        Set(
            await AlphabetJumpIndex.build(totalCount: sorted.count) { offset in
                sorted.indices.contains(offset) ? sorted[offset] : nil
            }.map { "\($0.symbol)@\($0.offset)" }
        )
    }

    @Test("Jede Eingabeklasse liefert dieselben Sprungmarken wie ein linearer Scan", arguments: klassen)
    func jumpMarksMatchLinearScan(klasse: Klasse) async {
        let sorted = (Self.grundbestand + klasse.titel)
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        let erwartet = Self.erwarteteMarken(sorted)
        let gefunden = await Self.gefundeneMarken(sorted)
        #expect(
            gefunden == erwartet,
            """
            Eingabeklasse: \(klasse.name)
            fehlt: \(erwartet.subtracting(gefunden).sorted().joined(separator: " "))
            falsch: \(gefunden.subtracting(erwartet).sorted().joined(separator: " "))
            """
        )
    }

    /// Bei vierzehn Titeln trifft die Halbierungssuche den hinteren Bereich womöglich gar nicht —
    /// bei Zehntausenden trifft sie ihn. Diese Form entspricht dem großen Anbieter: Zahlenformen
    /// am Anfang, lateinische Titel in der Mitte, ein kleiner nicht-lateinischer Schwanz.
    @Test("Großer Katalog mit Zahlen vorn und nicht-lateinischem Schwanz")
    func realisticCatalogShape() async {
        var titel: [String] = []
        for index in 0..<200 { titel.append("\(100 + index) Sondertitel") }
        for index in 0..<4_600 {
            let letter = Character(UnicodeScalar(65 + (index % 26))!)
            titel.append("\(letter)Titel \(String(format: "%05d", index))")
        }
        for index in 0..<200 { titel.append("Экран \(index)") }
        let sorted = titel.sorted { $0.localizedStandardCompare($1) == .orderedAscending }

        let erwartet = Self.erwarteteMarken(sorted)
        let gefunden = await Self.gefundeneMarken(sorted)
        let fehlendeSymbole = Set(erwartet.map { $0.split(separator: "@")[0] })
            .subtracting(gefunden.map { $0.split(separator: "@")[0] })
        #expect(fehlendeSymbole.isEmpty, "Fehlende Sprungpunkte: \(fehlendeSymbole.sorted().joined(separator: " "))")
        #expect(gefunden == erwartet)
    }
}
