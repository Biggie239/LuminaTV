import Foundation
import SwiftData
import IPTVModels

/// **Die entfernten Fassungen der Favoriten-Liste** (B-908 P6-7c-1a, Plan §30.q.1 C): Favoritenzeilen, deren Anker **keine
/// Katalogzeile** führt, aber eine gesetzte Titelkennung tragen. Sie zählen für ihren Titel, solange der Titel eine freie,
/// gelistete Fassung hat (`firstFreeVersions`); sonst gibt es keinen Eintrag (L-35).
///
/// Die Teile laufen **in der einen Klammer der Gruppenlesung** (`titleFavoriteGroup`, Plan §30.r.2.2) und liefern **lokale Werte ohne
/// Faltung**: Gefaltet wird erst, wenn beide Formen gelungen sind (Gruppenfehler, E46). Alle Abrufe kosten im Budget der Lesung. Die
/// Entscheidung „entfernt“ trifft derselbe Baustein wie auf der Detailseite
/// (`TitleFavoriteGoneRead.goneStreams` und `goneDirectories`); die Zurechnung ist `TitleFavoriteMembership.storedKeyClaimsGone`.
/// Eine vorhandene, aber gesperrte, ausgeblendete oder über den Deckel gefallene Zeile ist **nicht** entfernt. Unter greifender
/// Sperre liest der Aufrufer diesen Teil nie (L-28). **Ein Fehler eines Teils ist kein „leerer Teil“**: Er geht an die Gruppenlesung, die
/// die ganze Gruppe ohne entfernte Fassungen faltet (`TitleFavoriteGroupReading.Gone.failed`).
enum TitleFavoriteGoneListing {
    /// Was ein Teil liefert: die entfernten Zeilen und die Zeilen der Fassungen, die sie vertreten. **Keine Karten:** Sie entstehen erst
    /// für die endgültig ausgewählten Plätze (die Zeilen gelten nur in der Klammer des Aufrufers).
    struct Part {
        var removed: [TitleFavoriteListing.Removed] = []
        /// Die Vertreter-Zeilen der Stream-Form, je Kennung „nur entfernt“ eine, in der Reihenfolge der Kandidaten.
        var representativeChannels: [CachedChannel] = []
        /// Die Vertreter-Fassungen der Verzeichnisform in derselben Reihenfolge.
        var representativeDirectories: [CachedSeries] = []
        /// Je Kennung „nur entfernt“ die Zeile der Vertreter-Fassung (Stream-Form) als Wert, nicht nur ihre Stream-Kennung.
        var representatives: [String: CatalogRowKey] = [:]

        static var empty: Part { Part() }
    }

    /// Die Kennungen, für die ein Vertreter gelesen wird: nur die ohne gezeigtes Mitglied der Form, je einmal, in der Reihenfolge der
    /// Kandidaten (das gibt den Listen der Lesung eine feste Reihenfolge).
    private static func representativeKeys(_ keys: [String], shownKeys: Set<String>) -> [String] {
        var seen = Set<String>()
        return keys.filter { !shownKeys.contains($0) && seen.insert($0).inserted }
    }

