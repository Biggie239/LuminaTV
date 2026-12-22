import Testing
import Foundation
import SwiftData
import IPTVModels
@testable import IPTVSync

/// **Gesamtimport gegen die Merge-Basis** (B-905 PR 3b, Plan §21.12): 300.000 Sendungen, gruppiert und
/// durchmischt, über den Array-Weg des Repositorys (`replaceProgrammes(sourceID:_:)`, optional zusätzlich
/// über den Streaming-Weg mit einer XMLTV-Datei).
///
/// **Nutzt ausschließlich APIs von `release/2.0`** und die Fixture `ImportCostFixture` — die beiden Dateien
/// laufen unverändert auf der Merge-Basis (in einem eigenen, temporären Arbeitsbaum) und auf dem 3b-Kopf,
/// abwechselnd Basis, 3b, Basis, 3b, Basis, 3b. Je Aufruf ein Lauf je Form; die Zeit umfasst genau den
/// Aufruf von `replaceProgrammes` (Container, Quelle, Sendungsliste und Zählung außerhalb).
///
/// Läuft nur mit Umgebungsschalter, sonst übersprungen — kein Dauerwerkzeug:
/// `TEST_RUNNER_B905_IMPORT=1 TEST_RUNNER_B905_IMPORT_LABEL=BASE|3B TEST_RUNNER_B905_IMPORT_OUTPUT=<Datei>`
/// (optional `TEST_RUNNER_B905_IMPORT_STREAM=1` für den Streaming-Weg)
/// `TEST_ONLY="IPTVSyncTests/ProgrammeImportCostComparisonTests"`
@Suite struct ProgrammeImportCostComparisonTests {
    private static let environment = ProcessInfo.processInfo.environment

    private static func value(_ key: String) -> String? {
        for candidate in [key, "TEST_RUNNER_\(key)"] {
            if let value = environment[candidate], !value.isEmpty { return value }
        }
        return nil
    }

    /// Ein frischer In-Memory-Container mit einer Quelle als Besitzer des Programmführers.
    private struct Prepared {
        let container: ModelContainer
        let repository: ChannelCacheRepository
        let sourceID: UUID
    }

    private static func prepare() throws -> Prepared {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let sourceID = UUID()
        let context = ModelContext(container)
        let source = Source(kind: .m3uURL, displayName: "Importmessung")
        source.id = sourceID
        context.insert(source)
        try context.save()
        return Prepared(container: container, repository: ChannelCacheRepository.make(modelContainer: container), sourceID: sourceID)
    }

    private static func milliseconds(_ body: () async throws -> Void) async rethrows -> Double {
        let clock = ContinuousClock()
        let start = clock.now
        try await body()
        let span = start.duration(to: clock.now)
        return Double(span.components.seconds) * 1000 + Double(span.components.attoseconds) / 1e15
    }

    private static func xmltv(_ programmes: [CachedProgrammeDTO]) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyyMMddHHmmss ZZZ"
        var text = "<?xml version=\"1.0\" encoding=\"UTF-8\"?><tv>"
        for channel in 0..<ImportCostFixture.channels {
            text += "<channel id=\"\(ImportCostFixture.identifier(channel))\"><display-name>Sender \(channel)</display-name></channel>"
        }
        for dto in programmes {
            text += "<programme channel=\"\(dto.channelTvgID)\" start=\"\(formatter.string(from: dto.start))\" "
                + "stop=\"\(formatter.string(from: dto.stop))\"><title>\(dto.title)</title><desc>\(dto.desc ?? "")</desc></programme>"
        }
        return text + "</tv>"
    }

    @Test(.enabled(if: value("B905_IMPORT") != nil))
    func importThreeHundredThousandProgrammes() async throws {
        let label = Self.value("B905_IMPORT_LABEL") ?? "?"
        var lines: [String] = []
        for (shape, shuffled) in [("gruppiert", false), ("durchmischt", true)] {
            let programmes = ImportCostFixture.programmes(shuffled: shuffled)
            let array = try Self.prepare()
            let arrayMs = try await Self.milliseconds {
                try await array.repository.replaceProgrammes(sourceID: array.sourceID, programmes)
            }
            let arrayRows = try ModelContext(array.container).fetchCount(FetchDescriptor<CachedProgramme>())
            lines.append(String(
                format: "IMPORT %@ | Array | %@ | %.0f ms | %d Zeilen | %.4f ms je Sendung", label, shape, arrayMs, arrayRows,
                arrayMs / Double(programmes.count)
            ))
            #expect(arrayRows == programmes.count)

            guard Self.value("B905_IMPORT_STREAM") != nil else { continue }
            let file = URL.temporaryDirectory.appending(path: "b905-import-\(UUID().uuidString).xml")
            try Data(Self.xmltv(programmes).utf8).write(to: file)
            defer { try? FileManager.default.removeItem(at: file) }
            let stream = try Self.prepare()
            let streamMs = try await Self.milliseconds {
                _ = try await stream.repository.replaceProgrammes(sourceID: stream.sourceID, streamingFrom: file)
            }
            let streamRows = try ModelContext(stream.container).fetchCount(FetchDescriptor<CachedProgramme>())
            lines.append(String(
                format: "IMPORT %@ | Streaming | %@ | %.0f ms | %d Zeilen | %.4f ms je Sendung", label, shape, streamMs, streamRows,
                streamMs / Double(programmes.count)
            ))
        }
        let report = lines.joined(separator: "\n")
        let path = Self.value("B905_IMPORT_OUTPUT") ?? URL.temporaryDirectory.appending(path: "b905-import.txt").path
        try report.write(toFile: path, atomically: true, encoding: .utf8)
        print("B905-IMPORT Datei: \(path)\n\(report)")
    }
}
