import Foundation

/// **Urteile der Seitenmessung** (B-905 PR 3b, Plan §4.6 Nr. 1 bis 3, §21.7, §21.12). Reine Rechnung über
/// gemessene `Run`s; kein Messaufbau.
extension ReadCostEngine {
    static let readArms: [Arm] = [.batch12, .batch64, .grid]

    /// **Feste Trefferzahlen je Arm und Lage** (Gate offen; Plan §21.12 „Lage e"). Eine Sendung zählt nur mit
    /// `stop > Grenze`: a und c treffen, b und d nie (der siebte Bestand ist abgeschaltet). e1 endet im
    /// letzten Bestand genau „jetzt": Jetzt/Gleich trifft nicht, das Raster (Fenster ab −60) trifft. e2
    /// endet genau am Fensterbeginn: weder Jetzt/Gleich noch Raster treffen.
    static func expectedHits(_ arm: Arm, _ lage: Lage) -> Int {
        switch lage {
        case .a, .c: arm.senders
        case .b, .d, .e2: 0
        case .e1: arm == .grid ? arm.senders : 0
        }
    }

    /// Obergrenzen der Abfragen aus PR 3 für **sechs Bestände ohne Liste** (Plan §4.6): Liste 64 und Raster 32.
    /// Lage e hat keine eigene Grenze im Plan; als Deckel gilt der größere Wert von c und d (Bericht).
    static func pr3QueryLimit(_ arm: Arm, _ lage: Lage) -> Int? {
        let table: [Arm: [Lage: Int]] = [
            .batch64: [.a: 70, .b: 140, .c: 460, .d: 460],
            .grid: [.a: 70, .b: 76, .c: 267, .d: 428]
        ]
        guard lage == .e1 || lage == .e2 else { return table[arm]?[lage] }
        return [table[arm]?[.c], table[arm]?[.d]].compactMap { $0 }.max()
    }

    /// Erwartete Abfragen mit Liste (Plan §21.7), nur zum Vergleich im Bericht.
    static func listQueryExpectation(_ arm: Arm, _ lage: Lage) -> Int? {
        let table: [Arm: [Lage: Int]] = [
            .batch64: [.a: 70, .b: 81, .c: 144, .d: 81],
            .grid: [.a: 70, .b: 81, .c: 112, .d: 113],
            .batch12: [.c: 40]
        ]
        return table[arm]?[lage]
    }

    static func find(_ runs: [Run], _ database: String, _ mode: Mode, _ arm: Arm, _ lage: Lage) -> Run? {
        runs.first { $0.database == database && $0.mode == mode && $0.arm == arm && $0.lage == lage }
    }

    /// **Form und Zahl (§4.6 Nr. 1):** Ohne Liste unter den Grenzen von PR 3; Trefferzahlen fest. Liefert
    /// Zeilen und die Zahl der Verstöße.
    static func countVerdicts(_ runs: [Run]) -> (lines: [String], torn: [String]) {
        var lines = ["Abfragezahl ohne Liste gegen die Grenzen von PR 3 (sechs Bestände, je Seite im frischen Kontext):"]
        var torn: [String] = []
        for run in runs where run.mode == .noLists {
            guard let limit = pr3QueryLimit(run.arm, run.lage) else { continue }
            let ok = run.freshQueries <= limit
            let line = "  \(run.database) \(run.arm.label) Lage \(run.lage.rawValue): \(run.freshQueries) ≤ \(limit) → "
                + (ok ? "erfüllt" : "GERISSEN")
            lines.append(line)
            if !ok { torn.append(line) }
        }
        lines.append("Abfragezahl mit Liste, gemessen gegen die Erwartung aus Plan §21.7 (nur Bericht):")
        for run in runs where run.mode == .lists && run.database != "D1" {
            guard let expected = listQueryExpectation(run.arm, run.lage) else { continue }
            lines.append("  \(run.database) \(run.arm.label) Lage \(run.lage.rawValue): \(run.freshQueries) (erwartet \(expected))")
        }
        lines.append("Treffer gegen die festen Erwartungen (Schalter offen, jeder Modus):")
        var mismatches = 0
        for run in runs where run.mode != .closed && run.database != "D1" {
            let expected = expectedHits(run.arm, run.lage)
            if run.hits != expected {
                mismatches += 1
                lines.append("  ABWEICHUNG \(run.database) \(run.mode.rawValue) \(run.arm.label) Lage \(run.lage.rawValue): \(run.hits) statt \(expected)")
            }
        }
        if mismatches == 0 { lines.append("  alle Trefferzahlen wie erwartet") }
        return (lines, torn)
    }

