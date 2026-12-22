import Foundation

/// Reine Bucket-Mathematik der A–Z-Sprungleiste (B-533 ②, Task 4, Design-Spec 7c/8f) — bewusst
/// ohne SwiftData/SwiftUI/Netzzugriff (Muster `HeroSlideSelection`): der Aufrufer (tvOS-Poster-
/// Grid, `CatalogGroupGridScreen`/`SeriesGroupGridScreen`) liefert eine `probe`-Sonde, die den
/// Namen AN EINEM OFFSET der bereits serverseitig sortierten (`CatalogSortOrder.nameAsc`),
/// paginierten Query liefert (Einzelzeilen-Fetch, `limit: 1`) — Regel 7 (große Kataloge): NIE ein
/// Voll-Scan, ausschließlich indexgestützte Punkt-Lookups.
///
/// **Buckets:** der Anfangsbuchstabe wird case-/akzent-gefaltet auf A–Z reduziert (z. B. „Über"
/// → „U"); alles andere (Ziffern, Symbole, nicht-lateinische Schriften) fällt in den `#`-Bucket.
/// Der Algorithmus geht davon aus, dass die Eingabesequenz genau in dieser Bucket-Reihenfolge
/// sortiert vorliegt (`#` vor A, danach A…Z aufsteigend).
///
/// **Diese Annahme ist seit B-724 gemessen, nicht mehr behauptet** (2026-08-27). Hier stand
/// vorher „Standard-String-Vergleich"; tatsächlich sortiert die Datenbank nach
/// `localizedStandardCompare` (`CatalogSortCollationTests` belegt es gegen einen echten
/// Speicher). Das ist die freundlichere Kollation: Kleinschreibung, Umlaute, Akzente und
/// Ligaturen landen dort, wo die Faltung sie erwartet — die alte Begründung „Titel beginnen
/// selten klein" war gar nicht nötig. Führende Ziffern, Satzzeichen und Emoji sortieren vor „A"
/// und decken sich mit `#`. Das aufgezählte Eingabe-Alphabet steht in `JumpIndexAlphabetTests`.
///
/// **Drei Eimer statt zwei:** Kyrillische, griechische, arabische und ostasiatische Titel
/// sortieren NACH „Z" und bekommen deshalb einen eigenen, HÖHEREN Rang (`beyondZRank`) statt wie
/// früher denselben wie „#". Sichtbar ändert das nichts — dieser hintere Cluster hat weiterhin
/// keinen eigenen Sprungpunkt (Nutzerentscheid 2026-08-27). Er darf nur nicht mehr die Folge
/// zurückfallen lassen, sonst verliert die Suche Buchstaben davor; Begründung und Messung an
/// `nonLatinRank`.
///
/// **Suche:** je Buchstabe EINE binäre Untergrenzen-Suche („erste Position mit Bucket-Rang ≥
/// Ziel-Rang"), macht max. `⌈log₂ n⌉` Sonden-Aufrufe. Der `#`-Bucket fällt bei der A-Suche
/// nebenbei ab (kein eigener Durchlauf nötig, da `#` per Definition VOR `A` liegt) — macht in
/// Summe **O(26·log n)** Sonden-Aufrufe für alle 27 Symbole zusammen. Ein Zwischenspeicher pro
/// Offset verhindert doppelte Sonden-Aufrufe zwischen den 26 Buchstaben-Durchläufen (viele
/// Binärsuchen probieren denselben Mittelpunkt, v. a. den ersten).
public enum AlphabetJumpIndex {
    /// Ein Sprungziel der Leiste: `symbol` ist der sichtbare Buchstabe (oder `"#"`), `offset` die
    /// erste Fensterposition dieses Buchstabens in der sortierten Gesamtliste.
    public struct Letter: Equatable, Sendable {
        public let symbol: String
        public let offset: Int

        public init(symbol: String, offset: Int) {
            self.symbol = symbol
            self.offset = offset
        }
    }

    private static let alphabet: [Character] = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ")

    /// Baut den Buchstaben-Index über eine abstrakte Sonde. `probe(offset)` liefert den Namen an
    /// dieser Position (oder `nil`, wenn dort nichts (mehr) steht, z. B. ein Wettlauf mit einem
    /// parallelen Reload) — Aufrufer-Vertrag: `probe` liest genau EINE Zeile (`limit: 1`), niemals
    /// die ganze Liste. Cancellation-tolerant: bricht an Buchstaben-/Suchschritt-Grenzen ab und
    /// gibt den bis dahin gefundenen Teil zurück, statt zu hängen oder zu werfen.
    public static func build(
        totalCount: Int,
        probe: @Sendable (Int) async -> String?
    ) async -> [Letter] {
        guard totalCount > 0 else { return [] }

        var cache: [Int: String?] = [:]
        var result: [Letter] = []

        func name(at offset: Int) async -> String? {
            if let cached = cache[offset] { return cached }
            let value = await probe(offset)
            cache[offset] = value
            return value
        }

        // Erste Position mit Bucket-Rang ≥ targetRank („lower bound") — Standard-Binärsuche.
        func lowerBound(forRank targetRank: Int) async -> Int {
            var lo = 0
            var hi = totalCount
            while lo < hi {
                if Task.isCancelled { return lo }
                let mid = (lo + hi) / 2
                let value = await name(at: mid)
                if rank(of: value) < targetRank {
                    lo = mid + 1
                } else {
                    hi = mid
                }
            }
            return lo
        }

        for (index, letter) in alphabet.enumerated() {
            if Task.isCancelled { break }
            let targetRank = index + 1 // 'A' → 1 … 'Z' → 26, '#' → 0
            let boundary = await lowerBound(forRank: targetRank)
            // Der #-Bucket (Rang 0) liegt laut Sortier-Annahme VOR 'A' — fällt hier ohne eigene
            // Suche ab, sobald A's Untergrenze > 0 ist ("nur vorhandene Buchstaben").
            if index == 0, boundary > 0 {
                result.append(Letter(symbol: "#", offset: 0))
            }
            if Task.isCancelled { break }
            guard boundary < totalCount else { continue }
            let value = await name(at: boundary) // fast immer schon zwischengespeichert
            if rank(of: value) == targetRank {
                result.append(Letter(symbol: String(letter), offset: boundary))
            }
        }
        return result
    }

