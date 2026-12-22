import Foundation
import SwiftData
import IPTVModels

/// B-463: Serienfavoriten-Join für den globalen „Favoriten"-Einstieg — Pendant zu
/// `FavoriteChannelLookup`, nur gegen das `CachedSeries`-Verzeichnis statt des Kanal-Caches:
/// liest die (kleine) Serienfavoriten-Menge, löst jede Identität `(sourceID, groupTitle,
/// seriesKey)` als Punkt-Lookup gegen das Verzeichnis und liefert `CachedSeriesSnapshot`s in
/// Favoriten-Reihenfolge („zuletzt favorisiert zuerst"). Nicht auflösbare Favoriten (Serie aus
/// der Playlist verschwunden, Fremdquelle) fallen still raus — wie tote Kanal-Favoriten.
extension ChannelCacheRepository {
    /// Rein defensiver Deckel (Muster `favoriteChannelSnapshots`): Favoriten sind Nutzer-Auswahl.
    private static let favoriteSeriesLookupCap = 500

    /// Öffentliche Heil-API: Aufrufer, die Serien-Identitäten mit
    /// EIGENEN Punkt-Lookups auflösen (Home-Favoriten-Reihe), stoßen die Verzeichnis-Heilung
    /// vorab an — sonst blieben gesyncte Serienfavoriten auf Geräten mit Alt-Cache unsichtbar.
    /// Idempotent und billig: nach dem ersten Lauf trifft jede Quelle den Versions-Kurzschluss.
    public func healSeriesDirectoryIfNeeded(sourceIDs: [UUID]) async throws {
        for sourceID in sourceIDs {
            try await healSeriesIfNeeded(sourceID: sourceID)
        }
    }

    /// **Heilt NICHT selbst** (B-615) — dieselbe Begründung wie bei `series(...)`: Der Voll-Scan
    /// läuft über den `SeriesDirectoryHealCoordinator`, nicht nebenbei aus einem Lesepfad.
    public func favoriteSeriesSnapshots(
        sourceIDs: [UUID]
    ) async throws -> [CachedSeriesSnapshot] {
        guard !sourceIDs.isEmpty else { return [] }
        return try seriesSnapshots(keys: try orderedFavoriteSeriesKeys(sourceIDs: sourceIDs))
    }

    /// Die Karten zu bereits bestimmten Schlüsseln, ohne Sperr-Urteil (der Rumpf von `favoriteSeriesSnapshots(sourceIDs:)`). Die Gruppenlesung
    /// reicht hier die Schlüssel ihrer **einen** Erfassung herein, damit die Favoriten-Tabelle nicht ein zweites Mal gelesen wird.
    private func seriesSnapshots(keys orderedKeys: [FavoriteSeriesKey]) throws -> [CachedSeriesSnapshot] {
        guard !orderedKeys.isEmpty else { return [] }

        // Die Verzeichnis-Heilung lief hier früher optional mit (nur für
        // tatsächlich referenzierte Quellen). Sie ist mit B-615 ganz aus diesem Lesepfad
        // verschwunden — jeder Produktions-Aufrufer hatte sie ohnehin abgeschaltet, und der
        // Zwei-Geräte-Fall (gesyncter Favorit auf einem Gerät mit Alt-Cache) ist über den
        // `SeriesDirectoryHealCoordinator` abgedeckt, der die Heilung watchdog-sicher plant.
        var snapshots: [CachedSeriesSnapshot] = []
        for key in orderedKeys.prefix(Self.favoriteSeriesLookupCap) {
            if let snapshot = try seriesSnapshot(for: key) {
                snapshots.append(snapshot)
            }
        }
        return snapshots
    }

    /// M3U-Serienfavoriten **mit Sperr-Urteil** (B-876 PR 7a): Ohne greifende Sperre genau
    /// `favoriteSeriesSnapshots(sourceIDs:)`. Unter greifender Sperre fällt das Urteil über die
    /// Kategorie der aufgelösten Serie **in der Klammer**, in der die Zeilen gelesen werden (je Quelle
    /// eine Klammer); eine gesperrte Serie fehlt. Ein Lesefehler wirft.
    public func favoriteSeriesSnapshots(
        sourceIDs: [UUID], locks: ContentLockSnapshot
    ) async throws -> [CachedSeriesSnapshot] {
        try await favoriteSeriesSnapshots(sourceIDs: sourceIDs, locks: locks, generationReader: nil)
    }

