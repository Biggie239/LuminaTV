import Testing
import Foundation
import IPTVModels
@testable import IPTVSync

/// Synchroner, threadsicherer Sammler für `onBatch`-Zwischenstände (B-414) — der Callback feuert
/// synchron aus dem Aktor-Aufrufstack heraus (kein `await`), ein `NSLock` genügt daher, analog zum
/// `EventCollector` in `SourceImporterProgressTests`.
private final class BatchCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var counts: [Int] = []

    func record(_ count: Int) {
        lock.lock()
        defer { lock.unlock() }
        counts.append(count)
    }

    func snapshot() -> [Int] {
        lock.lock()
        defer { lock.unlock() }
        return counts
    }
}

/// B-414: `onBatch`-Fortschritt der Cache-Schreibpfade — eigene Suite (statt Anhang an
/// `ChannelCacheRepositoryTests`), analog zur bestehenden Aufteilung nach Konzern
/// (`SourceImporterM3UTests`/`SourceImporterXtreamTests`/`SourceImporterEPGTests`/
/// `SourceImporterProgressTests`).
@Suite struct ChannelCacheRepositoryProgressTests {
    /// `onBatch` muss NUR an Batch-Grenzen feuern (kumulierter Count), NICHT für den finalen,
    /// nicht-vollen Rest-Batch — 7 Kanäle bei `batchSize: 2` ergeben Grenzen bei 2/4/6, der Rest
    /// (7.) löst keinen weiteren Aufruf aus (analog zur EPG-Streaming-Variante unten).
    @Test func replaceChannelsCallsOnBatchAtBatchBoundariesOnly() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repo = ChannelCacheRepository.make(modelContainer: container)
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)
        let collector = BatchCollector()

        let dtos = (0..<7).map { CachedChannelDTO(streamID: "\($0)", name: "Kanal \($0)", kind: .live) }
        try await repo.replaceChannels(sourceID: sourceID, dtos, batchSize: 2) { collector.record($0) }

        #expect(collector.snapshot() == [2, 4, 6])
        #expect(try await repo.channelCount(sourceID: sourceID) == 7)
    }

    /// Kind-getrennte Überladung — dasselbe Muster wie oben, für den Xtream-VOD-/Serien-Pfad.
    @Test func replaceChannelsKindScopedCallsOnBatchAtBatchBoundariesOnly() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repo = ChannelCacheRepository.make(modelContainer: container)
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)
        let collector = BatchCollector()

        let dtos = (0..<5).map { CachedChannelDTO(streamID: "v\($0)", name: "Film \($0)", kind: .vod) }
        try await repo.replaceChannels(sourceID: sourceID, kind: .vod, dtos, batchSize: 2) { collector.record($0) }

        #expect(collector.snapshot() == [2, 4])
    }

    /// EPG-Streaming-Pfad: `onBatch` liefert den kumulierten Sendungs-Count nach jedem
    /// erfolgreichen Zwischen-`save()` — Grundlage für den tickenden Fortschrittszähler im
    /// Import-Overlay (B-414). 5 Sendungen bei `batchSize: 2` → Grenzen bei 2/4, der finale
    /// Rest-Batch (5.) löst keinen weiteren Aufruf aus, der Rückgabewert zählt trotzdem alle 5.
    @Test func replaceProgrammesStreamingCallsOnBatchWithCumulativeCounts() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repo = ChannelCacheRepository.make(modelContainer: container)
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)
        let collector = BatchCollector()

        let programmeEntries = (0..<5).map { offset -> String in
            let day = String(format: "%02d", offset + 1)
            return """
              <programme start="202607\(day)120000 +0200" stop="202607\(day)130000 +0200" channel="ch\(offset)">
                <title>Sendung \(offset)</title>
              </programme>
            """
        }.joined(separator: "\n")
        let xml = """
        <tv>
        \(programmeEntries)
        </tv>
        """
        let fileName = "epg-batch-\(UUID().uuidString).xml"
        let fileURL = FileManager.default.temporaryDirectory.appendingPathComponent(fileName)
        try Data(xml.utf8).write(to: fileURL)
        defer { try? FileManager.default.removeItem(at: fileURL) }

        let count = try await repo.replaceProgrammes(
            sourceID: sourceID, streamingFrom: fileURL, batchSize: 2
        ) { collector.record($0) }

        #expect(count == 5)
        #expect(collector.snapshot() == [2, 4])
        #expect(try await repo.programmes(sourceID: sourceID).count == 5)
    }
}
