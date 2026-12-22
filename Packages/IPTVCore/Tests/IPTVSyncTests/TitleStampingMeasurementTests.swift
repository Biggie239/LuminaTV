#if DEBUG
import Testing
import Foundation
import SwiftData
@testable import IPTVModels
@testable import IPTVSync

/// B-908 P7-3b (Plan §31.7, Paket-Messung): Ein dateigestützter Store mit 2.000 Altfortschritten und 500 Altfavoriten (normal
/// angelegt, also ungestempelt), davon 30 % nicht belegbar. **Berichtet, ohne Zeitgrenze im Test** (Grenzwert laut Plan: Haltezeit
/// des Tors je Stapel höchstens 50 ms im Median und 150 ms im Maximum; sonst Stapelgröße senken). Harte Aussagen sind nur die
/// Zähler: die Welt stimmt, und ein zweiter Lauf stempelt nichts mehr. Läuft nur mit `TEST_RUNNER_TITLE_STAMP_MEASURE=1`.
extension WatchProgressTitleStamp {
    @Suite("Nachstempeln: Messung (B-908 P7-3b)", .enabled(if: ProcessInfo.processInfo.environment["TITLE_STAMP_MEASURE"] != nil))
    struct NachstempelnMessung: NachstempelBed {
        private static let seriesWithList = 35, episodesPerSeries = 20, films = 1_000, filmFavorites = 250, seriesFavorites = 250

        /// Je Art 70 % belegbar: Filme und Serien sind im Katalog, Folgen stehen in der Liste ihrer Serie.
        private func buildWorld(_ store: FileBackedStore) throws -> TitleWorld {
            let world = try TitleWorld(kind: .xtream, store: store.container)
            let context = ModelContext(store.container)
            for number in 1...Self.films where number <= 700 || number > 1_000 {
                context.insert(CachedChannel(
                    streamID: "f\(number)", name: "Film", groupTitle: "Frei", kind: .vod, sourceID: world.source,
                    generation: world.generation, titleKey: "t:f\(number)"
                ))
            }
            for number in 1...175 {
                context.insert(CachedChannel(
                    streamID: "P\(number)", name: "Serie", groupTitle: "Frei", kind: .series, sourceID: world.source,
                    generation: world.generation, titleKey: "t:P\(number)"
                ))
            }
            var progress = 0
            for series in 1...Self.seriesWithList {
                let items = (1...Self.episodesPerSeries).map { number in
                    #"{"id":\#(series * 1_000 + number),"episodeNum":\#(number)}"#
                }.joined(separator: ",")
                context.insert(CachedSeriesEpisodeList(
                    sourceID: world.source, seriesID: "P\(series)", payload: Data(WatchProgressTitleStamp.list(items).utf8),
                    fetchedAt: Date(timeIntervalSince1970: Double(series))
                ))
                for number in 1...Self.episodesPerSeries {
                    context.insert(Self.row(world, "\(series * 1_000 + number)", .series, &progress))
                }
            }
            for number in 1...300 { context.insert(Self.row(world, "\(900_000 + number)", .series, &progress)) }
            for number in 1...Self.films { context.insert(Self.row(world, "f\(number)", .vod, &progress)) }
            for number in 1...Self.filmFavorites {
                context.insert(FavoriteChannel(channelStreamID: "f\(number * 4)", sourceID: world.source, kind: .vod))
            }
            for number in 1...Self.seriesFavorites {
                context.insert(FavoriteChannel(channelStreamID: "P\(number)", sourceID: world.source, kind: .series))
            }
            try context.save()
            return world
        }

        private static func row(_ world: TitleWorld, _ id: String, _ kind: ChannelKind, _ order: inout Int) -> WatchProgress {
            order += 1
            let row = WatchProgress(
                streamID: id, sourceID: world.source, kind: kind, positionSeconds: 100, durationSeconds: 6_000, finished: false
            )
            row.updatedAt = Date(timeIntervalSince1970: 1_000_000 + Double(order))
            return row
        }

        private func milliseconds(_ duration: Duration) -> Double {
            Double(duration.components.seconds) * 1_000 + Double(duration.components.attoseconds) / 1e15
        }

        private func median(_ values: [Double]) -> Double { values.sorted()[values.count / 2] }

        @Test(arguments: [30])
        func messungMitZweitausendFortschrittenUndFuenfhundertFavoriten(batchSize: Int) async throws {
            let store = try FileBackedStore()
            let world = try buildWorld(store)
            let held = NachstempelLog<Double>()
            let events = NachstempelLog<TitleStamping.Seam>()
            let clock = ContinuousClock()
            var report = TitleStamping.Report()
            let total = try await clock.measure {
                report = try await stamp(world) { probe, _ in
                    probe.limits = TitleStamping.Limits(batchSize: batchSize)
                    probe.gateHeld = { held.add(self.milliseconds($0)) }
                    probe.fetched = { events.add($0) }
                    probe.batchStarted = { events.add(.batchStarted) }
                }
            }
            let seen = events.values
            let batches = Array(seen.split(separator: .batchStarted, omittingEmptySubsequences: false).dropFirst())
            let queries = batches.map { Double($0.filter { $0 == .rows || $0 == .list || $0 == .source }.count) }
            let decodes = batches.map { Double($0.filter { $0 == .list }.count) }
            let line = ("MESSUNG Stapelgröße \(batchSize): gesamt \(milliseconds(total)) ms, Stapel \(held.values.count), "
                + "Tor-Haltezeit Median \(median(held.values)) ms, Maximum \(held.values.max() ?? 0) ms, "
                + "Abfragen je Stapel Median \(median(queries)), Maximum \(queries.max() ?? 0), "
                + "Listen-Dekodierungen im Tor insgesamt \(decodes.reduce(0, +)), Maximum je Stapel \(decodes.max() ?? 0), "
                + "Index-Bauten \(seen.filter { $0 == .index }.count), gelesene Kennungen \(report.scanned), "
                + "gestempelt Fortschritte \(report.progressStamped), Favoriten \(report.favoritesStamped)")
            print(line)
            Issue.record(Comment(rawValue: line), severity: .warning)
            #expect(report.progressStamped == 1_400, "700 Filme und 700 Folgen belegbar")
            #expect(report.favoritesStamped == 350, "175 Filme und 175 Serien belegbar")
            #expect(report.ended == nil)
            let again = try await stamp(world)
            #expect(again.progressStamped + again.favoritesStamped == 0, "idempotent")
        }
    }
}
#endif
