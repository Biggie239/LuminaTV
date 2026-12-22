import Foundation
import Testing
@testable import IPTVModels

/// **Nachmessung der Spike-Zahlen** (B-908, Plan Abschnitt 10) — läuft nur, wenn eine
/// Umgebungsvariable auf eine lokale Auszugsdatei zeigt; die Datei wird nie eingecheckt.
///
/// - `B908_CATALOG_FIXTURE`: JSON-Datei mit dem Array aus Xtream `get_vod_streams`
///   (benutzt werden `name`, `tmdb`, `category_id`).
/// - `B908_SERIES_FIXTURE` (optional): dasselbe für `get_series`.
/// - `B908_OUTPUT_DIR` (optional): Zielordner der Sichtprobe; sonst das temporäre Verzeichnis.
///
/// Das Testskript ruft `xcodebuild` auf, das nur Variablen mit Präfix `TEST_RUNNER_` an den
/// Testprozess weitergibt: `TEST_RUNNER_B908_CATALOG_FIXTURE=/Pfad/vod.json TEST_ONLY=…`.
/// Ausgabe: Kennzahlen (auch als Kopf der Sichtprobe-Datei, weil ein grüner Lauf sein Protokoll verwirft) und eine Sichtprobe-Datei (100 zufällige Gruppen mit
/// festem Startwert, dazu die 50 größten). Der Pfad steht im Protokoll.
@Suite struct TitleGroupingMeasurementTests {
    private static let environment = ProcessInfo.processInfo.environment

    private static func path(for key: String) -> String? {
        for candidate in [key, "TEST_RUNNER_\(key)"] {
            if let value = environment[candidate], !value.isEmpty { return value }
        }
        return nil
    }

    @Test(.enabled(if: path(for: "B908_CATALOG_FIXTURE") != nil))
    func messungFilme() throws {
        let path = try #require(Self.path(for: "B908_CATALOG_FIXTURE"))
        try measure(label: "Filme", path: path, kind: .vod)
    }

    @Test(.enabled(if: path(for: "B908_SERIES_FIXTURE") != nil))
    func messungSerien() throws {
        let path = try #require(Self.path(for: "B908_SERIES_FIXTURE"))
        try measure(label: "Serien", path: path, kind: .series)
    }

    private func load(_ path: String) throws -> [MeasurementRow] {
        try JSONDecoder().decode([MeasurementRow].self, from: Data(contentsOf: URL(fileURLWithPath: path)))
    }

    private func measure(label: String, path: String, kind: ChannelKind) throws {
        let rows = try load(path)
        let entries = rows.map { TitleGroupingEntry(name: $0.name, number: $0.number, kind: kind, sourceKind: .xtream) }

        let clock = ContinuousClock()
        var identities: [String] = []
        let duration = clock.measure { identities = TitleGrouping.assign(entries) }
        #expect(identities.count == rows.count)

        var members: [String: [Int]] = [:]
        for (index, identity) in identities.enumerated() where !identity.isEmpty { members[identity, default: []].append(index) }
        let multi = members.filter { $0.value.count > 1 }
        let saved = multi.values.reduce(0) { $0 + $1.count - 1 }
        let outlierEntries = identities.filter { $0.hasPrefix("t:") && $0.dropFirst(2).contains(":") }
        let outlierGroups = members.keys.filter { $0.hasPrefix("t:") && $0.dropFirst(2).contains(":") }
        let nameGroups = members.filter { $0.key.hasPrefix("n:") }
        let numbered = entries.filter { $0.effectiveNumber != nil }.count

        // Spike-Messung: Titel+Jahr-Gruppen über alle Einträge mit Jahr, und darin Widersprüche.
        var byNameKey: [String: [Int]] = [:]
        var numbersByNameKey: [String: Set<Int>] = [:]
        for (index, entry) in entries.enumerated() {
            guard let key = TitleIdentity.nameKey(for: entry.name) else { continue }
            byNameKey[key, default: []].append(index)
            if let number = entry.effectiveNumber { numbersByNameKey[key, default: []].insert(number) }
        }
        let nameKeyGroups = byNameKey.filter { $0.value.count > 1 }
        let conflicting = nameKeyGroups.keys.filter { (numbersByNameKey[$0]?.count ?? 0) > 1 }

        // K1-Ausfalltest: Für jede Nummer mit Ausreißern den heutigen Kern (`t:N`) entfernen und
        // die übrigen Einträge dieser Nummer neu zuordnen. Wird ein früherer Ausreißer dann
        // `t:N`, bezeichnet dieselbe Kennung danach ein anderes Werk (Kernwechsel). Obergrenze:
        // In Wirklichkeit fällt ein Kern selten vollständig weg; eine Neuimport-Rate ist hier
        // nicht beobachtet.
        var indicesByNumber: [Int: [Int]] = [:]
        for (index, entry) in entries.enumerated() {
            if let number = entry.effectiveNumber { indicesByNumber[number, default: []].append(index) }
        }
        let conflictNumbers = Set(outlierEntries.compactMap { Int($0.dropFirst(2).split(separator: ":").first ?? "") })
        var coreSwitches = 0
        for number in conflictNumbers {
            let core = TitleIdentity.number(number)
            let survivors = (indicesByNumber[number] ?? []).filter { identities[$0] != core }
            let reassigned = TitleGrouping.assign(survivors.map { entries[$0] })
            if reassigned.contains(core) { coreSwitches += 1 }
        }

        let summary = """
        B908-Messung \(label) (\(path))
          Einträge:                              \(rows.count)
          mit gültiger Nummer:                   \(numbered)
          Kennungsgruppen mit mehr als 1:        \(multi.count)
          eingesparte Zeilen:                    \(saved)
          Ausreißer (t:N:Jahr), Einträge/Gruppen: \(outlierEntries.count) / \(outlierGroups.count)
          n:-Kennungen (Gruppen/Einträge):       \(nameGroups.count) / \(nameGroups.values.reduce(0) { $0 + $1.count })
          Titel+Jahr-Gruppen > 1 (Spike-Art):    \(nameKeyGroups.count)
          davon mit widersprüchlichen Nummern:   \(conflicting.count)
          Nummern mit Ausreißern / Kernwechsel bei Kernausfall (K1, Obergrenze): \(conflictNumbers.count) / \(coreSwitches)
          Rechenzeit assign:                     \(duration)
        """
        print(summary)

        try writeSample(label: label, summary: summary, rows: rows, multi: multi)
    }