    /// `#` (Ziffern/Symbole/nicht-lateinisch) = 0, `A` = 1 … `Z` = 26; `nil` (Sonde ohne Treffer,
    /// z. B. der Wettlauf-Fall oben) fällt auf `Int.max`, damit die Suche eine fehlende Zeile als
    /// "danach" statt fälschlich als "#" behandelt.
    ///
    /// **Der Rang wird VERGLICHEN, nicht am Zeichen abgelesen** (B-724, gemessen am 2026-08-27).
    /// Hier stand vorher eine Zeichenprüfung mit vorgeschaltetem `trimmingCharacters`, und beides
    /// widersprach der Sortierung: Die Datenbank stellt " Avatar" wegen des führenden Leerzeichens
    /// GANZ NACH VORN, der abgeschnittene Rang ordnete denselben Titel dagegen dem `A` zu. Damit
    /// stand mitten im `#`-Bereich ein Buchstaben-Rang, die Folge fiel zurück — und die
    /// Untergrenzen-Suche verlangt eine steigende. Belegt im aufgezählten Eingabe-Alphabet
    /// (`JumpIndexAlphabetTests`): EIN solcher Titel ließ im Prüfaufbau einmal das `A` und einmal
    /// das `Z` komplett aus der Leiste verschwinden.
    ///
    /// Erreichbar ist dieser Fall über Xtream: `ImportMapping.xtreamVOD` übernimmt `stream.name`
    /// ungetrimmt, und solange der Sortiertitel-Stempel einer Quelle noch nicht auf der aktuellen
    /// Fassung steht, sortiert der Katalog nach genau diesem Rohnamen. Der M3U-Parser trimmt
    /// dagegen bereits beim Einlesen.
    ///
    /// Der Anker-Vergleich unten macht die Sache nicht nur für diesen Fall richtig, sondern für
    /// jede Titelform: Er kann nicht zurückfallen, weil er in derselben Ordnung misst, in der die
    /// Sequenz vorliegt. Kosten: bis zu 26 Vergleiche je Sonde, bei rund 450 Sonden für einen
    /// 50.000er-Katalog — gegenüber den Datenbank-Zugriffen nicht messbar.
    private static func rank(of name: String?) -> Int {
        guard let name else { return Int.max }
        guard let first = name.first else { return 0 }
        // Wie viele der Anker „A"…„Z" kommen vor diesem Titel? Das ist der Buchstaben-Rang — und
        // er kann per Konstruktion nicht zurückfallen, weil er aus DEMSELBEN Vergleich stammt, in
        // dem die Sequenz sortiert ist.
        let anchored = alphabet.reduce(into: 0) { count, letter in
            if String(letter).localizedStandardCompare(name) != .orderedDescending { count += 1 }
        }
        guard anchored == alphabet.count else { return anchored }
        // Rang 26 heißt „sortiert hinter allen Ankern" — das trifft Z-Titel UND alles, was hinter
        // dem lateinischen Alphabet liegt. Beide auseinanderzuhalten ist das einzige, wofür das
        // Anfangszeichen noch gebraucht wird.
        return foldsToLatinLetter(first) ? alphabet.count : beyondZRank
    }

    /// Ergibt das Zeichen nach Groß-/Klein- und Akzentfaltung ein A–Z?
    private static func foldsToLatinLetter(_ first: Character) -> Bool {
        let folded = String(first).folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil)
        guard let scalarValue = folded.uppercased().unicodeScalars.first?.value else { return false }
        return (65...90).contains(scalarValue)
    }

    /// Hinter „Z", bewusst OHNE eigenes Symbol: Der hintere Cluster (kyrillisch, griechisch,
    /// arabisch, ostasiatisch) bekommt keinen eigenen Sprungpunkt (Nutzerentscheid 2026-08-27).
    /// Er braucht nur einen eigenen, HÖHEREN Rang, damit die Folge steigend bleibt.
    ///
    /// **Warum der Rang aus dem Vergleich kommt und nicht mehr aus dem Zeichen** (B-724, in zwei
    /// Runden gemessen am 2026-08-27): Die frühere Zeichenprüfung warf alles Nicht-Lateinische auf
    /// `0`. Damit stand am Listenende ein Rang 0, die Folge fiel zurück, und die
    /// Untergrenzen-Suche verlangt eine steigende — in einer Liste aus zwölf lateinischen Titeln
    /// und EINEM griechischen fiel dadurch das `Z` aus der Leiste. Der naheliegende Ersatz,
    /// stattdessen das ANFANGSZEICHEN mit „A" zu vergleichen, war ebenfalls falsch: Die Datenbank
    /// vergleicht ganze Titel, und dabei zählt „Æ" wie „AE" — „Æon Flux" steht deshalb vor
    /// „Alpha", während das Zeichen „Æ" für sich hinter „A" liegt. Ein Rang, der aus einem anderen
    /// Maßstab stammt als die Sortierung, geht früher oder später daneben; deshalb jetzt derselbe.
    private static let beyondZRank = 27
}
