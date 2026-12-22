import Foundation

/// **Ein Katalogeintrag als Eingabe der Gruppierung** (B-908). Nur die Felder, die die Regeln
/// aus Plan 3.2 brauchen — die Funktion bleibt frei von Modell- und Speichertypen.
public struct TitleGroupingEntry: Sendable, Equatable {
    public let name: String
    /// Die bereits normalisierte Nummer, falls der Aufrufer sie schon hat (`TMDBNumber`).
    public let number: Int?
    /// Der Rohwert des Anbieters; wird mit `TMDBNumber.normalized` gelesen, wenn `number` fehlt.
    public let rawNumber: String?
    public let kind: ChannelKind
    public let sourceKind: SourceKind
    /// M3U-Folgenzeile einer Serie: bleibt immer ohne Kennung (Regel 3.2.5).
    public let isEpisodeRow: Bool

    public init(
        name: String,
        number: Int? = nil,
        rawNumber: String? = nil,
        kind: ChannelKind,
        sourceKind: SourceKind,
        isEpisodeRow: Bool = false
    ) {
        self.name = name
        self.number = number
        self.rawNumber = rawNumber
        self.kind = kind
        self.sourceKind = sourceKind
        self.isEpisodeRow = isEpisodeRow
    }

    /// Die gültige Nummer. Nur Xtream trägt eine; M3U und Stalker kennen keine (Regel 3.2.5).
    var effectiveNumber: Int? {
        guard sourceKind == .xtream else { return nil }
        if let number { return TMDBNumber.normalized(number) }
        return rawNumber.flatMap(TMDBNumber.normalized)
    }

    var isGroupable: Bool { kind != .live && !isEpisodeRow }
}

/// **Die Zuordnung der Kennungen** (B-908, Plan 3.2) — reine Funktion über alle Einträge einer
/// (Quelle, Art), ein Durchgang mit Wörterbüchern, kein I/O.
public enum TitleGrouping {
    /// Je Eingabe genau eine Kennung, in derselben Reihenfolge.
    ///
    /// 1. Nummer normalisieren (`TMDBNumber`); verschiedene Nummern kommen nie zusammen.
    /// 2. Kernfenster je Nummer: drei Jahre mit den meisten Einträgen (`coreYears`). Jahr fehlt
    ///    oder liegt im Fenster: `t:N`; sonst `t:N:Jahr`.
    /// 3. Ohne Nummer, mit Jahr: `n:Titel|Jahr`. Passt dieser Schlüssel zu **genau einer**
    ///    Nummerngruppe (einer `t:`-Kennung), übernimmt der Eintrag deren Kennung; bei null oder
    ///    mehreren bleibt er `n:`. Ohne Jahr nie.
    /// 4. Live-Sender und M3U-Folgenzeilen bleiben leer.
    public static func assign(_ entries: [TitleGroupingEntry]) -> [String] {
        // Durchgang 1: Nummer, Jahr und (nur wo nötig) Namensschlüssel je Eintrag.
        let (facts, yearCounts) = collectFacts(entries)

        // Durchgang 2: Kernfenster je Nummer.
        let anchors = yearCounts.mapValues(coreYears)

        // Durchgang 3: Kennungen der Nummerneinträge; Namensschlüssel → Nummernkennungen.
        var identities = [String](repeating: TitleIdentity.none, count: entries.count)
        var numberedIdentities: [String: Set<String>] = [:]
        for index in entries.indices {
            guard let number = facts[index].number else { continue }
            let identity = identity(number: number, year: facts[index].year, anchor: anchors[number])
            identities[index] = identity
            if let key = facts[index].nameKey { numberedIdentities[key, default: []].insert(identity) }
        }

        // Durchgang 4: Einträge ohne Nummer.
        for index in entries.indices where entries[index].isGroupable && facts[index].number == nil {
            guard let key = facts[index].nameKey else { continue }
            if let matches = numberedIdentities[key], matches.count == 1, let only = matches.first {
                identities[index] = only
            } else {
                identities[index] = TitleIdentity.name(key: key)
            }
        }
        return identities
    }

    /// Durchgang 1 von `assign`: je Eintrag Nummer und Jahr, Jahreszählung je Nummer, dann die
    /// Namensschlüssel. Ohne Nummer ist der Schlüssel die Kennung; mit Nummer dient er nur als
    /// Brücke für einen Eintrag ohne Nummer **desselben Jahres** und wird nur dann gerechnet
    /// (Plan 9, Messung P2: der Vergleichstitel ist der teure Teil; bei Testanbieter A (Xtream) haben
    /// ~0,6 % der Filme keine Nummer, aber ein Jahr).
    private static func collectFacts(_ entries: [TitleGroupingEntry]) -> ([Fact], [Int: [Int: Int]]) {
        var facts = [Fact](repeating: Fact(), count: entries.count)
        var yearCounts: [Int: [Int: Int]] = [:]
        var unnumberedYears = Set<Int>()
        for (index, entry) in entries.enumerated() where entry.isGroupable {
            let number = entry.effectiveNumber
            let year = TitleSanitizer.identityYear(entry.name)
            facts[index] = Fact(number: number, year: year)
            guard let year else { continue }
            if let number {
                yearCounts[number, default: [:]][year, default: 0] += 1
            } else {
                unnumberedYears.insert(year)
            }
        }
        for index in entries.indices {
            guard let year = facts[index].year else { continue }
            if facts[index].number == nil || unnumberedYears.contains(year) {
                facts[index].nameKey = TitleIdentity.nameKey(for: entries[index].name, year: year)
            }
        }
        return (facts, yearCounts)
    }

    /// Das **Kernfenster** einer Nummer: drei aufeinanderfolgende Jahre (Mitte ±1) mit den meisten
    /// Einträgen; bei Gleichstand das Fenster mit dem stärkeren Mitteljahr, danach das frühere.
    /// 2023/2024/2025 mit je einem Eintrag bleibt so zusammen (Plan 3.2.2), „Hunters (2021)“
    /// neben „Fox Hunt (2025)“ wird abgetrennt. Das feste Fenster verhindert, dass eine lange
    /// Kette einzelner Jahre (2019…2025) zu einer Gruppe zusammenwächst.
    static func coreYears(_ counts: [Int: Int]) -> ClosedRange<Int> {
        var best: CoreWindow?
        for year in counts.keys {
            for start in (year - 2)...year {
                let candidate = CoreWindow(
                    start: start,
                    total: (start...(start + 2)).reduce(0) { $0 + (counts[$1] ?? 0) },
                    middle: counts[start + 1] ?? 0
                )
                if best.map({ candidate.beats($0) }) ?? true { best = candidate }
            }
        }
        guard let best else { return 0...0 }
        return best.start...(best.start + 2)
    }

    /// Ein Dreijahresfenster mit Eintragszahl gesamt und im Mitteljahr.
    private struct CoreWindow {
        let start: Int
        let total: Int
        let middle: Int

        /// Mehr Einträge, dann stärkeres Mitteljahr, dann früheres Fenster.
        func beats(_ other: Self) -> Bool {
            if total != other.total { return total > other.total }
            if middle != other.middle { return middle > other.middle }
            return start < other.start
        }
    }

    private static func identity(number: Int, year: Int?, anchor: ClosedRange<Int>?) -> String {
        guard let year, let anchor, !anchor.contains(year) else { return TitleIdentity.number(number) }
        return TitleIdentity.outlier(number: number, year: year)
    }

    private struct Fact {
        var number: Int?
        var year: Int?
        var nameKey: String?
    }
}