    /// 100 zufällige Gruppen (fester Startwert) und die 50 größten, mit allen Namen.
    private func writeSample(label: String, summary: String, rows: [MeasurementRow], multi: [String: [Int]]) throws {
        var generator = SeededGenerator(seed: 908)
        let keys = multi.keys.sorted()
        let random = Array(keys.shuffled(using: &generator).prefix(100))
        let largest = multi.sorted { ($0.value.count, $1.key) > ($1.value.count, $0.key) }.prefix(50).map(\.key)

        func block(_ key: String) -> String {
            let lines = (multi[key] ?? []).map { index in
                let number = rows[index].number.map(String.init) ?? "-"
                return "    \(rows[index].name)  [Nummer: \(number), Kategorie: \(rows[index].categoryID ?? "-")]"
            }
            return "\(key)  (\(lines.count) Einträge)\n" + lines.joined(separator: "\n")
        }
        let text = summary + "\n\n== 100 zufällige Gruppen (Startwert 908) ==\n\n"
            + random.map(block).joined(separator: "\n\n")
            + "\n\n== 50 größte Gruppen ==\n\n"
            + largest.map(block).joined(separator: "\n\n") + "\n"

        let directory = Self.path(for: "B908_OUTPUT_DIR").map { URL(fileURLWithPath: $0) } ?? FileManager.default.temporaryDirectory
        let file = directory.appendingPathComponent("b908-sichtprobe-\(label).txt")
        try text.write(to: file, atomically: true, encoding: .utf8)
        print("B908-Sichtprobe \(label): \(file.path)")
    }
}

/// Fester Startwert, damit die Sichtprobe wiederholbar ist (SplitMix64).
private struct SeededGenerator: RandomNumberGenerator {
    private var state: UInt64

    init(seed: UInt64) { state = seed }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var value = state
        value = (value ^ (value >> 30)) &* 0xBF58_476D_1CE4_E5B9
        value = (value ^ (value >> 27)) &* 0x94D0_49BB_1331_11EB
        return value ^ (value >> 31)
    }
}

/// Eine Zeile des Auszugs, gelesen mit **derselben** Dekodierregel wie der Import
/// (`TMDBNumberField`): Boolean, große Ganzzahl und Nachkomma verhalten sich
/// hier genau wie im Xtream-Dekodierer.
private struct MeasurementRow: Decodable {
    let name: String
    let number: Int?
    let categoryID: String?

    private enum CodingKeys: String, CodingKey {
        case name, tmdb, categoryID = "category_id"
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        name = (try? container.decodeIfPresent(String.self, forKey: .name)) ?? ""
        number = (try? container.decodeIfPresent(TMDBNumberField.self, forKey: .tmdb))?.value
        if let text = try? container.decodeIfPresent(String.self, forKey: .categoryID) {
            categoryID = text
        } else if let value = try? container.decodeIfPresent(Int.self, forKey: .categoryID) {
            categoryID = String(value)
        } else {
            categoryID = nil
        }
    }
}
