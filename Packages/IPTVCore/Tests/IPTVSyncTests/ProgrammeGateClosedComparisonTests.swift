import Testing
import Foundation
import SwiftData
import IPTVEPG
import IPTVModels
@testable import IPTVSync

/// **Gegenprobe „Schalter zu" gegen die Merge-Basis** (B-905 PR 3, Plan §4.6 Nr. 4).
///
/// **Nutzt ausschließlich APIs von `release/2.0`** (`nowNext(lookup:sourceID:at:)`,
/// `programmes(lookups:sourceID:window:resolvingAt:)`, die Modelle) und eine eigene kleine Fixture — die
/// Datei läuft unverändert auf der Merge-Basis (in einem eigenen, temporären Arbeitsbaum) und auf dem
/// PR-Kopf, abwechselnd Basis, PR, Basis, PR. Auf dem PR-Kopf ist der Freigabeschalter ab Werk zu.
///
/// Läuft nur mit Umgebungsschalter, sonst übersprungen — kein Dauerwerkzeug:
/// `TEST_RUNNER_B905_COMPARE=1 TEST_RUNNER_B905_COMPARE_LABEL=BASE|PR TEST_RUNNER_B905_COMPARE_OUTPUT=<Datei>`
/// `TEST_ONLY="IPTVSyncTests/ProgrammeGateClosedComparisonTests"`
@Suite struct ProgrammeGateClosedComparisonTests {
    private static let environment = ProcessInfo.processInfo.environment

    private static func value(_ key: String) -> String? {
        for candidate in [key, "TEST_RUNNER_\(key)"] {
            if let value = environment[candidate], !value.isEmpty { return value }
        }
        return nil
    }

    private static let t0 = Date(timeIntervalSince1970: 1_900_000_000)
    private static func at(_ minutes: Double) -> Date { t0.addingTimeInterval(minutes * 60) }
    private static let channelCount = 500
    private static let showsPerChannel = 210

    /// Eine Datenbank mit `stores` Beständen: der erste ist der eigene (Familie `a`), die übrigen tragen
    /// Zeilen derselben Kennungen und werden bei geschlossenem Schalter nicht gelesen.
    private static func build(stores: Int) throws -> (container: ModelContainer, own: UUID) {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let own = UUID()
        let length = 48.0
        for position in 0..<stores {
            let storeID = position == 0 ? own : UUID()
            let generation = UUID()
            var context = ModelContext(container)
            context.autosaveEnabled = false
            for channel in 0..<channelCount {
                let id = "a\(String(format: "%04d", channel))"
                for show in 0..<showsPerChannel {
                    let from = -length * Double(showsPerChannel / 2) + length * Double(show)
                    context.insert(CachedProgramme(
                        channelTvgID: id, title: "Sendung \(show)", start: at(from), stop: at(from + length),
                        sourceID: storeID, generation: generation
                    ))
                }
                if channel % 25 == 24 {
                    try context.save()
                    context = ModelContext(container)
                    context.autosaveEnabled = false
                }
            }
            try context.save()
            let marker = ModelContext(container)
            marker.insert(CachedSourceMeta(
                sourceID: storeID, lastRefreshedAt: CachedSourceMeta.neverRefreshed, activeProgrammeGeneration: generation
            ))
            try marker.save()
        }
        return (container, own)
    }

    private static func lookups(prefix: String, count: Int) -> [LiveProgrammeLayout.ChannelLookup] {
        (0..<count).compactMap { index in
            let id = "\(prefix)\(String(format: "%04d", index))"
            return LiveProgrammeLayout.channelLookup(tvgID: id, name: "Sender \(id)", shiftSeconds: 0)
        }
    }

    private enum Arm: String, CaseIterable { case single12, single64, grid32 }

    private struct PageResult {
        var hits = 0
        var digest = ""
    }

    private struct Measured {
        var times: [Double] = []
        var result = PageResult()
    }