    /// **Seitenzeit (§4.6 Nr. 3, Fassung 2026-12-04):** Schalter offen mit Listen gegen dieselbe Datenbank,
    /// denselben Arm, Schalter zu. a und b: höchstens ×1,25 derselben Lage **oder** höchstens 2 ms mehr;
    /// c, d, e1, e2: höchstens ×1,5 von Lage a. Frisch und warm getrennt.
    static func timeVerdicts(_ runs: [Run], databases: [String]) -> (lines: [String], torn: [String]) {
        var lines: [String] = []
        var torn: [String] = []
        for database in databases {
            for phase in Phase.allCases {
                lines.append("Seitenzeit mit Liste, \(database), \(phase.rawValue), gegen Schalter zu:")
                for arm in readArms {
                    for lage in Lage.allCases {
                        guard let open = find(runs, database, .lists, arm, lage) else { continue }
                        let simple = lage == .a || lage == .b
                        guard let closed = find(runs, database, .closed, arm, simple ? lage : .a) else { continue }
                        let ratio = open.median(phase) / closed.median(phase)
                        let more = open.median(phase) - closed.median(phase)
                        let ok = simple ? (ratio <= 1.25 || more <= 2) : ratio <= 1.5
                        let line = String(
                            format: "  %@ Lage %@: offen %.1f ms, zu (Lage %@) %.1f ms, ×%.2f, %+.1f ms (Grenze %@) → %@",
                            arm.label, lage.rawValue, open.median(phase), simple ? lage.rawValue : "a",
                            closed.median(phase), ratio, more, simple ? "×1,25 oder 2 ms" : "×1,5", ok ? "erfüllt" : "GERISSEN"
                        )
                        lines.append(line)
                        if !ok { torn.append("\(database) \(phase.rawValue) \(line.trimmingCharacters(in: .whitespaces))") }
                    }
                }
            }
        }
        return (lines, torn)
    }

    /// **Größe (§4.6 Nr. 2):** dieselbe Seite bei 1.500 statt 500 Sendern je Bestand, höchstens ×1,3 (gleiche
    /// Speicherart, Schalter offen, gleicher Modus). Mit Liste ist das Urteil, ohne Liste der Bericht von PR 3.
    static func sizeVerdicts(_ runs: [Run]) -> (lines: [String], torn: [String]) {
        var lines: [String] = []
        var torn: [String] = []
        for mode in [Mode.lists, .noLists] {
            for phase in Phase.allCases {
                lines.append("Größe, D6 groß gegen D6, \(mode == .lists ? "mit Liste" : "ohne Liste"), \(phase.rawValue), Grenze ×1,3:")
                for arm in readArms {
                    for lage in Lage.allCases {
                        guard let small = find(runs, "D6", mode, arm, lage),
                              let big = find(runs, "D6 groß", mode, arm, lage) else { continue }
                        let ratio = big.median(phase) / small.median(phase)
                        let ok = ratio <= 1.3
                        let line = String(
                            format: "  %@ Lage %@: %.1f → %.1f ms, ×%.2f → %@", arm.label, lage.rawValue,
                            small.median(phase), big.median(phase), ratio, ok ? "erfüllt" : "GERISSEN"
                        )
                        lines.append(line)
                        if !ok, mode == .lists { torn.append("\(phase.rawValue) \(line.trimmingCharacters(in: .whitespaces))") }
                    }
                }
            }
        }
        return (lines, torn)
    }

    /// Zusammenfassung eines Kriteriums in einer Zeile.
    static func summary(_ title: String, torn: [String]) -> String {
        torn.isEmpty ? "\(title): erfüllt" : "\(title): GERISSEN (\(torn.count) Zeilen)"
    }
}
