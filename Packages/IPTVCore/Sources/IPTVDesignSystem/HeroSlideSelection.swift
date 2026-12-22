import Foundation

/// Reine Auswahl-Logik der Hero-Bühne (B-497, überarbeitet in B-706) — bewusst ohne SwiftData,
/// SwiftUI oder Netzzugriff, damit sie testbar ist: Für `Apple/Shared/` existiert kein Testziel, deshalb
/// gehört jede Hero-Logik hierher. Gleiche Blaupause wie `HeroPageNavigation`.
///
/// Deterministisch statt `Int.random`: Ein Seed pro Sitzung hält die Auswahl innerhalb einer
/// Sitzung stabil. Würfelte die Bühne bei jedem Aufruf neu, mischte sie bei jedem Bildaufbau —
/// genau die Unruhe, die B-481 beseitigt hat.
public enum HeroSlideSelection {
    /// Anzahl Slides in der Bühne (Bestand aus `HomeContent.heroSlideLimit`).
    public static let slideLimit = 6

    /// Seitengröße beim Sammeln. Hängt an der Szenenbild-Quote im echten Bestand (Design,
    /// Abschnitt 13) — nicht an der Bühnenlänge.
    public static let pageSize = 60

    /// Wie viele Kandidaten der Topf fassen soll, aus dem die Sitzung ihre Slides zieht.
    ///
    /// **Der Topf ist der Unterschied zwischen „frisch" und „beliebig" (B-706).** Sechs aus
    /// vierundzwanzig überschneiden sich zwischen zwei Sitzungen im Mittel nur um etwa anderthalb
    /// Titel — die Bühne wirkt lebendig. Ein deutlich größerer Topf verwässerte dagegen das
    /// Versprechen: Rang 60 einer täglich wachsenden Kategorie ist Wochen alt.
    public static let poolTarget = 24

    /// Harte Obergrenze der gelesenen Seiten. Ohne sie könnte eine Kategorie ohne TMDB-Treffer den
    /// Start blockieren — jede Seite ist eine Datenbankabfrage plus eine Sammelabfrage. Fünf
    /// Seiten sind dreihundert Zeilen; bei der Quote, die die Seitengröße motiviert, reicht das
    /// für einen vollen Topf.
    public static let maxPages = 5

    /// Eine gelesene Seite — mit der Angabe, ob dahinter noch etwas kommt.
    ///
    /// **Getrennt von der Trefferzahl, und das ist der Punkt:** Zwischen der Datenbankseite und
    /// den hier ankommenden Einträgen liegt eine Aufbereitung, die Zeilen verwerfen darf. Aus der
    /// Länge dieser Liste auf das Katalogende zu schliessen wäre ein Fehlschluss über eine fremde
    /// Zwischenstufe — und er machte ausgerechnet bei lückenhaften Kategorien die Bühne leer.
    public struct CandidatePage<Element> {
        public let elements: [Element]
        /// Ob die DATENBANK eine volle Seite geliefert hat — unabhängig davon, wie viele Einträge
        /// davon übrig bleiben.
        public let hasMore: Bool

        public init(elements: [Element], hasMore: Bool) {
            self.elements = elements
            self.hasMore = hasMore
        }
    }