    /// Mit einspritzbarer Marker-Lesung (Testnaht, s. `ChannelFetch.readConsistently`).
    func favoriteSeriesSnapshots(
        sourceIDs: [UUID], locks: ContentLockSnapshot, generationReader: ChannelFetch.GenerationReader?
    ) async throws -> [CachedSeriesSnapshot] {
        guard locks.isEnforcing else { return try await favoriteSeriesSnapshots(sourceIDs: sourceIDs) }
        if case .lockEverything = locks { return [] }
        var result: [CachedSeriesSnapshot] = []
        for sourceID in Set(sourceIDs).sorted(by: { $0.uuidString < $1.uuidString }) {
            result += try lockedSeriesSnapshots(
                keys: try orderedFavoriteSeriesKeys(sourceIDs: [sourceID]), sourceID: sourceID, locks: locks,
                generationReader: generationReader
            )
        }
        return result
    }

    /// Die sperrbewussten Karten zu bereits bestimmten Schlüsseln **einer** Quelle, in einer Klammer.
    private func lockedSeriesSnapshots(
        keys: [FavoriteSeriesKey], sourceID: UUID, locks: ContentLockSnapshot, generationReader: ChannelFetch.GenerationReader?
    ) throws -> [CachedSeriesSnapshot] {
        guard !keys.isEmpty else { return [] }
        let read = LockedRead(sourceID: sourceID, kind: .series, locks: locks, generationReader: generationReader)
        return try read.run(in: modelContext) { generation, filter in
            try keys.prefix(Self.favoriteSeriesLookupCap).compactMap { key -> CachedSeriesSnapshot? in
                guard let snapshot = try seriesSnapshot(for: key, generation: generation),
                      filter.allows(groupTitle: snapshot.groupTitle) else { return nil }
                return snapshot
            }
        }
    }

    /// **Der Basis-Rückfall der Gruppenlesung** (B-908 G1b): dieselben Karten, Filter, Sortierung und Deckel wie
    /// `favoriteSeriesSnapshots(sourceIDs:locks:)`, aber mit den Schlüsseln der bereits erfassten Favoriten-Tabelle (eine Quelle).
    func favoriteSeriesSnapshots(
        keys: [FavoriteSeriesKey], sourceID: UUID, locks: ContentLockSnapshot
    ) async throws -> [CachedSeriesSnapshot] {
        guard locks.isEnforcing else { return try seriesSnapshots(keys: keys) }
        if case .lockEverything = locks { return [] }
        return try lockedSeriesSnapshots(keys: keys, sourceID: sourceID, locks: locks, generationReader: nil)
    }

    /// **Der synchrone innere Leser** der Gruppenlesung (B-908 G1b, Plan §30.r.2.2 Regel 4): dieselben Zeilen wie der gesperrte Leser,
    /// aber **in der Klammer des Aufrufers** (Generation und Filter stammen aus ihr), ohne `async` und **ohne Karten**: Er liefert die
    /// Verzeichniszeilen; die Karte entsteht erst für die endgültig ausgewählten Plätze (`seriesCard`). Je Favorit ein Punkt-Lookup
    /// über die Identität (Index `[sourceID, generation, groupTitle, …]`): Ein Blockabruf über `seriesKey` hätte keinen tragenden Index
    /// (Messung G1a).
    func favoriteSeriesRowsInClamp(
        keys: [FavoriteSeriesKey], generation: UUID?, filter: GenerationLockFilter
    ) throws -> [CachedSeries] {
        try keys.prefix(Self.favoriteSeriesLookupCap).compactMap { key -> CachedSeries? in
            guard let row = try seriesRow(for: key, generation: generation),
                  filter.allows(groupTitle: row.groupTitle) else { return nil }
            return row
        }
    }

    /// Die sichtbaren M3U-Serienfavoriten in Reihenfolge, je Identität einmal. Die
    /// Favoriten-Tabelle hängt an keiner Katalog-Generation.
    func orderedFavoriteSeriesKeys(sourceIDs: [UUID]) throws -> [FavoriteSeriesKey] {
        let kindRaw = ChannelKind.series.rawValue

        var favoritesDescriptor = FetchDescriptor<FavoriteChannel>(
            predicate: #Predicate<FavoriteChannel> {
                $0.kindRawValue == kindRaw && $0.seriesKey != nil
            },
            sortBy: [SortDescriptor(\FavoriteChannel.addedAt, order: .reverse)]
        )
        favoritesDescriptor.includePendingChanges = false
        let favorites = try modelContext.fetch(favoritesDescriptor)

