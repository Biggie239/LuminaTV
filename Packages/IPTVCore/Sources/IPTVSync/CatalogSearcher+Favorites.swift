import Foundation
import SwiftData
import IPTVModels

/// Abfrage der Favoriten-Kanalzeilen — nur als Test-Zugang für Lesefehler (`ScanContext`).
typealias CatalogFavoriteChannelFetch = @Sendable (FetchDescriptor<CachedChannel>) throws -> [CachedChannel]

/// B-833: Favoriten-Vorrang der Katalog-Suche. Die Suche liefert je Art ein gedeckeltes Fenster;
/// ein Favorit, der alphabetisch hinter dem Deckel liegt, wäre sonst nie zu sehen. Deshalb werden
/// die Favoriten der jeweiligen (Quelle × Art) EXTRA aufgelöst und stehen im Ergebnis vorn.
///
/// **Die Schranke ist die Favoriten-Tabelle selbst** (Nutzerauswahl, Dutzende) — es gibt bewusst
/// keinen eigenen Favoriten-Deckel und keinen zusätzlichen Schutzcode.
struct CatalogFavoriteKeys: Sendable {
    /// Kanal-/Film-/Xtream-Serien-Favorit: `kind` gehört zur Identität (Nummernkreise getrennt).
    struct Channel: Hashable, Sendable {
        let sourceID: UUID
        let kind: ChannelKind
        let streamID: String
    }

    /// M3U-Serienfavorit: Gruppe ist GEFALTET (`""` und `nil` sind derselbe Eimer).
    struct Series: Hashable, Sendable {
        let sourceID: UUID
        let groupTitle: String?
        let seriesKey: String
    }

    let channels: Set<Channel>
    let series: Set<Series>

    static let empty = CatalogFavoriteKeys(channels: [], series: [])

    func streamIDs(sourceID: UUID, kind: ChannelKind) -> [String] {
        channels.filter { $0.sourceID == sourceID && $0.kind == kind }.map(\.streamID)
    }

    func seriesIdentities(sourceID: UUID) -> [Series] {
        series.filter { $0.sourceID == sourceID }
    }

    func isFavorite(_ snapshot: CachedChannelSnapshot) -> Bool {
        guard let sourceID = snapshot.sourceID else { return false }
        return channels.contains(Channel(sourceID: sourceID, kind: snapshot.kind, streamID: snapshot.streamID))
    }

    func isFavorite(_ snapshot: CachedSeriesSnapshot) -> Bool {
        guard let sourceID = snapshot.sourceID else { return false }
        return series.contains(Series(
            sourceID: sourceID,
            groupTitle: FavoriteRepository.foldedSeriesGroup(snapshot.groupTitle),
            seriesKey: snapshot.seriesKey
        ))
    }
}

extension CatalogSearcher {
    /// Favoriten sichtbarer Quellen — EIN Fetch der kleinen Tabelle, Quellenfilter in Swift
    /// (kein Array-`contains` im Prädikat). Mengen statt Listen: CloudKit-Doubletten fallen
    /// dadurch von selbst zusammen.
    func favoriteKeys(visibleSourceIDs: Set<UUID>) throws -> CatalogFavoriteKeys {
        var descriptor = FetchDescriptor<FavoriteChannel>()
        descriptor.includePendingChanges = false
        var channels = Set<CatalogFavoriteKeys.Channel>()
        var series = Set<CatalogFavoriteKeys.Series>()
        for favorite in try modelContext.fetch(descriptor) {
            guard let sourceID = favorite.sourceID, visibleSourceIDs.contains(sourceID) else { continue }
            if let seriesKey = favorite.seriesKey {
                // M3U-Serie: kein Kanal-Datensatz, die Identität ist (Quelle, Gruppe, Schlüssel).
                series.insert(CatalogFavoriteKeys.Series(
                    sourceID: sourceID,
                    groupTitle: FavoriteRepository.foldedSeriesGroup(favorite.seriesGroupTitle),
                    seriesKey: seriesKey
                ))
            } else if !favorite.channelStreamID.isEmpty,
                      let kind = ChannelKind(rawValue: favorite.kindRawValue) {
                channels.insert(CatalogFavoriteKeys.Channel(
                    sourceID: sourceID, kind: kind, streamID: favorite.channelStreamID
                ))
            }
        }
        return CatalogFavoriteKeys(channels: channels, series: series)
    }

    /// Favoriten vorn (in der Reihenfolge der sortierten Eingabe), danach die übrigen — auf
    /// `limit − Favoriten` gekappt. Der Deckel gilt also INNERHALB: Ergebnis = alle Favoriten
    /// plus die vordersten Nicht-Favoriten, die noch hineinpassen.
    static func favoritesFirst<Element>(
        _ sorted: [Element], limit: Int, isFavorite: (Element) -> Bool
    ) -> [Element] {
        let favorites = sorted.filter(isFavorite)
        let rest = sorted.filter { !isFavorite($0) }
        return favorites + rest.prefix(max(0, limit - favorites.count))
    }

