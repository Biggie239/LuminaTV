import Foundation
import SwiftData
import IPTVModels

/// Ladezustand der Favoriten-Zählung für die Auswahl der Start-Bühne (B-979). `LockBound` hält ihn
/// unter der Lese-Epoche, unter der er gelesen wurde — nie ein Stand aus einer anderen Sperrlage.
public enum HeroStageFavoriteCountState: Sendable, Equatable {
    case loading
    case known(Int)
    /// Lesefehler: gilt wie „null Favoriten" (fail-closed — „Favoriten" wird dann nicht angeboten).
    case failed

    /// Die Zahl für die Entscheidungen; alles außer einem gelesenen Stand zählt als 0.
    public var count: Int {
        if case .known(let value) = self { value } else { 0 }
    }
}

/// Die Kennungen der Film- und Serien-Favoriten einer Quelle (B-979 PR 2, E4) — was die Zählung gegen den Katalog
/// auflöst. Sender zählen nie.
public struct HeroStageFavoriteIdentities: Sendable, Equatable {
    /// Filme (`kind == .vod`, kein Serienschlüssel).
    public var movieStreamIDs: [String] = []
    /// Xtream-Serien: eine Kanalzeile je Serie (`kind == .series`, kein Serienschlüssel).
    public var xtreamSeriesStreamIDs: [String] = []
    /// M3U-Serien des Verzeichnisses: Schlüssel plus gefaltete Gruppe.
    public var directorySeries: [CachedSeriesLookup.Key] = []

    public var isEmpty: Bool { movieStreamIDs.isEmpty && xtreamSeriesStreamIDs.isEmpty && directorySeries.isEmpty }

    public init() {}
}

/// Hilfen rund um die Favoriten der Start-Bühne (B-979).
public enum HeroStageFavorites {
    /// Die Film-Favoriten einer Quelle als Kennungen, in Merkreihenfolge, ohne Doppelte. Serien-Favoriten
    /// (`seriesKey`), Sender und andere Quellen zählen nicht.
    public static func movieStreamIDs(in favorites: [FavoriteChannel], sourceID: UUID) -> [String] {
        var seen = Set<String>()
        return favorites
            .filter {
                $0.sourceID == sourceID && $0.kindRawValue == ChannelKind.vod.rawValue
                    && $0.seriesKey == nil && !$0.channelStreamID.isEmpty
            }
            .sorted { ($0.sortIndex, $0.addedAt) < ($1.sortIndex, $1.addedAt) }
            .compactMap { seen.insert($0.channelStreamID).inserted ? $0.channelStreamID : nil }
    }

    /// **Film- und Serien-Favoriten einer Quelle** (B-979 PR 2, E4/E1), in Merkreihenfolge, ohne Doppelte. Eine
    /// Zeile mit Serienschlüssel ist eine M3U-Serie (Gruppe gefaltet wie in `FavoriteRepository`); eine Serie ohne
    /// Schlüssel ist eine Xtream-Serie. Sender und fremde Quellen zählen nicht.
    public static func identities(in favorites: [FavoriteChannel], sourceID: UUID) -> HeroStageFavoriteIdentities {
        var result = HeroStageFavoriteIdentities()
        result.movieStreamIDs = movieStreamIDs(in: favorites, sourceID: sourceID)
        var seenSeries = Set<String>()
        var seenDirectory = Set<CachedSeriesLookup.Key>()
        let rows = favorites
            .filter { $0.sourceID == sourceID }
            .sorted { ($0.sortIndex, $0.addedAt) < ($1.sortIndex, $1.addedAt) }
        for row in rows {
            if let seriesKey = row.seriesKey {
                let key = CachedSeriesLookup.Key(
                    seriesKey: seriesKey, groupTitle: FavoriteRepository.foldedSeriesGroup(row.seriesGroupTitle)
                )
                if !seriesKey.isEmpty, seenDirectory.insert(key).inserted { result.directorySeries.append(key) }
            } else if row.kindRawValue == ChannelKind.series.rawValue, !row.channelStreamID.isEmpty,
                      seenSeries.insert(row.channelStreamID).inserted {
                result.xtreamSeriesStreamIDs.append(row.channelStreamID)
            }
        }
        return result
    }

