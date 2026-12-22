import Testing
import Foundation
import SwiftData
import IPTVEPG
import IPTVModels
@testable import IPTVSync

/// **Gemeinsame Mechanik der Seitenmessung** (B-905 PR 3 und 3b, Plan §4.6, §21.7, §21.8): Arme, Läufe,
/// Zeitnahme, Auswertung. Nur Messaufbau, kein Produktionscode. Die Suiten `ProgrammeReadCost…Tests`
/// laufen nur mit `TEST_RUNNER_B905_READ_COST=1` und schreiben ihre Zeilen in Dateien
/// (`B905_READ_COST_OUTPUT` samt Endung je Teil; ein grüner Lauf verwirft sein Protokoll).
enum ReadCostEngine {
    typealias Lage = ReadCostDataset.Lage
    typealias Lookup = LiveProgrammeLayout.ChannelLookup
    private static let environment = ProcessInfo.processInfo.environment

    static func value(_ key: String) -> String? {
        for candidate in [key, "TEST_RUNNER_\(key)"] {
            if let value = environment[candidate], !value.isEmpty { return value }
        }
        return nil
    }

    static let isEnabled = value("B905_READ_COST") != nil
    static var reps: Int { Int(value("B905_READ_COST_REPS") ?? "") ?? 5 }

    /// Ausgabepfad eines Teils: die Basis aus `B905_READ_COST_OUTPUT` plus Endung.
    static func outputPath(_ suffix: String) -> String {
        let base = value("B905_READ_COST_OUTPUT") ?? URL.temporaryDirectory.appending(path: "b905-read-cost.txt").path
        return base + suffix
    }

    /// Die Arme: Liste einzeln (je Sender eine Lesung, der Weg von `release/2.0` und des Players),
    /// Seitenlesung mit 12 und 64 Sendern, Raster mit 32 Spuren.
    enum Arm: String, CaseIterable {
        case single12, single64, batch12, batch64, grid
        var label: String {
            switch self {
            case .single12: "Liste einzeln 12"
            case .single64: "Liste einzeln 64"
            case .batch12: "Liste Seite 12"
            case .batch64: "Liste Seite 64"
            case .grid: "Raster 32×3 h"
            }
        }
        var senders: Int {
            switch self {
            case .single12, .batch12: 12
            case .single64, .batch64: 64
            case .grid: 32
            }
        }
    }

    /// Schalter und Listen eines Laufs: Schalter zu (Vergleichswert), Schalter offen mit Listen, offen
    /// ohne Listen (`setChannelListsEnabledForTesting(false)`), offen mit Listen nur an zwei Beständen.
    enum Mode: String { case closed, lists, noLists, mixed }

    enum Phase: String, CaseIterable { case fresh = "frisch", warm = "warm" }

    struct Run {
        var database: String
        var mode: Mode
        var arm: Arm
        var lage: Lage
        var fresh: [Double]
        var warm: [Double]
        var freshQueries: Int
        var warmQueries: Int
        var hits: Int

        func times(_ phase: Phase) -> [Double] { phase == .fresh ? fresh : warm }
        func median(_ phase: Phase) -> Double { ReadCostEngine.median(times(phase)) }
        func queries(_ phase: Phase) -> Int { phase == .fresh ? freshQueries : warmQueries }
    }

    static func median(_ values: [Double]) -> Double {
        let sorted = values.sorted()
        guard !sorted.isEmpty else { return 0 }
        let mid = sorted.count / 2
        return sorted.count % 2 == 1 ? sorted[mid] : (sorted[mid - 1] + sorted[mid]) / 2
    }

    static func milliseconds(_ body: () async throws -> Void) async rethrows -> Double {
        let clock = ContinuousClock()
        let start = clock.now
        try await body()
        let span = start.duration(to: clock.now)
        return Double(span.components.seconds) * 1000 + Double(span.components.attoseconds) / 1e15
    }

    // MARK: Seiten

    /// Eine Seite des Arms; liefert die Zahl der Sender mit Treffer.
    static func page(_ arm: Arm, store: ProgrammeStore, fx: EPGReadOrderFixture, lookups: [Lookup]) async throws -> Int {
        let now = EPGReadOrderFixture.t0
        switch arm {
        case .single12, .single64:
            var hits = 0
            for lookup in lookups.prefix(arm.senders) {
                let read = try await store.nowNextRead(lookup: lookup, sourceID: fx.playlist, at: now)
                if read.nowNext.now != nil || read.nowNext.next != nil { hits += 1 }
            }
            return hits
        case .batch12, .batch64:
            let read = try await store.nowNextBatch(lookups: Array(lookups.prefix(arm.senders)), sourceID: fx.playlist, at: now)
            return read.results.values.filter { $0.now != nil || $0.next != nil }.count
        case .grid:
            let read = try await store.programmes(
                lookups: Array(lookups.prefix(32)), sourceID: fx.playlist, window: fx.window(-60, 120), resolvingAt: now
            )
            return read.lanes.values.filter { !$0.isEmpty }.count
        }
    }

    struct Case {
        var database: String
        var mode: Mode
        var arm: Arm
        var lage: Lage
        var lookups: [Lookup]
        var label: String?
    }

