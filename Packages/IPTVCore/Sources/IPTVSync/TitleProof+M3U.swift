import Foundation
import SwiftData
import IPTVModels

/// **Belege aus Momentaufnahmen** (B-908 P7-3a-2): Die M3U-Folge und der M3U-Serien-Favorit des Nachstempelns belegen aus
/// Verzeichnis und Katalogzeilen, die **vor den Toren** unter einer Katalog-Revision gelesen wurden. Dieselbe Regel wie der
/// Einzelbeleg des Abspiel-Stempels (`episodeShape`, `uniformKey`), aber ohne Store-Lesung im Tor.
extension TitleProof {
    /// Eine Katalogzeile der Art Serie, soweit der Beleg sie braucht (Wert, kein Modell).
    struct CatalogRow: Sendable {
        let seriesKey: String?
        let groupTitle: String?
        let season: Int?
        let episode: Int?

        init(_ row: CachedChannel) {
            seriesKey = row.seriesKey
            groupTitle = row.groupTitle
            season = row.seasonNumber
            episode = row.episodeNumber
        }
    }

    /// Die Katalogzeilen einer Folge gehören eindeutig zu einer Serie und Gruppe und tragen dieselben Nummern (`expected`,
    /// falls gegeben; sonst ein gültiges, gemeinsames Paar): die Identität im Verzeichnis und das Paar. **Eine Regel** für den
    /// Einzelbeleg (`m3uEpisodeVerdict`) und den Beleg aus Momentaufnahmen (`m3uEpisodeKey`).
    static func episodeShape(
        _ rows: [CatalogRow], expected: EpisodeNumbering?
    ) -> (identity: StampDirectoryIdentity, numbering: EpisodeNumbering)? {
        let seriesKeys = Set(rows.map { $0.seriesKey ?? "" })
        let groups = Set(rows.map { folded($0.groupTitle) })
        guard !rows.isEmpty, seriesKeys.count == 1, let seriesKey = seriesKeys.first, !seriesKey.isEmpty,
              groups.count == 1, let group = groups.first,
              let numbering = sharedNumbering(rows, expected: expected)
        else { return nil }
        return (StampDirectoryIdentity(seriesKey: seriesKey, group: group), numbering)
    }

    /// Eine nicht leere Kennung, die alle Zeilen gemeinsam tragen (leer ist kein Beleg: `CachedSeries.titleKey` ist bei fehlender
    /// Kennung leer); fehlt eine Zeile oder weicht eine ab, gibt es keinen Beleg.
    static func uniformKey(_ titleKeys: [String]) -> String? {
        guard let titleKey = titleKeys.first, !titleKey.isEmpty, titleKeys.allSatisfy({ $0 == titleKey }) else { return nil }
        return titleKey
    }

    /// **Die Katalogzeilen der Folgen eines Stapels, vor den Toren gelesen** (nur die Kennungen der Streams im Prädikat, in
    /// Blöcken): Momentaufnahme unter einer Generation und der Katalog-Revision, unter der sie gelesen wurde. Der Aufrufer
    /// bestätigt die Revision nach der Lesung; an der Schreibstelle gilt der Beleg nur bei gleicher Revision.
    struct EpisodeCatalog: Sendable {
        let generation: UUID?
        let catalogRevision: UInt64
        private let byStream: [String: [CatalogRow]]

        init(generation: UUID?, catalogRevision: UInt64, sourceID: UUID, streamIDs: [String], in context: ModelContext) throws {
            self.generation = generation
            self.catalogRevision = catalogRevision
            let scope = ChannelFetch.Scope(sourceID: sourceID, kind: .series, activeGeneration: generation)
            var rows: [String: [CatalogRow]] = [:]
            for start in stride(from: 0, to: streamIDs.count, by: TitleAnchorCatalog.chunkSize) {
                let chunk = Array(streamIDs[start..<min(start + TitleAnchorCatalog.chunkSize, streamIDs.count)])
                for row in try ChannelFetch.rowsByStreamIDs(chunk: chunk, scope: scope, fetch: { try context.fetch($0) }) {
                    rows[row.streamID, default: []].append(CatalogRow(row))
                }
            }
            byStream = rows
        }

        func rows(_ streamID: String) -> [CatalogRow] { byStream[streamID] ?? [] }
    }

    /// M3U-Folge **aus Momentaufnahmen** (nur Nachstempeln): dieselbe Regel wie `m3uEpisode` (`episodeShape`, `uniformKey`) über
    /// die Katalogzeilen des Streams und die Verzeichniszeilen der Identität, ohne Store-Lesung und ohne eigene Klammer. Beide
    /// gehören zur selben Generation und Revision; die Schreibstelle bestätigt die Revision. `nil` = kein Beleg.
    static func m3uEpisodeKey(
        streamID: String, catalog: EpisodeCatalog, directory: StampDirectory, hooks: Hooks? = nil
    ) -> (titleKey: String, numbering: EpisodeNumbering)? {
        guard catalog.generation == directory.generation, catalog.catalogRevision == directory.catalogRevision,
              let shape = episodeShape(catalog.rows(streamID), expected: nil) else { return nil }
        hooks?.afterAnchor?()
        return uniformKey(directory.titleKeys(seriesKey: shape.identity.seriesKey, group: shape.identity.group))
            .map { ($0, shape.numbering) }
    }

    /// M3U-Serien-Favorit **aus dem Verzeichnis-Index** (nur Nachstempeln): Der Favorit hat keine Katalogzeile, also gibt es keine
    /// Stream-Form; die Kennung ist die, die alle Verzeichniszeilen der Identität gemeinsam tragen. `nil` = kein Beleg.
    static func m3uSeriesDirectoryKey(
        directory: StampDirectory, seriesKey: String, group: String?, hooks: Hooks? = nil
    ) -> String? {
        guard !seriesKey.isEmpty else { return nil }
        hooks?.afterAnchor?()
        return uniformKey(directory.titleKeys(seriesKey: seriesKey, group: group))
    }

    /// Alle Zeilen tragen dieselben Nummern: `expected`, falls gegeben, sonst ein gemeinsames gültiges Paar.
    private static func sharedNumbering(_ rows: [CatalogRow], expected: EpisodeNumbering?) -> EpisodeNumbering? {
        if let expected {
            return rows.allSatisfy { $0.season == expected.season && $0.episode == expected.episode }
                ? expected : nil
        }
        let pairs = Set(rows.map { PairKey(season: $0.season, episode: $0.episode) })
        guard pairs.count == 1, let pair = pairs.first, let season = pair.season, let episode = pair.episode else { return nil }
        return EpisodeNumbering(season: season, episode: episode)
    }

    private struct PairKey: Hashable { var season: Int?; var episode: Int? }
}