    /// Suchbedingung der Favoriten-Zeilen in Swift — dieselbe Aussage wie das Prädikat der
    /// Scan-Abfragen (Titel ODER Gruppe, `localizedStandardContains`).
    static func matches(_ trimmed: String, name: String, groupTitle: String?) -> Bool {
        name.localizedStandardContains(trimmed) || groupTitle?.localizedStandardContains(trimmed) == true
    }

    /// Aufgelöste Favoriten-Zeilen einer (Quelle × Art) INNERHALB der offenen Konsistenz-Klammer.
    /// `resolvedStreamIDs` nennt alle aufgelösten Zeilen (auch jene, die Filter ausschließen):
    /// Der Scan überspringt genau diese, damit kein Favorit doppelt erscheint.
    ///
    /// **Wirft bei einem Lesefehler** (`channelsThrowing`): Ein verschlucktes
    /// Teilstück sähe aus wie „kein Favorit", und die Suche gäbe ein scheinbar vollständiges
    /// Ergebnis ohne die garantierten Favoriten zurück — dieselbe Politik wie im Verzeichnis-Pfad.
    func favoriteChannelHits(
        scope: ChannelFetch.Scope, orphanSeriesOnly: Bool, scan: ScanContext, usesSortTitle: Bool,
        lockFilter: GenerationLockFilter
    ) throws -> (hits: [CachedChannelSnapshot], resolvedStreamIDs: Set<String>) {
        let sourceID = scope.sourceID
        let kind = scope.kind
        let streamIDs = scan.favorites.streamIDs(sourceID: sourceID, kind: kind)
        guard !streamIDs.isEmpty else { return ([], []) }
        var hits: [CachedChannelSnapshot] = []
        var resolved = Set<String>()
        for row in try CachedChannelLookup.channelsThrowing(
            in: modelContext, uniqueStreamIDs: streamIDs, scope: scope, fetch: scan.favoriteChannelFetch
        ) {
            resolved.insert(row.streamID)
            // Gleiche Regel wie die Scan-Abfrage: M3U-Episoden vertritt das Verzeichnis.
            guard !(orphanSeriesOnly && row.seriesKey != nil),
                  Self.matches(scan.trimmed, name: row.name, groupTitle: row.groupTitle),
                  isVisibleEntry(
                      name: row.name, groupTitle: row.groupTitle, sourceID: sourceID,
                      kind: kind, hiddenKeys: scan.hiddenKeys,
                      streamID: row.streamID, lockFilter: lockFilter
                  ) else { continue }
            hits.append(CachedChannelSnapshot(
                copying: row, sortKey: usesSortTitle ? row.sortTitle : row.name
            ))
        }
        return (hits, resolved)
    }

    /// Verzeichnis-Pendant zu `favoriteChannelHits`: je Serien-Favorit der Quelle ein
    /// Identitäts-Lookup in derselben Generation. `resolved` trägt die GEFALTETEN Identitäten.
    func favoriteDirectoryHits(
        sourceID: UUID, scan: ScanContext, activeGeneration: UUID?, usesSortTitle: Bool,
        lockFilter: GenerationLockFilter
    ) throws -> (hits: [CachedSeriesSnapshot], resolved: Set<CatalogFavoriteKeys.Series>) {
        var hits: [CachedSeriesSnapshot] = []
        var resolved = Set<CatalogFavoriteKeys.Series>()
        let scope = SeriesFetch.Scope(sourceID: sourceID, activeGeneration: activeGeneration)
        for identity in scan.favorites.seriesIdentities(sourceID: sourceID) {
            var descriptor = SeriesFetch.byIdentity(
                scope: scope, seriesKey: identity.seriesKey, groupTitle: identity.groupTitle
            )
            descriptor.includePendingChanges = false
            guard let row = try modelContext.fetch(descriptor).first else { continue }
            resolved.insert(identity)
            guard Self.matches(scan.trimmed, name: row.displayTitle, groupTitle: row.groupTitle),
                  isVisibleEntry(
                      name: row.displayTitle, groupTitle: row.groupTitle, sourceID: sourceID,
                      kind: .series, hiddenKeys: scan.hiddenKeys, lockFilter: lockFilter
                  ) else { continue }
            hits.append(CachedSeriesSnapshot(
                sourceID: sourceID, groupTitle: row.groupTitle, seriesKey: row.seriesKey,
                displayTitle: row.displayTitle,
                sortKey: usesSortTitle ? row.sortTitle : row.displayTitle,
                logoURL: row.logoURL, episodeCount: row.episodeCount,
                firstSeenAt: row.firstSeenAt, plot: row.plot, titleKey: row.titleKey
            ))
        }
        return (hits, resolved)
    }
}
