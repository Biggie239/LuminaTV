import Foundation
import SwiftData
import IPTVMetadata
import IPTVModels
import IPTVSync
@testable import IPTVPlayer_iOS

/// Baustoff der Abgleich-Tests (B-826): eine Quelle mit dauerhaftem Katalogstand, Dateischlüssel,
/// ein Scan mit Zähler und Haltepunkt.
extension TrendingRailHostedFixture {
    typealias Matches = TrendingRailStore.Matches

    /// Hält den Katalog-Scan an, bis der Test ihn freigibt.
    final class ScanGate: @unchecked Sendable {
        let entered: AsyncStream<Void>
        private let enteredSignal: AsyncStream<Void>.Continuation
        private let release: AsyncStream<Void>
        private let releaseSignal: AsyncStream<Void>.Continuation

        init() {
            (entered, enteredSignal) = AsyncStream.makeStream()
            (release, releaseSignal) = AsyncStream.makeStream()
        }

        func hold() async {
            enteredSignal.yield(())
            for await _ in release { break }
        }

        func waitUntilHeld() async { for await _ in entered { break } }
        func open() { releaseSignal.yield(()) }
    }

    struct Katalog {
        let sourceID: UUID
        let vod: UUID
        let series: UUID
    }

    static let film = CachedChannelSnapshot(copying: CachedChannel(
        streamID: "v1", name: "Alt (2025)", kind: .vod
    ))

    static var treffer: Matches { Matches(movies: [1: .movie([film])]) }

    /// Eine Quelle mit dauerhaftem Katalogstand: `Source`-Zeile, Generationen, Ableitungsstempel (nur
    /// bei `nachpflegeFertig`) und ein Film, auf den die Liste zeigt.
    static func seed(
        _ container: ModelContainer, nachpflegeFertig: Bool = true
    ) throws -> Katalog {
        let katalog = Katalog(sourceID: UUID(), vod: UUID(), series: UUID())
        let context = container.mainContext
        let source = Source(kind: .xtream, displayName: "Test")
        source.id = katalog.sourceID
        context.insert(source)
        let meta = CachedSourceMeta(sourceID: katalog.sourceID, lastRefreshedAt: .now)
        meta.setActiveChannelGeneration(katalog.vod, for: .vod)
        meta.setActiveChannelGeneration(katalog.series, for: .series)
        context.insert(meta)
        if nachpflegeFertig {
            context.insert(CachedSeriesDerivation(sourceID: katalog.sourceID, version: 99))
        }
        context.insert(CachedChannel(
            streamID: "v1", name: "Alt (2025)", kind: .vod, sourceID: katalog.sourceID,
            generation: katalog.vod
        ))
        try context.save()
        return katalog
    }

    static func key(_ katalog: Katalog, liste: TrendingWeekSnapshot, vod: UUID? = nil) -> TrendingMatchKey {
        TrendingMatchKey(
            sourceID: katalog.sourceID, vodGeneration: vod ?? katalog.vod,
            seriesGeneration: katalog.series, seriesDerivationVersion: 99,
            listFetchedAt: liste.fetchedAt
        )
    }

    static func writeFile(_ aufbau: Aufbau, key: TrendingMatchKey) async throws {
        let record = TrendingMatchRecord(
            movies: [.init(tmdbID: 1, streamIDs: ["v1"])], series: []
        )
        try await aufbau.matchStore.write(
            record: record, key: key, ticket: await aufbau.matchStore.currentTicket()
        )
    }

    /// Ein Store mit gezähltem Katalog-Scan, der `ergebnis` liefert (oder wirft).
    static func zaehlenderScan(
        _ zaehler: Zaehler, ergebnis: Matches, gate: ScanGate? = nil, wirft: Flag? = nil
    ) -> Seams {
        var seams = Seams()
        seams.resolveCatalog = { _, _, _ in
            zaehler.erhoehen()
            await gate?.hold()
            if wirft?.value == true { throw CancellationError() }
            return ergebnis
        }
        return seams
    }
}
