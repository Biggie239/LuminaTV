import Testing
import Foundation
import SwiftData
import IPTVEPG
import IPTVModels
@testable import IPTVSync

/// **Einzelzeiten der Kennungsliste** (B-905 PR 3b, Plan §21.8): Listenladung bei 2.000, 10.000 und
/// 20.000 Kennungen im frischen und im warmen Kontext, die reine Dekodierung samt Prüfung und das
/// Nachschlagen in der Liste. Nur Bericht.
///
/// `TEST_RUNNER_B905_READ_COST=1 TEST_RUNNER_B905_READ_COST_OUTPUT=<Datei> TEST_ONLY="IPTVSyncTests/ProgrammeListLoadMeasurementTests"`
/// schreibt `<Datei>.listload`.
@Suite struct ProgrammeListLoadMeasurementTests {
    typealias Engine = ReadCostEngine

    @Test(.enabled(if: ReadCostEngine.isEnabled))
    func listLoadAndLookup() async throws {
        let reps = Engine.reps
        var lines = ["B-905 PR 3b Kennungsliste, \(reps) Wiederholungen, Median [min–max] in ms (Nachschlagen in µs)"]
        for entries in [2_000, 10_000, 20_000] {
            let data = try await ListLoadDataset.build(entries: entries)
            var fresh: [Double] = []
            var warm: [Double] = []
            for round in 0...reps {
                let store = await data.fx.store(gateOpen: true)
                let loaded = try await store.measureListLoad(playlist: data.fx.playlist)
                let times = try #require(loaded, "Liste mit \(entries) Kennungen wurde nicht geladen")
                if round > 0 {   // Runde 0: Anlauf, ungezählt
                    fresh.append(times.first)
                    warm.append(times.second)
                }
            }
            let decode = try Self.decodeTimes(data, reps: reps)
            let lookup = try Self.lookupMicroseconds(data)
            lines.append(String(
                format: "%d Kennungen (%d Byte): Ladung frisch %@ ms, warm %@ ms; nur Dekodierung und Prüfung %@ ms; "
                    + "Nachschlagen Treffer %.2f µs, Fehltreffer %.2f µs",
                entries, data.payload.entries.count, Self.range(fresh), Self.range(warm), Self.range(decode), lookup.hit, lookup.miss
            ))
        }
        try Engine.write(lines, to: Engine.outputPath(".listload"), title: "B905-LISTENLADUNG")
    }

    private static func range(_ values: [Double]) -> String {
        String(format: "%.3f [%.3f–%.3f]", Engine.median(values), values.min() ?? 0, values.max() ?? 0)
    }

    /// Nur der Leser: Bytes → geprüfte Liste (ohne Abfrage).
    private static func decodeTimes(_ data: ListLoadDataset, reps: Int) throws -> [Double] {
        var times: [Double] = []
        for round in 0...reps {
            let clock = ContinuousClock()
            let start = clock.now
            let list = EPGChannelList(
                formatVersion: data.payload.formatVersion, entryCount: data.payload.entryCount, entries: data.payload.entries
            )
            let span = start.duration(to: clock.now)
            #expect(list != nil)
            if round > 0 { times.append(Double(span.components.seconds) * 1000 + Double(span.components.attoseconds) / 1e15) }
        }
        return times
    }

    /// Mittlere Zeit je `mayHaveRows`, für vorhandene und fehlende Kennungen (10.000 Aufrufe je Fall).
    private static func lookupMicroseconds(_ data: ListLoadDataset) throws -> (hit: Double, miss: Double) {
        let list = try #require(EPGChannelList(
            formatVersion: data.payload.formatVersion, entryCount: data.payload.entryCount, entries: data.payload.entries
        ))
        let boundary = EPGReadOrderFixture.t0
        let calls = 10_000
        func average(_ id: (Int) -> String, expectedHits: Int) -> Double {
            var found = 0
            let clock = ContinuousClock()
            let start = clock.now
            for index in 0..<calls where list.mayHaveRows(id(index % data.entries), after: boundary) { found += 1 }
            let span = start.duration(to: clock.now)
            #expect(found == expectedHits)
            return (Double(span.components.seconds) * 1e6 + Double(span.components.attoseconds) / 1e12) / Double(calls)
        }
        return (average({ "kennung-\($0).tv" }, expectedHits: calls), average({ "fehlt-\($0).tv" }, expectedHits: 0))
    }
}