    /// Eine Seite; liefert die Zahl der Treffer und einen Abdruck des Ergebnisses (stabile FNV-1a-Summe über
    /// Kennung, Titel und Zeiten in fester Reihenfolge) — gleiche Abdrücke auf Basis und PR heißen gleiches Ergebnis.
    private static func page(
        _ arm: Arm, store: ProgrammeStore, own: UUID, lookups: [LiveProgrammeLayout.ChannelLookup]
    ) async throws -> PageResult {
        var text = ""
        var hits = 0
        switch arm {
        case .single12, .single64:
            for lookup in lookups.prefix(arm == .single12 ? 12 : 64) {
                let result = try await store.nowNext(lookup: lookup, sourceID: own, at: t0)
                if result.now != nil || result.next != nil { hits += 1 }
                text += "\(lookup.queryTVGID ?? "")|\(String(describing: result.now))|\(String(describing: result.next))\n"
            }
        case .grid32:
            let picked = Array(lookups.prefix(32))
            let read = try await store.programmes(lookups: picked, sourceID: own, window: at(-60)..<at(120), resolvingAt: t0)
            for lookup in picked.sorted(by: { ($0.queryTVGID ?? "") < ($1.queryTVGID ?? "") }) {
                let rows = read.lanes[lookup] ?? []
                if !rows.isEmpty { hits += 1 }
                let shown = rows.map { "\($0.title)@\($0.start.timeIntervalSince1970)-\($0.stop.timeIntervalSince1970)" }
                text += "\(lookup.queryTVGID ?? "")|\(read.channels[lookup]?.tvgID ?? "-")|\(shown)\n"
            }
        }
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in text.utf8 { hash = (hash ^ UInt64(byte)) &* 0x100000001b3 }
        return PageResult(hits: hits, digest: String(hash, radix: 16))
    }

    private static func milliseconds(_ body: () async throws -> Void) async rethrows -> Double {
        let clock = ContinuousClock()
        let start = clock.now
        try await body()
        let span = start.duration(to: clock.now)
        return Double(span.components.seconds) * 1000 + Double(span.components.attoseconds) / 1e15
    }

    private static func median(_ values: [Double]) -> Double {
        let sorted = values.sorted()
        let mid = sorted.count / 2
        return sorted.count % 2 == 1 ? sorted[mid] : (sorted[mid - 1] + sorted[mid]) / 2
    }

    /// Je Wiederholung ein frischer Store (frischer Kontext); die einmalige Diagnose beim ersten Lesen
    /// läuft vor der Zeitnahme über einen Sender außerhalb der Seite.
    private static func measure(
        _ arm: Arm, lookups: [LiveProgrammeLayout.ChannelLookup], data: (container: ModelContainer, own: UUID),
        reps: Int
    ) async throws -> Measured {
        let burn = try #require(LiveProgrammeLayout.channelLookup(tvgID: "a0499", name: "Burn", shiftSeconds: 0))
        var measured = Measured()
        for round in 0...reps {
            let store = ProgrammeStore.make(modelContainer: data.container)
            _ = try await store.nowNext(lookup: burn, sourceID: data.own, at: t0)
            let elapsed = try await milliseconds {
                measured.result = try await page(arm, store: store, own: data.own, lookups: lookups)
            }
            if round > 0 { measured.times.append(elapsed) }   // Runde 0: Anlauf, ungezählt
        }
        return measured
    }

    @Test(.enabled(if: value("B905_COMPARE") != nil))
    func gateClosedPagesOnOwnStoreAndSixStoreData() async throws {
        let reps = Int(Self.value("B905_COMPARE_REPS") ?? "") ?? 5
        let label = Self.value("B905_COMPARE_LABEL") ?? "?"
        var lines = ["GEGENPROBE \(label) — Zeiten in ms: Median [min–max], \(reps) Wiederholungen, frischer Store je Wiederholung"]
        for (name, stores) in [("D1", 1), ("D6", 6)] {
            let data = try Self.build(stores: stores)
            for arm in Arm.allCases {
                for (lage, prefix) in [("a", "a"), ("b", "b")] {
                    let measured = try await Self.measure(
                        arm, lookups: Self.lookups(prefix: prefix, count: 64), data: data, reps: reps
                    )
                    let times = measured.times
                    lines.append(String(
                        format: "%@ | %@ | %@ | Lage %@ | %.2f [%.2f–%.2f] | Treffer %d | Abdruck %@", label, name, arm.rawValue, lage,
                        Self.median(times), times.min() ?? 0, times.max() ?? 0, measured.result.hits, measured.result.digest
                    ))
                }
            }
        }
        let report = lines.joined(separator: "\n")
        let path = Self.value("B905_COMPARE_OUTPUT") ?? URL.temporaryDirectory.appending(path: "b905-compare.txt").path
        try report.write(toFile: path, atomically: true, encoding: .utf8)
        print("B905-GEGENPROBE Datei: \(path)\n\(report)")
    }
}