    /// **Sammelt die neuesten Kandidaten der Kategorie, bis der Topf voll ist** (B-706).
    ///
    /// **Was hier ersetzt wurde und warum.** Bis B-706 zog die Bühne drei ZUFÄLLIGE Fenster aus dem
    /// Bestand — und zwar aus der alphabetisch sortierten Liste, denn der Leseweg wurde ohne
    /// Sortierangabe aufgerufen. Bei einer Kategorie mit zwölftausend Titeln landete sie damit
    /// praktisch nie bei den neuen; für den Nutzer sah das aus, als zöge die Bühne wahllos aus dem
    /// ganzen Katalog. Gelesen wird jetzt **von vorn**, in der Reihenfolge „neueste zuerst".
    ///
    /// **Warum ein Topf und nicht einfach die ersten sechs:** Die Bühne soll rotieren, nicht jeden
    /// Tag dieselben sechs Titel zeigen. Der Topf ist deterministisch — immer die neuesten —, und
    /// die Abwechslung kommt allein aus `pick(candidates:seed:limit:)`. Damit kann die Bühne nie
    /// wieder irgendwo im Katalog landen.
    ///
    /// **Weiter nach hinten, wenn vorn zu wenig Treffer liegen** (Nutzerentscheid 2026-08-11):
    /// Der Aufrufer entscheidet in `keep`, was zählt — historisch oft nur Titel mit Szenenbild.
    /// Der Startseiten-Hero nutzt seit B-809 `collectNewestPreferringPrimary` (Backdrop zuerst,
    /// Anbieterbild als Auffüllung). Reicht die erste Seite nicht, wird weitergelesen — gedeckelt
    /// auf `maxPages`. Eine volle Bühne hat Vorrang vor der reinen Lehre; bei einer bilderarmen
    /// Kategorie rutschen einzelne ältere Titel mit.
    ///
    /// - Parameters:
    ///   - page: Liefert eine Seite in „neueste zuerst"-Reihenfolge. Eine kürzere Seite als
    ///     angefordert bedeutet Katalogende.
    ///   - keep: Behält aus einer Seite die vom Aufrufer gewünschten Treffer; `needed` ist der
    ///     Restbedarf. **`alreadyTaken` muss VOR dem Begrenzen angewandt werden**, sonst verbraucht
    ///     ein Titel, der schon im Topf liegt, den letzten freien Platz — der Topf verwürfe ihn als
    ///     Dublette, und die Seite wäre abgehakt, obwohl darunter noch brauchbare, neuere Titel
    ///     stehen. Das Aussortieren gehört hierhin und nicht in den Kollektor, weil die Einträge
    ///     der Domäne des Aufrufers gehören; eine hier gebaute Teilliste müsste die Isolationsgrenze
    ///     überqueren, eine Menge von Kennungen nicht.
    ///   - identity: Erkennt denselben Titel über Seitengrenzen hinweg wieder.
    /// **Erbt die Isolation des Aufrufers** (`#isolation`), statt eigene zu haben. Die drei
    /// Bausteine gehören dem Bildschirm — sie greifen auf dessen Datenbankkontext und Bildspeicher
    /// zu. Liefe diese Funktion in einer anderen Domäne, müsste jeder von ihnen die Grenze
    /// überqueren, und der Übersetzer weist das zu Recht ab. Geerbte Isolation ist hier die
    /// Antwort auf die Frage, nicht ihre Umgehung: Es gibt schlicht keinen zweiten Ausführungsort.
    public static func collectNewest<Element>(
        isolation: isolated (any Actor)? = #isolation,
        page: (_ offset: Int, _ limit: Int) async -> CandidatePage<Element>,
        keep: (_ candidates: [Element], _ needed: Int, _ alreadyTaken: Set<String>) async -> [Element],
        identity: (Element) -> String,
        poolTarget: Int = Self.poolTarget,
        pageSize: Int = Self.pageSize,
        maxPages: Int = Self.maxPages,
        isCancelled: () -> Bool = { Task.isCancelled }
    ) async -> [Element] {
        guard poolTarget > 0, pageSize > 0, maxPages > 0 else { return [] }
        var gesehen: Set<String> = []
        var topf: [Element] = []

        for seite in 0..<maxPages {
            if isCancelled() { return [] }
            let gelesen = await page(seite * pageSize, pageSize)
            if isCancelled() { return [] }

            let treffer = await keep(gelesen.elements, poolTarget - topf.count, gesehen)
            if isCancelled() { return [] }
            for kandidat in treffer where gesehen.insert(identity(kandidat)).inserted {
                topf.append(kandidat)
            }
            if topf.count >= poolTarget { return topf }
            // **Das Ende meldet der Lieferant, es wird nicht aus der Trefferzahl geschlossen.**
            // Eine volle Datenbankseite kann nach dem Aufbereiten weniger Einträge tragen — verworfene
            // oder doppelte Zeilen. Aus „weniger als angefordert" auf Katalogende zu schliessen
            // hielte eine lückenhafte Kategorie fälschlich für zu Ende und liesse die Bühne halb leer.
            guard gelesen.hasMore else { return topf }
        }
        return topf
    }