    /// Je Wiederholung ein frischer `ProgrammeStore` (frischer Lesekontext). **Anlauf:** Die einmalige
    /// B-599-Diagnose je Instanz läuft vor der Zeitnahme über einen Sender außerhalb der Seite, **mit
    /// abgeschalteten Listen** — sonst lüde schon der Anlauf die Listen und die erste Seite fände sie im
    /// Kontext. Dann folgt die erste Seite im frischen Kontext („frisch"), danach derselbe Aufruf
    /// nochmals auf demselben Store („warm"). Zähler vor jeder Seite zurückgesetzt. Runde 0 zählt nicht.
    static func measure(_ spec: Case, fx: EPGReadOrderFixture, reps: Int) async throws -> Run {
        let burn = try fx.lookup("burn", name: "Anlauf")
        let listsOn = spec.mode == .lists || spec.mode == .mixed
        var run = Run(
            database: spec.database, mode: spec.mode, arm: spec.arm, lage: spec.lage, fresh: [], warm: [],
            freshQueries: 0, warmQueries: 0, hits: 0
        )
        for round in 0...reps {
            let store = await fx.store(gateOpen: spec.mode != .closed)
            await store.setChannelListsEnabledForTesting(false)
            _ = try await store.nowNextRead(lookup: burn, sourceID: fx.playlist, at: EPGReadOrderFixture.t0)
            await store.setChannelListsEnabledForTesting(listsOn)
            await store.resetReadCountersForTesting()
            let first = try await milliseconds {
                run.hits = try await page(spec.arm, store: store, fx: fx, lookups: spec.lookups)
            }
            run.freshQueries = await store.readQueryCount
            await store.resetReadCountersForTesting()
            let second = try await milliseconds { _ = try await page(spec.arm, store: store, fx: fx, lookups: spec.lookups) }
            run.warmQueries = await store.readQueryCount
            if round > 0 {   // Runde 0: Anlauf, ungezählt
                run.fresh.append(first)
                run.warm.append(second)
            }
        }
        return run
    }

    /// Alle Läufe einer Datenbank in einem Modus: je Arm und Lage.
    static func runs(
        _ database: String, data: ReadCostDataset, mode: Mode, arms: [Arm], lagen: [Lage]
    ) async throws -> [Run] {
        var result: [Run] = []
        for arm in arms {
            for lage in lagen {
                let spec = Case(database: database, mode: mode, arm: arm, lage: lage, lookups: try data.lookups(lage), label: nil)
                result.append(try await measure(spec, fx: data.fx, reps: reps))
            }
        }
        return result
    }

    // MARK: Tabellen und Ablage

    private static func range(_ values: [Double]) -> String {
        String(format: "%.1f [%.1f–%.1f]", median(values), values.min() ?? 0, values.max() ?? 0)
    }

    static func table(_ runs: [Run]) -> [String] {
        ["Datenbank | Modus | Arm | Lage | frisch Median [min–max] ms | Abfragen | warm Median [min–max] ms | Abfragen | Treffer (erwartet)"]
            + runs.map { run in
                let expected = run.mode == .closed ? "–" : "\(expectedHits(run.arm, run.lage))"
                return "\(run.database) | \(run.mode.rawValue) | \(run.arm.label) | \(run.lage.rawValue) | "
                    + "\(range(run.fresh)) | \(run.freshQueries) | \(range(run.warm)) | \(run.warmQueries) | \(run.hits) (\(expected))"
            }
    }

    private static func encode(_ run: Run) -> String {
        func list(_ values: [Double]) -> String { values.map { String(format: "%.4f", $0) }.joined(separator: ",") }
        return [
            run.database, run.mode.rawValue, run.arm.rawValue, run.lage.rawValue, list(run.fresh), list(run.warm),
            "\(run.freshQueries)", "\(run.warmQueries)", "\(run.hits)"
        ].joined(separator: "|")
    }

    private static func decode(_ line: String) -> Run? {
        let parts = line.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 9, let mode = Mode(rawValue: parts[1]), let arm = Arm(rawValue: parts[2]),
              let lage = Lage(rawValue: parts[3]), let freshQueries = Int(parts[6]), let warmQueries = Int(parts[7]),
              let hits = Int(parts[8]) else { return nil }
        func list(_ text: String) -> [Double] { text.split(separator: ",").compactMap { Double($0) } }
        return Run(
            database: parts[0], mode: mode, arm: arm, lage: lage, fresh: list(parts[4]), warm: list(parts[5]),
            freshQueries: freshQueries, warmQueries: warmQueries, hits: hits
        )
    }

    static func save(_ runs: [Run], to path: String) throws {
        try runs.map(encode).joined(separator: "\n").write(toFile: path, atomically: true, encoding: .utf8)
    }

    static func load(from path: String) -> [Run] {
        guard let text = try? String(contentsOfFile: path, encoding: .utf8) else { return [] }
        return text.split(separator: "\n").compactMap { decode(String($0)) }
    }

    static func write(_ lines: [String], to path: String, title: String) throws {
        let report = lines.joined(separator: "\n")
        try report.write(toFile: path, atomically: true, encoding: .utf8)
        print("\(title) Datei: \(path)\n\(report)")
    }
}
