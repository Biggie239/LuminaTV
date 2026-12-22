import Testing
import Foundation
import SwiftData
import IPTVEPG
import IPTVModels
@testable import IPTVSync

/// **Paketmessung der Seitenlesung, Teil 1: D1 und D6** (B-905 PR 3 und 3b, Plan §4.6, §21.8): Seitenzeit,
/// Abfragezahl, Weg ohne Liste, gemischter Bestand und die Einzelzeiten.
///
/// Läuft nur mit gesetztem Umgebungsschalter, sonst übersprungen — es bleibt kein Dauerwerkzeug:
/// `TEST_RUNNER_B905_READ_COST=1 TEST_ONLY="IPTVSyncTests/ProgrammeReadCostMeasurementTests"`
/// - `B905_READ_COST_REPS` (optional, Standard 5): Wiederholungen je Messung.
/// - `B905_READ_COST_OUTPUT` (optional): Basis der Ausgabedateien; dieser Teil schreibt die Basis selbst und
///   `<Basis>.tsv`. Teil 2 (D6 groß) schreibt `<Basis>.large` und `.large.tsv`, die Urteile `<Basis>.verdict`.
///
/// Gemessen wird die Seite: Liste 12 und 64 Sender, Raster 32 Sender × 3 Stunden; **erster Aufruf im frischen
/// Lesekontext und warmer Wiederholungsaufruf getrennt** (Median aus fünf, min/max). Näherungswert:
/// Simulator, In-Memory-Speicher des Hosts, kein Gerät.
@Suite struct ProgrammeReadCostMeasurementTests {
    typealias Engine = ReadCostEngine
    typealias Lage = ReadCostDataset.Lage

    @Test(.enabled(if: ReadCostEngine.isEnabled))
    func readCostOfThePagesD1AndD6() async throws {
        let reps = Engine.reps
        var report = ["B-905 PR 3b Seitenlesung, \(reps) Wiederholungen, Zeiten in ms: Median [min–max]"]
        var all: [Engine.Run] = []

        let one = try await ReadCostDataset.build(channels: 500, stores: 1, withHidden: false)
        report.append("D1: ein eigener Bestand, 500 Sender, \(one.rows) Zeilen")
        all += try await Engine.runs("D1", data: one, mode: .closed, arms: Engine.Arm.allCases, lagen: [.a, .b])
        all += try await Engine.runs("D1", data: one, mode: .lists, arms: Engine.readArms, lagen: [.a, .b])

        let six = try await ReadCostDataset.build(channels: 500, stores: 6, withHidden: true)
        report.append("D6: sechs Bestände plus ein siebter, 500 Sender je Bestand, \(six.rows) Zeilen")
        report += Self.listShapes(six)
        all += try await Engine.runs("D6", data: six, mode: .closed, arms: [.single64] + Engine.readArms, lagen: [.a, .b])
        all += try await Engine.runs("D6", data: six, mode: .lists, arms: Engine.Arm.allCases, lagen: Lage.allCases)
        all += try await Engine.runs("D6", data: six, mode: .noLists, arms: Engine.Arm.allCases, lagen: Lage.allCases)

        // Gemischt: zwei zusätzliche Bestände mit Liste (Plätze 1 und 2), drei ohne (3, 4 und der letzte).
        let unlisted = Array(six.stores[3...])
        try six.dropListMarks(of: unlisted)
        all += try await Engine.runs("D6", data: six, mode: .mixed, arms: Engine.readArms, lagen: Lage.allCases)
        try six.restoreListMarks(of: unlisted)

        try Engine.save(all, to: Engine.outputPath(".tsv"))
        report += Engine.table(all)
        report += await Self.extras(six, reps: reps)
        let counts = Engine.countVerdicts(all)
        let times = Engine.timeVerdicts(all, databases: ["D6"])
        report += counts.lines + times.lines
        report.append(Engine.summary("Kriterium Nr. 1 (Form und Zahl, D6)", torn: counts.torn))
        report.append(Engine.summary("Kriterium Nr. 3 (Seitenzeit mit Liste, D6)", torn: times.torn))
        try Engine.write(report, to: Engine.outputPath(""), title: "B905-MESSUNG")
    }

    private static func listShapes(_ data: ReadCostDataset) -> [String] {
        data.stores.enumerated().map { position, id in
            let shape = data.listShapes[id]
            return "  Listenzeile Bestand \(position): \(shape?.entries ?? 0) Einträge, \(shape?.bytes ?? 0) Byte"
        } + ["  Listenzeile siebter Bestand: \(data.hidden.flatMap { data.listShapes[$0]?.entries } ?? 0) Einträge"]
    }

    // MARK: Einzelzeiten, Lastfall, Schnappschuss

    /// Die Zusatzmessungen (nur Bericht).
    private static func extras(_ data: ReadCostDataset, reps: Int) async -> [String] {
        do {
            return try await singleTimings(data) + heavyCase(data, reps: reps) + snapshotCost(data, reps: reps)
        } catch {
            return ["Zusatzmessung abgebrochen: \(error)"]
        }
    }

