import Foundation
import SwiftData
import IPTVModels

extension TrendingResolution {
    /// **Der Nachweis der Trend-Treffer unter greifender Sperre** (B-876 PR 7b, Schicht B).
    ///
    /// Der Abgleich-Speicher (Memo, Datei) bleibt **sperrfrei** — das Entsperren löst keinen neuen
    /// Katalog-Scan aus. Dafür muss jede Anzeige und jeder Tipp die gemerkten Fassungen **neu**
    /// nachweisen: Eine Fassung bleibt nur, wenn ihre Zeile in der **heutigen** Generation existiert und
    /// unter dem Sperrstand erlaubt ist — Zeilen und Urteil aus derselben Klammer (je Quelle und Art
    /// eine; die Treffer aller Einträge werden gebündelt).
    ///
    /// Ohne greifende Sperre kommt die Eingabe unverändert zurück (keine Abfrage). Bleibt keine
    /// Fassung übrig, wird der Treffer `.miss`. Ein Lesefehler wirft; der Aufrufer zeigt dann nichts.
    public static func proven(
        _ resolutions: [TrendingResolution], in context: ModelContext, sourceID: UUID,
        locks: ContentLockSnapshot
    ) throws -> [TrendingResolution] {
        guard locks.isEnforcing else { return resolutions }
        if case .lockEverything = locks { return resolutions.map { _ in .miss } }
        let needs = Needs(resolutions)
        let movies = try allowedRows(in: context, ids: needs.movieIDs, sourceID: sourceID, kind: .vod, locks: locks)
        let series = try allowedRows(in: context, ids: needs.seriesIDs, sourceID: sourceID, kind: .series, locks: locks)
        let directory = needs.m3uKeys.isEmpty ? [:] : try CachedSeriesLookup.snapshots(
            in: context, sourceID: sourceID, keys: needs.m3uKeys, locks: locks
        )
        return resolutions.map { resolution in
            switch resolution {
            case .movie(let snapshots):
                return Self.kept(snapshots.filter { movies.contains(RowKey($0)) }, as: TrendingResolution.movie)
            case .xtreamSeries(let snapshots):
                return Self.kept(snapshots.filter { series.contains(RowKey($0)) }, as: TrendingResolution.xtreamSeries)
            case .m3uSeries(let snapshots):
                return Self.kept(
                    snapshots.filter {
                        directory[CachedSeriesLookup.Key(seriesKey: $0.seriesKey, groupTitle: $0.groupTitle)] != nil
                    }, as: TrendingResolution.m3uSeries
                )
            case .miss: return .miss
            }
        }
    }

    /// Dieselbe Prüfung für eine einzelne Auflösung (Tipp auf eine Trend-Karte).
    public func proven(in context: ModelContext, sourceID: UUID, locks: ContentLockSnapshot) throws -> TrendingResolution {
        try Self.proven([self], in: context, sourceID: sourceID, locks: locks)[0]
    }

    /// Was die Auflösungen an Zeilen brauchen, je Art gebündelt.
    private struct Needs {
        var movieIDs: [String] = []
        var seriesIDs: [String] = []
        var m3uKeys: [CachedSeriesLookup.Key] = []

        init(_ resolutions: [TrendingResolution]) {
            for resolution in resolutions {
                switch resolution {
                case .movie(let snapshots): movieIDs += snapshots.map(\.streamID)
                case .xtreamSeries(let snapshots): seriesIDs += snapshots.map(\.streamID)
                case .m3uSeries(let snapshots):
                    m3uKeys += snapshots.map {
                        CachedSeriesLookup.Key(seriesKey: $0.seriesKey, groupTitle: $0.groupTitle)
                    }
                case .miss: break
                }
            }
        }
    }

    private struct RowKey: Hashable {
        let streamID: String
        let groupTitle: String?

        init(_ snapshot: CachedChannelSnapshot) {
            streamID = snapshot.streamID
            groupTitle = Self.folded(snapshot.groupTitle)
        }

        init(_ row: CachedChannel) {
            streamID = row.streamID
            groupTitle = Self.folded(row.groupTitle)
        }

        /// Ein leerer Titel ist derselbe Eimer wie `nil`.
        private static func folded(_ title: String?) -> String? {
            title.flatMap { $0.isEmpty ? nil : $0 }
        }
    }

    private static func allowedRows(
        in context: ModelContext, ids: [String], sourceID: UUID, kind: ChannelKind, locks: ContentLockSnapshot
    ) throws -> Set<RowKey> {
        guard !ids.isEmpty else { return [] }
        return Set(try CachedChannelLookup.channels(
            in: context, streamIDs: ids, sourceID: sourceID, kind: kind, locks: locks
        ).map(RowKey.init))
    }

    private static func kept<Element>(
        _ elements: [Element], as make: ([Element]) -> TrendingResolution
    ) -> TrendingResolution {
        elements.isEmpty ? .miss : make(elements)
    }
}
