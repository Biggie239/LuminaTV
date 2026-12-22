import Foundation
import SwiftData
import IPTVModels

/// Live-Senderliste in drei Ordnungen (B-903) — ausgelagert aus `ChannelGroupDirectory.swift`
/// (Dateilänge); der Katalog-Leseweg `channels(…)` steht dort unverändert.
extension ChannelCacheRepository {
    // MARK: - Live-Senderliste (B-903)

    /// Gedeckeltes Seitenfenster der Live-Senderliste in der gewählten Reihenfolge. Ersetzt für
    /// die Live-Liste, den Zap-Controller und die Player-Senderliste den Weg über
    /// `channels(… kind: .live …)`: `order` und `offset` haben **keinen Vorgabewert**, damit ein
    /// vergessener Konsument nicht still in der falschen Reihenfolge liest. Liste (200er-Seiten)
    /// und Zap-Fenster fragen mit verschiedenen Fenstern ab und müssen dieselbe Reihenfolge sehen —
    /// beide gehen durch genau diese Funktion.
    public func liveChannelPage(
        sourceID: UUID, groupTitle: String?, order: LiveChannelSortOrder, limit: Int, offset: Int
    ) throws -> [CachedChannelSnapshot] {
        guard limit > 0 else { return [] }
        return try ChannelFetch.readConsistently(
            sourceID: sourceID, kind: .live, in: modelContext
        ) { activeGeneration in
            try liveChannelPage(
                scope: ChannelFetch.Scope(sourceID: sourceID, kind: .live, activeGeneration: activeGeneration),
                groupTitle: groupTitle, page: ChannelFetch.Page(limit: limit, offset: offset), order: order
            )
        }
    }

    /// **Dasselbe Fenster mit Sperr-Urteil** (Muster `channels(…, locks:)`). Ohne greifende Sperre
    /// genau die Fassung oben; unter greifender Sperre fällt das Urteil in derselben Klammer wie
    /// die Seite.
    public func liveChannelPage( // swiftlint:disable:this function_parameter_count
        sourceID: UUID, groupTitle: String?, order: LiveChannelSortOrder, limit: Int, offset: Int,
        locks: ContentLockSnapshot
    ) throws -> [CachedChannelSnapshot] {
        guard limit > 0 else { return [] }
        guard locks.isEnforcing else {
            return try liveChannelPage(
                sourceID: sourceID, groupTitle: groupTitle, order: order, limit: limit, offset: offset
            )
        }
        if case .lockEverything = locks { return [] }
        let read = LockedRead(sourceID: sourceID, kind: .live, locks: locks)
        return try read.run(in: modelContext) { generation, filter in
            guard filter.allows(groupTitle: groupTitle) else { return [] }
            return try liveChannelPage(
                scope: ChannelFetch.Scope(sourceID: sourceID, kind: .live, activeGeneration: generation),
                groupTitle: groupTitle, page: ChannelFetch.Page(limit: limit, offset: offset), order: order
            ).filter { filter.allows(streamID: $0.streamID, groupTitle: $0.groupTitle) }
        }
    }

    /// Die Seite selbst, **innerhalb einer offenen Klammer** (Generation vom Aufrufer).
    private func liveChannelPage(
        scope: ChannelFetch.Scope, groupTitle: String?, page: ChannelFetch.Page, order: LiveChannelSortOrder
    ) throws -> [CachedChannelSnapshot] {
        let (usesSortTitle, usesChannelNumbers) = try ChannelFetch.sortFlags(
            sourceID: scope.sourceID, kind: .live, in: modelContext
        )
        let descriptor = ChannelFetch.liveGroupPage(
            scope: scope, groupTitle: groupTitle, page: page, order: order,
            // `sourceKind` ordnet nur „neueste zuerst" und ist für die Live-Ordnungen ohne Wirkung.
            ordering: .init(
                sourceKind: .m3uURL, usesSortTitle: usesSortTitle, usesChannelNumbers: usesChannelNumbers
            )
        )
        return try modelContext.fetch(descriptor).map {
            CachedChannelSnapshot(copying: $0, sortKey: usesSortTitle ? $0.sortTitle : $0.name)
        }
    }

    /// Sortier-Deskriptoren der Live-Liste (B-903). Der „Titel" ist `sortTitle` bei aktuellem
    /// Stempel, sonst `name` (wie in `channelSortDescriptors`).
    ///
    /// **Jede Ordnung ist vollständig**: Liste (200er-Seiten), Zap-Fenster (eigener
    /// Versatz und eigene Länge) und ★-Abfrage fragen getrennt ab, und der Zap-Controller ordnet den
    /// Sender allein über den Versatz zu. Gleichstände darf SQLite je Fenster beliebig ordnen —
    /// gemessen B-903 an `importOrder` 0 —, deshalb endet jede Ordnung auf `importOrder` und
    /// `streamID`. Gleich bleiben danach nur Zeilen mit gleichem Titel, gleicher Position UND
    /// gleichem Stream; die spielen denselben Inhalt.
    ///
    /// - `playlist`: `importOrder`, `name`, `streamID`. Filter und Hauptschlüssel laufen über den
    ///   Index `[sourceID, kindRawValue, generation, groupTitle, importOrder]`; bei frischen Importen
    ///   ist `importOrder` eindeutig, die übrigen Schlüssel ordnen nur den Altbestand (alle
    ///   `importOrder` 0 bis zur nächsten Aktualisierung — dort alphabetisch). Mit Nummern
    ///   (`usesChannelNumbers`) die Reihenfolge von B-893 PR 3: Nummer, Titel, `importOrder`, dazu
    ///   `streamID`.
    /// - `nameAsc` / `nameDesc`: Titel, `importOrder`, `streamID` — Z–A ist die exakte Umkehrung
    ///   aller drei. Keine Nummern: A–Z ist rein alphabetisch. Der Titel kommt aus dem Index, die
    ///   Gleichstandsschlüssel sortiert SQLite je Titelgruppe nach (Messung im PR #772).
    static func liveSortDescriptors(
        for order: LiveChannelSortOrder, usesSortTitle: Bool, usesChannelNumbers: Bool
    ) -> [SortDescriptor<CachedChannel>] {
        let titel = usesSortTitle ? SortDescriptor(\CachedChannel.sortTitle) : SortDescriptor(\CachedChannel.name)
        switch order {
        case .playlist where usesChannelNumbers:
            return [
                SortDescriptor(\CachedChannel.channelSortNumber), titel,
                SortDescriptor(\CachedChannel.importOrder), SortDescriptor(\CachedChannel.streamID)
            ]
        case .playlist:
            return [
                SortDescriptor(\CachedChannel.importOrder), SortDescriptor(\CachedChannel.name),
                SortDescriptor(\CachedChannel.streamID)
            ]
        case .nameAsc:
            return [titel, SortDescriptor(\CachedChannel.importOrder), SortDescriptor(\CachedChannel.streamID)]
        case .nameDesc:
            return [
                usesSortTitle
                    ? SortDescriptor(\CachedChannel.sortTitle, order: .reverse)
                    : SortDescriptor(\CachedChannel.name, order: .reverse),
                SortDescriptor(\CachedChannel.importOrder, order: .reverse),
                SortDescriptor(\CachedChannel.streamID, order: .reverse)
            ]
        }
    }
}