        // Sichtbare Favoriten in Reihenfolge deduplizieren (CloudKit-Duplikate, Muster
        // `favoriteChannelSnapshots`) — jede Serien-Identität genau einmal.
        let visible = Set(sourceIDs)
        var seen = Set<FavoriteSeriesKey>()
        var orderedKeys: [FavoriteSeriesKey] = []
        for favorite in favorites {
            guard let sourceID = favorite.sourceID, visible.contains(sourceID),
                  let seriesKey = favorite.seriesKey else { continue }
            // Leergruppen-Fold auch hier: per Sync können Alt-Zeilen mit `""` ankommen —
            // dieselbe nil-Bucket-Regel wie Verzeichnis und Repository.
            let key = FavoriteSeriesKey(
                sourceID: sourceID,
                groupTitle: FavoriteRepository.foldedSeriesGroup(favorite.seriesGroupTitle),
                seriesKey: seriesKey
            )
            guard seen.insert(key).inserted else { continue }
            orderedKeys.append(key)
        }
        return orderedKeys
    }

    /// Punkt-Lookup einer Serien-Identität gegen das Verzeichnis — `nil`, wenn die Serie dort
    /// (nicht mehr) existiert. `groupTitle nil` trifft den Ohne-Gruppe-Bucket inkl. leerem
    /// Alt-Titel (dieselbe Legacy-Regel wie `series(sourceID:groupTitle:limit:offset:)`).
    private func seriesSnapshot(for key: FavoriteSeriesKey) throws -> CachedSeriesSnapshot? {
        // B-612: Ohne Generationsfilter löste ein Favorit während eines Imports womöglich auf die
        // Alt-Zeile auf und zeigte deren veralteten Titel und Episodenzähler.
        try ChannelFetch.readConsistently(
            sourceID: key.sourceID, kind: .series, in: modelContext
        ) { activeGeneration in
            try seriesSnapshot(for: key, generation: activeGeneration)
        }
    }

    /// Derselbe Lookup **innerhalb einer offenen Klammer** (Generation vom Aufrufer).
    private func seriesSnapshot(for key: FavoriteSeriesKey, generation: UUID?) throws -> CachedSeriesSnapshot? {
        try seriesRow(for: key, generation: generation).map(Self.seriesCard)
    }

    /// Die Verzeichniszeile der Identität in der Klammer des Aufrufers, wenn sie existiert und ihre Gruppe sichtbar ist.
    private func seriesRow(for key: FavoriteSeriesKey, generation: UUID?) throws -> CachedSeries? {
        let sourceID = key.sourceID
        var descriptor = SeriesFetch.byIdentity(
            scope: SeriesFetch.Scope(sourceID: sourceID, activeGeneration: generation),
            seriesKey: key.seriesKey, groupTitle: key.groupTitle
        )
        descriptor.includePendingChanges = false
        guard let series = try modelContext.fetch(descriptor).first,
              ChannelGroupVisibility.isVisibleGroupTitle(series.groupTitle) else { return nil }
        return series
    }

    /// **Die Karte einer Verzeichniszeile**, an einer Stelle (Basisleser und Gruppenlesung).
    static func seriesCard(_ series: CachedSeries) -> CachedSeriesSnapshot {
        CardBuildProbe.noteBuilt()
        return CachedSeriesSnapshot(
            sourceID: series.sourceID, groupTitle: series.groupTitle, seriesKey: series.seriesKey,
            displayTitle: series.displayTitle, logoURL: series.logoURL,
            episodeCount: series.episodeCount,
            // B-726: derselbe Wert wie im Raster — sonst blieben Favoriten-Karten unmarkiert.
            firstSeenAt: series.firstSeenAt,
            plot: series.plot,
            titleKey: series.titleKey
        )
    }
}

/// Dedup-/Lookup-Schlüssel einer Serienfavoriten-Identität.
struct FavoriteSeriesKey: Hashable {
    let sourceID: UUID
    let groupTitle: String?
    let seriesKey: String
}