    /// **Zwei-Pass-Sammlung für Option C** (B-809): Zuerst nur Primärtreffer
    /// (TMDB-Backdrops) bis `poolTarget`, danach Lücken mit Sekundärtreffern (Anbieterbilder)
    /// auffüllen. Verhindert, dass flächendeckende `tvg-logo`-Poster den Topf füllen und echte
    /// Backdrop-Titel auf späteren Seiten nie erreicht werden.
    ///
    /// - Parameters:
    ///   - primaryKeep / secondaryKeep: wie `keep` bei `collectNewest`. `secondaryKeep` muss
    ///     `alreadyTaken` (inkl. der hier durchgereichten Primär-IDs) vor dem Begrenzen anwenden;
    ///     sonst können Primärtreffer im kombinierten Ergebnis doppelt erscheinen. Der zweite
    ///     `collectNewest`-Lauf startet mit leerem internen `gesehen` — die Union ist der Vertrag.
    public static func collectNewestPreferringPrimary<Element>(
        isolation: isolated (any Actor)? = #isolation,
        page: (_ offset: Int, _ limit: Int) async -> CandidatePage<Element>,
        primaryKeep: (_ candidates: [Element], _ needed: Int, _ alreadyTaken: Set<String>) async -> [Element],
        secondaryKeep: (_ candidates: [Element], _ needed: Int, _ alreadyTaken: Set<String>) async -> [Element],
        identity: (Element) -> String,
        poolTarget: Int = Self.poolTarget,
        pageSize: Int = Self.pageSize,
        maxPages: Int = Self.maxPages,
        isCancelled: () -> Bool = { Task.isCancelled }
    ) async -> [Element] {
        let primary = await collectNewest(
            isolation: isolation,
            page: page,
            keep: primaryKeep,
            identity: identity,
            poolTarget: poolTarget,
            pageSize: pageSize,
            maxPages: maxPages,
            isCancelled: isCancelled
        )
        if primary.count >= poolTarget || isCancelled() { return primary }

        let primaryIDs = Set(primary.map(identity))
        let secondary = await collectNewest(
            isolation: isolation,
            page: page,
            keep: { candidates, needed, alreadyTaken in
                await secondaryKeep(candidates, needed, alreadyTaken.union(primaryIDs))
            },
            identity: identity,
            poolTarget: poolTarget - primary.count,
            pageSize: pageSize,
            maxPages: maxPages,
            isCancelled: isCancelled
        )
        return primary + secondary
    }

    /// Zieht bis zu `limit` Kandidaten deterministisch. Sind es höchstens `limit`, kommen alle
    /// zurück (in gemischter Reihenfolge). Nie Duplikate.
    public static func pick(candidates: [String], seed: UInt64, limit: Int) -> [String] {
        guard limit > 0, !candidates.isEmpty else { return [] }
        var pool = candidates
        var picked: [String] = []
        var state = Self.mix(seed)
        while picked.count < limit, !pool.isEmpty {
            state = Self.mix(state)
            let index = Int(state % UInt64(pool.count))
            picked.append(pool.remove(at: index))
        }
        return picked
    }

    /// Mischt Elemente deterministisch nach `seed` (Fisher-Yates über denselben Mischer wie `pick`).
    /// B-979: Die Favoriten werden **vor** Bildfilter und Deckel gemischt — sonst erschienen ab dem
    /// 25. Favoriten nie welche. Doppelte Kennungen fallen weg (erste gewinnt).
    public static func mixed<Element>(
        _ elements: [Element], identity: (Element) -> String, seed: UInt64
    ) -> [Element] {
        var byID: [String: Element] = [:]
        var order: [String] = []
        for element in elements where byID[identity(element)] == nil {
            byID[identity(element)] = element
            order.append(identity(element))
        }
        return pick(candidates: order, seed: seed, limit: order.count).compactMap { byID[$0] }
    }

    /// SplitMix64 — kleiner, deterministischer Mischer. Bewusst kein `SystemRandomNumberGenerator`:
    /// Der muss reproduzierbar sein, sonst sind die Tests wertlos und die Bühne mischt pro Aufruf.
    private static func mix(_ value: UInt64) -> UInt64 {
        var mixed = value &+ 0x9E37_79B9_7F4A_7C15
        mixed = (mixed ^ (mixed >> 30)) &* 0xBF58_476D_1CE4_E5B9
        mixed = (mixed ^ (mixed >> 27)) &* 0x94D0_49BB_1331_11EB
        return mixed ^ (mixed >> 31)
    }
}
