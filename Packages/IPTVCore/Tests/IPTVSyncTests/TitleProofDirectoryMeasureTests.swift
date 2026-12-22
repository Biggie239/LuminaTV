import Testing
import Foundation
import SwiftData
import IPTVModels
@testable import IPTVSync

/// Messung zum Abspiel-Stempel einer M3U-Folge gegen ein Serienverzeichnis von 5.000 Serien auf einem **On-Disk-Store**, 10 Läufe
/// (B-908, PR #974). Gemessen wird der **erfolglose Fall** (die behauptete Kennung weicht von der des Verzeichnisses ab; die Zeile
/// bleibt unvollständig, jeder Fortschrittstakt versucht es erneut): die Lesung des Verzeichnisses **vor** dem Nutzerdaten-Tor
/// (`vorTor`), die Haltezeit des Tors (`imTor`: Rest von `record` nach der Lesung, mit Speichern) und die Gesamtdauer. Dazu die
/// Dauer von `directoryLines` allein.
///
/// **Ausgeschaltet** (`.disabled`), damit die CI nicht länger läuft; zum Messen `.disabled` lokal entfernen und
/// `-only-testing:IPTVSyncTests/TitleProofDirectoryMeasureTests` fahren. Grenze laut Plan für die Haltezeit: Median höchstens 50 ms,
/// Maximum höchstens 150 ms.
@Suite(.serialized, .disabled("Messung, nur von Hand"))
struct TitleProofDirectoryMeasureTests {
    private static let series = 5_000
    private static let runs = 10

    private final class Marks: @unchecked Sendable {
        private let lock = NSLock()
        private var instant: ContinuousClock.Instant?
        func set() { lock.lock(); instant = .now; lock.unlock() }
        func get() -> ContinuousClock.Instant? { lock.lock(); defer { lock.unlock() }; return instant }
    }

    private func ms(_ duration: Duration) -> Double {
        Double(duration.components.seconds) * 1000 + Double(duration.components.attoseconds) / 1e15
    }

    private func summary(_ values: [Double]) -> String {
        String(format: "Median %.1f ms, Maximum %.1f ms", values.sorted()[values.count / 2], values.max() ?? 0)
    }

    private struct Store {
        let container: ModelContainer, url: URL, source: UUID, generation: UUID
    }

    private func makeStore() throws -> Store {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("measure-\(UUID().uuidString).store")
        let container = try ModelContainer(
            for: ModelContainerFactory.fullSchema,
            configurations: ModelConfiguration(schema: ModelContainerFactory.fullSchema, url: url, cloudKitDatabase: .none)
        )
        let source = UUID(), generation = UUID()
        let context = ModelContext(container)
        let row = Source(kind: .m3uURL, displayName: "Test")
        row.id = source
        context.insert(row)
        let meta = CachedSourceMeta(sourceID: source, lastRefreshedAt: Date())
        for kind in ChannelKind.allCases { meta.setActiveChannelGeneration(generation, for: kind) }
        for kind in [ChannelKind.vod, .series] { meta.setTitleKeyVersion(TitleIdentity.ruleVersion, for: kind) }
        meta.seriesDirectoryTitleKeyVersion = TitleIdentity.ruleVersion
        context.insert(meta)
        for index in 0..<Self.series {
            context.insert(CachedSeries(
                sourceID: source, groupTitle: "Gruppe \(index % 20)", seriesKey: "serie \(index)", displayTitle: "Serie \(index)",
                importOrder: index, generation: generation, titleKey: index == 0 ? "t:anderes" : "t:\(index)"
            ))
        }
        context.insert(CachedChannel(
            streamID: "e0", name: "Folge", groupTitle: "Gruppe 0", kind: .series, sourceID: source, seriesKey: "serie 0",
            seasonNumber: 2, episodeNumber: 3, generation: generation, titleKey: ""
        ))
        try context.save()
        return Store(container: container, url: url, source: source, generation: generation)
    }

    @Test func abspielStempelGegen5000Serien() async throws {
        let store = try makeStore()
        defer { for suffix in ["", "-shm", "-wal"] { try? FileManager.default.removeItem(atPath: store.url.path + suffix) } }
        let (container, source, generation) = (store.container, store.source, store.generation)
        let key = "t:603"
        let claim = TitleGroupingReleaseGate.$testOverride.withValue(true) {
            ProgressTitleClaim(item: PlayableItem(
                streamID: "e0", title: "Testserie — Folge", kind: .series, sourceID: source, seriesTitle: "Testserie",
                episodeNumbering: EpisodeNumbering(season: 2, episode: 3), titleKey: key
            ))
        }
        let repository = WatchProgressRepository.make(modelContainer: container)
        var before: [Double] = [], hold: [Double] = [], total: [Double] = [], lines: [Double] = []
        for run in 0..<Self.runs {
            let marks = Marks()
            let clock = ContinuousClock()
            let start = clock.now
            try await WatchProgressRepository.TitleStampProbe.$current.withValue(.init(afterDirectoryPrepared: { marks.set() })) {
                try await TitleGroupingReleaseGate.$testOverride.withValue(true) {
                    try await repository.record(
                        streamID: "e0", sourceID: source, kind: .series, position: Double(100 + run), duration: 6000, title: claim
                    )
                }
            }
            let end = clock.now
            let mark = try #require(marks.get())
            before.append(ms(mark - start)); hold.append(ms(end - mark)); total.append(ms(end - start))
            let reader = ModelContext(container)
            let readStart = clock.now
            _ = try TitleProof.directoryLines(
                scope: SeriesFetch.Scope(sourceID: source, activeGeneration: generation),
                seriesKey: "serie 0", group: "Gruppe 0", in: reader
            )
            lines.append(ms(clock.now - readStart))
        }
        let check = ModelContext(container)
        let stamped = try check.fetch(FetchDescriptor<WatchProgress>()).first?.titleKey
        let report = """
        MESSUNG erfolgloser Abspiel-Stempel, \(Self.series) Serien, On-Disk, \(Self.runs) Läufe (Titelkennung der Zeile: \(stamped ?? "leer"))
        vor dem Tor (Verzeichnis lesen): \(summary(before))
        Haltezeit des Nutzerdaten-Tors:  \(summary(hold))
        record gesamt:                   \(summary(total))
        directoryLines allein:           \(summary(lines))
        """
        print(report)
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("b908-974-messung.txt")
        try report.write(to: file, atomically: true, encoding: .utf8)
        #expect(stamped == nil, "erfolgloser Fall: nichts gestempelt")
    }
}
