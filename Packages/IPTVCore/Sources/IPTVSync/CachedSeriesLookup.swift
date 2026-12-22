import Foundation
import SwiftData
import IPTVModels

/// **Serien-Verzeichniszeilen mit Sperr-Urteil** (B-876 PR 7b, Schicht B): der Nachschlag der
/// Startseite für M3U-Serien (Favoriten, Trend-Abgleich) auf dem Kontext des Aufrufers.
///
/// Zeilen und Urteil stammen aus **derselben** Konsistenz-Klammer und derselben Generation (Muster
/// `CachedChannelLookup.channels(…, locks:)`): Eine Serie aus einer gesperrten (oder neu als
/// Erwachsenen-Kategorie erkannten) Kategorie kommt nie zurück, und es verlässt keine Ausschlussmenge
/// das Paket. `locks` hat bewusst keinen Vorgabewert.
public enum CachedSeriesLookup {
    /// Identität einer Verzeichnis-Serie innerhalb einer Quelle. Ein leerer Gruppentitel ist derselbe
    /// Eimer wie `nil` (der Aufrufer faltet ihn wie `FavoriteRepository.foldedSeriesGroup`).
    public struct Key: Hashable, Sendable {
        public let seriesKey: String
        public let groupTitle: String?

        public init(seriesKey: String, groupTitle: String?) {
            self.seriesKey = seriesKey
            self.groupTitle = groupTitle
        }
    }

    /// Die auflösbaren, **erlaubten** Serien der übergebenen Schlüssel. Ein Schlüssel ohne Zeile oder
    /// mit gesperrter Kategorie fehlt. „Alles gesperrt" liest nichts. Ein Lesefehler wirft.
    ///
    /// Eine Klammer für alle Schlüssel, nicht je Schlüssel: So stammen alle Zeilen aus derselben
    /// Generation wie das Urteil.
    public static func snapshots(
        in context: ModelContext, sourceID: UUID, keys: [Key], locks: ContentLockSnapshot
    ) throws -> [Key: CachedSeriesSnapshot] {
        try snapshots(
            in: context, keys: keys, read: LockedRead(sourceID: sourceID, kind: .series, locks: locks)
        )
    }

    /// Mit der gesperrten Lesung als Wert (Testnaht der Marker-Lesung, s. `LockedRead`).
    static func snapshots(
        in context: ModelContext, keys: [Key], read: LockedRead
    ) throws -> [Key: CachedSeriesSnapshot] {
        if case .lockEverything = read.locks { return [:] }
        guard !keys.isEmpty else { return [:] }
        let sourceID = read.sourceID
        return try read.run(in: context) { generation, filter in
            var result: [Key: CachedSeriesSnapshot] = [:]
            for key in Set(keys) {
                var descriptor = SeriesFetch.byIdentity(
                    scope: SeriesFetch.Scope(sourceID: sourceID, activeGeneration: generation),
                    seriesKey: key.seriesKey, groupTitle: key.groupTitle
                )
                descriptor.includePendingChanges = false
                guard let model = try context.fetch(descriptor).first,
                      ChannelGroupVisibility.isVisibleGroupTitle(model.groupTitle),
                      filter.allows(groupTitle: model.groupTitle) else { continue }
                result[key] = CachedSeriesSnapshot(
                    sourceID: model.sourceID, groupTitle: model.groupTitle, seriesKey: model.seriesKey,
                    displayTitle: model.displayTitle, logoURL: model.logoURL,
                    episodeCount: model.episodeCount, firstSeenAt: model.firstSeenAt,
                    titleKey: model.titleKey
                )
            }
            return result
        }
    }
}

extension ChannelCacheRepository {
    /// **Der Nachweis für die Top-Shelf-Bühne** (B-876 PR 7b): Welche der Kennungen sind unter dem
    /// Sperrstand in **einer** Klammer nachweislich erlaubt? Ein Sender steht nur darin, wenn er
    /// Zeilen hat und **keine** davon gesperrt ist (dieselbe Strenge wie `ContentLockResolver`: Dieselbe
    /// Kennung kann bei M3U-Dubletten in mehreren Gruppen stehen). Die Bühne ist ohne Sitzung
    /// sichtbar und prüft deshalb streng.
    ///
    /// Ohne greifende Sperre kommt `streamIDs` unverändert zurück (keine Abfrage). „Alles gesperrt"
    /// liest nichts und liefert leer. Ein Lesefehler wirft: Der Aufrufer schreibt dann nichts.
    public func provenStreamIDs(
        sourceID: UUID, kind: ChannelKind, streamIDs: [String], locks: ContentLockSnapshot
    ) throws -> Set<String> {
        guard locks.isEnforcing else { return Set(streamIDs) }
        return try provenStreamIDs(
            streamIDs: streamIDs, read: LockedRead(sourceID: sourceID, kind: kind, locks: locks)
        )
    }

    /// Mit der gesperrten Lesung als Wert (Testnaht der Marker-Lesung, s. `LockedRead`).
    func provenStreamIDs(streamIDs: [String], read: LockedRead) throws -> Set<String> {
        if case .lockEverything = read.locks { return [] }
        guard !streamIDs.isEmpty else { return [] }
        let unique = Array(Set(streamIDs))
        let (sourceID, kind) = (read.sourceID, read.kind)
        return try read.run(in: modelContext) { generation, filter in
            let rows = try CachedChannelLookup.channelsThrowing(
                in: modelContext, uniqueStreamIDs: unique,
                scope: ChannelFetch.Scope(sourceID: sourceID, kind: kind, activeGeneration: generation)
            )
            var allowed = Set<String>()
            var rejected = Set<String>()
            for row in rows {
                if filter.allows(streamID: row.streamID, groupTitle: row.groupTitle) {
                    allowed.insert(row.streamID)
                } else {
                    rejected.insert(row.streamID)
                }
            }
            return allowed.subtracting(rejected)
        }
    }
}