    /// Stream-Form (Film, Xtream-Serie): in der Kanal-Klammer, nach den Identitäten der gezeigten Zeilen.
    static func streamPart( // swiftlint:disable:this function_parameter_count
        rows: [ChannelCacheRepository.FavoriteListingRow], shownStreams: Set<String>, shownKeys: Set<String>,
        scope: ChannelFetch.Scope, filter: GenerationLockFilter, hiddenKeys: Set<HiddenGroupKey>,
        budget: inout TitleGoneBudget, in context: ModelContext
    ) throws -> Part {
        // swiftlint:disable:next large_tuple
        var candidates: [(row: TitleFavoriteListing.Row, streamID: String, key: String)] = []
        for entry in rows {
            guard case .stream(let streamID) = entry.row.anchor, !streamID.isEmpty, !shownStreams.contains(streamID),
                  let key = entry.row.storedTitleKey, TitleFavoriteMembership.storedKeyClaimsGone(key, titleKey: key)
            else { continue }
            candidates.append((entry.row, streamID, key))
        }
        candidates = Array(candidates.prefix(ChannelCacheRepository.favoriteLookupCap))
        guard !candidates.isEmpty else { return .empty }
        let goneIDs = try TitleFavoriteGoneRead.goneStreams(candidates.map(\.streamID), scope: scope, budget: &budget, in: context)
        let gone = candidates.filter { goneIDs.contains($0.streamID) }
        guard !gone.isEmpty else { return .empty }
        // Einen Vertreter braucht nur ein Titel „nur entfernt“: ohne gezeigtes Mitglied dieser Form (sonst gilt dessen Ursprung).
        let needed = representativeKeys(gone.map(\.key), shownKeys: shownKeys)
        // Der Existenzbeweis (G1a): je Kennung bewiesen vorhanden (mit Zeilenwert und Karte) oder nicht; nie ein unbewiesener Rest.
        let proofs = try TitleFreeVersionScan.scanRows(
            keys: needed, scope: scope, filter: filter, hiddenKeys: hiddenKeys, budget: &budget, in: context
        )
        var part = Part()
        for candidate in gone {
            guard let identity = TitleListIdentity(sourceID: scope.sourceID, kind: scope.kind, titleKey: candidate.key) else { continue }
            var fallback: FavoriteAnchor?
            if case .present(let rowKey, _)? = proofs[candidate.key] { fallback = .stream(rowKey.streamID) }
            part.removed.append(TitleFavoriteListing.Removed(row: candidate.row, identity: identity, form: .stream, fallback: fallback))
        }
        for key in needed {
            guard case .present(let rowKey, let row)? = proofs[key] else { continue }
            part.representativeChannels.append(row)
            part.representatives[key] = rowKey
        }
        return part
    }

    /// Verzeichnis-Form (M3U-Serie): in einer Verzeichnis-Klammer, deren Marke und Generation der Aufrufer mit der Lesung vergleicht.
    static func directoryPart( // swiftlint:disable:this function_parameter_count
        rows: [ChannelCacheRepository.FavoriteListingRow], shownRefs: Set<SeriesDirectoryRef>, shownKeys: Set<String>,
        sourceID: UUID, generation: UUID?, filter: GenerationLockFilter, hiddenKeys: Set<HiddenGroupKey>,
        budget: inout TitleGoneBudget, in context: ModelContext
    ) throws -> Part {
        // swiftlint:disable:next large_tuple
        var candidates: [(row: TitleFavoriteListing.Row, ref: SeriesDirectoryRef, key: String)] = []
        for entry in rows where entry.isDirectoryForm {
            guard case .series(let seriesKey, let group) = entry.row.anchor,
                  case let ref = SeriesDirectoryRef(sourceID: sourceID, groupTitle: group, seriesKey: seriesKey),
                  !shownRefs.contains(ref),
                  let key = entry.row.storedTitleKey, TitleFavoriteMembership.storedKeyClaimsGone(key, titleKey: key)
            else { continue }
            candidates.append((entry.row, ref, key))
        }
        candidates = Array(candidates.prefix(ChannelCacheRepository.favoriteLookupCap))
        guard !candidates.isEmpty else { return .empty }
        let channelScope = ChannelFetch.Scope(sourceID: sourceID, kind: .series, activeGeneration: generation)
        let goneRefs = try TitleFavoriteGoneRead.goneDirectories(candidates.map(\.ref), scope: channelScope, budget: &budget, in: context)
        let gone = candidates.filter { goneRefs.contains($0.ref) }
        guard !gone.isEmpty else { return .empty }
        let needed = representativeKeys(gone.map(\.key), shownKeys: shownKeys)
        let first = try TitleFreeVersionScan.scanDirectoryRows(
            keys: needed, scope: SeriesFetch.Scope(sourceID: sourceID, activeGeneration: generation),
            filter: filter, hiddenKeys: hiddenKeys, budget: &budget, in: context
        )
        var part = Part()
        for candidate in gone {
            guard let identity = TitleListIdentity(sourceID: sourceID, kind: .series, titleKey: candidate.key) else { continue }
            let fallback = first[candidate.key].map { row in
                let ref = SeriesDirectoryRef(sourceID: sourceID, groupTitle: row.groupTitle, seriesKey: row.seriesKey)
                return FavoriteAnchor.series(seriesKey: ref.seriesKey, groupTitle: ref.groupTitle)
            }
            part.removed.append(TitleFavoriteListing.Removed(row: candidate.row, identity: identity, form: .directory, fallback: fallback))
        }
        part.representativeDirectories = needed.compactMap { first[$0] }
        return part
    }
}