    private static func singleTimings(_ data: ReadCostDataset) async throws -> [String] {
        let fx = data.fx
        let store = await fx.store(gateOpen: true)
        let external = data.stores[1]
        let marker = try #require(try fx.marker(of: external))
        let targets = SingleTimingTargets(
            strict: EPGReadStore(storeID: external, access: .strict(generation: marker)),
            own: EPGReadStore(storeID: fx.playlist, access: .ownLegacy(generation: try fx.marker(of: fx.playlist))),
            hitID: ReadCostDataset.id(.a, 0), missID: ReadCostDataset.id(.b, 0),
            names: (0..<64).map { "Sender \(ReadCostDataset.id(.a, $0))" }
        )
        var lines = ["Einzelzeiten auf D6 (Mittel aus 200 Aufrufen, ms je Aufruf):"]
        for single in try await store.measureSingles(targets, repetitions: 200) {
            lines.append(String(format: "  %@: %.3f", single.label, single.milliseconds))
        }
        return lines
    }

    /// Lastfall (nur Bericht): Rohkennung abweichend, zwei auflösende Namen, mit und ohne Liste.
    private static func heavyCase(_ data: ReadCostDataset, reps: Int) async throws -> [String] {
        let heavy = try data.heavyLookups()
        var lines: [String] = []
        for mode in [Engine.Mode.lists, .noLists] {
            for arm in [Engine.Arm.batch64, .grid] {
                let spec = Engine.Case(database: "D6", mode: mode, arm: arm, lage: .a, lookups: heavy, label: "Lastfall")
                let run = try await Engine.measure(spec, fx: data.fx, reps: reps)
                lines.append(String(
                    format: "Lastfall (Rohkennung abweichend, zwei auflösende Namen), %@, %@: frisch %.1f [%.1f–%.1f] ms (%d Abfragen), "
                        + "warm %.1f ms (%d Abfragen), %d Treffer",
                    mode.rawValue, arm.label, run.median(.fresh), run.fresh.min() ?? 0, run.fresh.max() ?? 0, run.freshQueries,
                    run.median(.warm), run.warmQueries, run.hits
                ))
            }
        }
        return lines
    }

    /// Schnappschuss mit 1.000 Änderungszeilen (nur Bericht): derselbe Zustand, viele Zeilen.
    private static func snapshotCost(_ data: ReadCostDataset, reps: Int) async throws -> [String] {
        let fx = data.fx
        func spec() throws -> Engine.Case {
            Engine.Case(database: "D6", mode: .lists, arm: .batch64, lage: .a, lookups: try data.lookups(.a), label: nil)
        }
        let before = try await Engine.measure(try spec(), fx: fx, reps: reps)
        for index in 0..<1_000 { try await fx.setEnabled(data.stores[1], index % 2 == 1) }
        let after = try await Engine.measure(try spec(), fx: fx, reps: reps)
        return [String(
            format: "Schnappschuss, Liste Seite 64 Lage a: %.1f ms vor, %.1f ms mit 1.000 zusätzlichen Änderungszeilen (%d Abfragen)",
            before.median(.fresh), after.median(.fresh), after.freshQueries
        )]
    }
}

@Suite struct ProgrammeReadCostLargeMeasurementTests {
    typealias Engine = ReadCostEngine
    typealias Lage = ReadCostDataset.Lage

    /// **Teil 2: D6 groß** (1.500 Sender je Bestand) — eigener Lauf wegen der Bauzeit des Datenbestands.
    @Test(.enabled(if: ReadCostEngine.isEnabled))
    func readCostOfThePagesD6Large() async throws {
        let reps = Engine.reps
        var report = ["B-905 PR 3b Seitenlesung, D6 groß, \(reps) Wiederholungen, Zeiten in ms: Median [min–max]"]
        let large = try await ReadCostDataset.build(channels: 1_500, stores: 6, withHidden: true)
        report.append("D6 groß: sechs Bestände plus ein siebter, 1.500 Sender je Bestand, \(large.rows) Zeilen")
        var all = try await Engine.runs("D6 groß", data: large, mode: .closed, arms: Engine.readArms, lagen: [.a, .b])
        all += try await Engine.runs("D6 groß", data: large, mode: .lists, arms: Engine.readArms, lagen: Lage.allCases)
        all += try await Engine.runs("D6 groß", data: large, mode: .noLists, arms: Engine.readArms, lagen: Lage.allCases)
        try Engine.save(all, to: Engine.outputPath(".large.tsv"))
        report += Engine.table(all)
        let counts = Engine.countVerdicts(all)
        let times = Engine.timeVerdicts(all, databases: ["D6 groß"])
        report += counts.lines + times.lines
        report.append(Engine.summary("Kriterium Nr. 1 (Form und Zahl, D6 groß)", torn: counts.torn))
        report.append(Engine.summary("Kriterium Nr. 3 (Seitenzeit mit Liste, D6 groß)", torn: times.torn))
        try Engine.write(report, to: Engine.outputPath(".large"), title: "B905-MESSUNG-GROSS")
    }
}

@Suite struct ProgrammeReadCostVerdictTests {
    typealias Engine = ReadCostEngine

    /// **Teil 3: Größe (§4.6 Nr. 2)** aus den beiden abgelegten Läufen; läuft nach Teil 1 und 2.
    @Test(.enabled(if: ReadCostEngine.isEnabled))
    func sizeVerdict() throws {
        let runs = Engine.load(from: Engine.outputPath(".tsv")) + Engine.load(from: Engine.outputPath(".large.tsv"))
        let size = Engine.sizeVerdicts(runs)
        let lines = size.lines + [Engine.summary("Kriterium Nr. 2 (Größe, mit Liste)", torn: size.torn)]
        try Engine.write(lines, to: Engine.outputPath(".verdict"), title: "B905-URTEIL")
    }
}