    /// Fingerabdruck der Film- und Serien-Favoriten dieser Quelle für Ladekennungen: ein neuer oder entfernter
    /// Stern ändert ihn, damit die Auswahlzeile neu zählt.
    public static func fingerprint(of favorites: [FavoriteChannel], sourceID: UUID) -> Int {
        let identities = identities(in: favorites, sourceID: sourceID)
        var hasher = Hasher()
        for id in identities.movieStreamIDs.sorted() { hasher.combine(id) }
        hasher.combine(ChannelKind.series.rawValue)
        for id in identities.xtreamSeriesStreamIDs.sorted() { hasher.combine(id) }
        hasher.combine("directory")
        for key in identities.directorySeries.sorted(by: { ($0.seriesKey, $0.groupTitle ?? "") < ($1.seriesKey, $1.groupTitle ?? "") }) {
            hasher.combine(key)
        }
        return hasher.finalize()
    }
}

extension ChannelCacheRepository {
    /// **Sperrgerechte Zählung der Film-Favoriten** (B-979, E1): Es zählen nur Favoriten, deren Film im
    /// sichtbaren Katalog der Quelle liegt und unter dem Sperrstand erlaubt ist. Verwaiste (nicht mehr im
    /// Katalog), ausgeblendete und gesperrte zählen nicht — dieselbe Auflösung wie die Favoriten-Reihe
    /// der Startseite (`CachedChannelLookup.channels` mit `locks`).
    ///
    /// Unter greifender Sperre wirft ein Lesefehler (der Aufrufer zeigt dann „keine Favoriten").
    public func heroStageMovieFavoriteCount(
        sourceID: UUID, streamIDs: [String], locks: ContentLockSnapshot
    ) throws -> Int {
        try heroStageFavoriteCount(sourceID: sourceID, kind: .vod, streamIDs: streamIDs, locks: locks)
    }

    /// **Sperrgerechte Zählung aller Film- und Serien-Favoriten** (B-979 PR 2, E1/E4): Filme und Xtream-Serien über
    /// den Kanal-Nachschlag je Art, M3U-Serien über das Serien-Verzeichnis (eine Klammer je Art). Verwaiste und
    /// gesperrte zählen nicht. Ein Lesefehler wirft — der Aufrufer zeigt dann „keine Favoriten" (fail-closed).
    public func heroStageFavoriteCount(
        sourceID: UUID, identities: HeroStageFavoriteIdentities, locks: ContentLockSnapshot
    ) throws -> Int {
        let movies = try heroStageFavoriteCount(
            sourceID: sourceID, kind: .vod, streamIDs: identities.movieStreamIDs, locks: locks
        )
        let series = try heroStageFavoriteCount(
            sourceID: sourceID, kind: .series, streamIDs: identities.xtreamSeriesStreamIDs, locks: locks
        )
        let directory = identities.directorySeries.isEmpty ? 0 : try CachedSeriesLookup.snapshots(
            in: modelContext, sourceID: sourceID, keys: identities.directorySeries, locks: locks
        ).count
        return movies + series + directory
    }

    private func heroStageFavoriteCount(
        sourceID: UUID, kind: ChannelKind, streamIDs: [String], locks: ContentLockSnapshot
    ) throws -> Int {
        guard !streamIDs.isEmpty else { return 0 }
        let rows = try CachedChannelLookup.channels(
            in: modelContext, streamIDs: streamIDs, sourceID: sourceID, kind: kind, locks: locks
        )
        return Set(rows.map(\.streamID)).count
    }
}
