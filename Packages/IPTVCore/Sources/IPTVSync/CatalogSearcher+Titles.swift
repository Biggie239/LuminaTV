import Foundation
import SwiftData
import IPTVModels

/// **Die Suche zeigt einen Titel einmal** (B-908 P6-1, Plan §30.b B). In Betriebsart (`TitleListMode`: Lese-Tor offen
/// und Nutzerschalter an) vertritt eine Karte den Titel, wenn mehrere freie Fassungen desselben Titels Treffer sind.
/// Jede Karte bleibt die **eigene Zeile genau einer Fassung** (Plan Grundsatz 1); gebündelt wird nur, welche weiteren
/// Fassungen unterdrückt werden.
///
/// - **Filter vor dem Bündeln.** Eine gesperrte oder ausgeblendete Zeile verbraucht keine Kennung und unterdrückt
///   nichts: Die Identität wird erst für Zeilen gesucht, die die Sichtbarkeit bestanden haben (Grundsatz 2).
/// - **Die Identität kommt nur aus dem Anker** (`TitleListAnchors.identities`), nie aus der rohen `row.titleKey`
///   einer Katalogzeile. Ein Stream mit gesperrter Zweitzeile oder zweiter Kennung hat keine Identität und bleibt wie
///   heute eine eigene Karte (K2); er vertritt nie einen Titel.
/// - **Favoriten-Vorlauf (K11).** Die Treffer aus `favoriteChannelHits` kommen unverändert. Sie werden nach dem
///   Sortierschlüssel geordnet, je Identität bleibt der erste, und ihre Kennungen stehen vor dem Hauptlauf in der Menge.
///   So verdrängt ein alphabetisch früherer Nicht-Favorit den favorisierten Vertreter nicht.
/// - **Der Hauptlauf geht seitenweise** (64 Zeilen, wie der gebatchte Abruf): Je Seite werden die sichtbaren Zeilen
///   gesammelt, ein gebündelter Ankerabruf in derselben Klammer folgt (höchstens zwei je Seite), danach entscheidet
///   die Reihenfolge. Der Deckel zählt Karten, also Titel.
/// - **Stempel.** Der Kennungs-Stempel der Art wird vor und nach dem Durchlauf gelesen. Ist er nicht aktuell oder
///   weicht er ab, gilt der Basisdurchlauf (hier `nil`); die Suche wirft deswegen nicht.
/// - **Nie gebündelt:** `.live`, M3U-Waisen (`orphanSeriesOnly`) und alles ohne Betriebsart. Dort läuft die Schleife von
///   `channelHits` wörtlich wie zuvor, ohne zusätzliche Abfrage.
extension CatalogSearcher {
    /// Was ein gebündelter Durchlauf einer (Quelle × Art) aus der Klammer von `channelHits` braucht.
    struct TitleChannelPass {
        let scope: ChannelFetch.Scope
        let descriptor: FetchDescriptor<CachedChannel>
        let usesSortTitle: Bool
        let lockFilter: GenerationLockFilter
        let favorites: (hits: [CachedChannelSnapshot], resolvedStreamIDs: Set<String>)
    }

    /// Dasselbe für das M3U-Serienverzeichnis (`directoryHits`).
    struct TitleDirectoryPass {
        let descriptor: FetchDescriptor<CachedSeries>
        let sourceID: UUID
        let usesSortTitle: Bool
        let favorites: (hits: [CachedSeriesSnapshot], resolved: Set<CatalogFavoriteKeys.Series>)
        let lockFilter: GenerationLockFilter
        /// Der Verzeichnis-Stempel, **bevor** die Favoriten gelesen wurden (`bundledDirectoryStampIsCurrent`).
        let stampWasCurrent: Bool
    }

    /// Zeilen je Seite des Hauptlaufs (gleich dem Batch des Abrufs).
    static let titlePageSize = 64

    /// Die Karten der (Quelle × Art) mit Bündelung, **einschließlich** der Favoriten; `nil` heißt „Basisdurchlauf":
    /// keine Betriebsart, `.live`, M3U-Waisen, Stempel nicht aktuell oder während des Durchlaufs gewechselt.
    func bundledChannelHits(
        _ pass: TitleChannelPass, orphanSeriesOnly: Bool, scan: ScanContext
    ) throws -> [CachedChannelSnapshot]? {
        let (sourceID, kind) = (pass.scope.sourceID, pass.scope.kind)
        guard let mode = scan.titleMode, mode.isGrouping, kind != .live, !orphanSeriesOnly else { return nil }
        guard try ChannelFetch.hasCurrentTitleKeys(sourceID: sourceID, kind: kind, in: modelContext) else {
            return nil
        }
        let front = try leadingFavorites(pass)
        let hits = try bundledScan(pass, seen: front.seen, scan: scan)
        // Wich der Stempel mitten im Durchlauf ab, war die Kennung nicht stabil: Basisdurchlauf.
        guard try ChannelFetch.hasCurrentTitleKeys(sourceID: sourceID, kind: kind, in: modelContext) else {
            return nil
        }
        return front.hits + hits
    }

    /// Vorlauf (K11): die Favoriten-Treffer nach dem Sortierschlüssel, je Identität der erste.
    private func leadingFavorites(
        _ pass: TitleChannelPass
    ) throws -> (hits: [CachedChannelSnapshot], seen: Set<TitleListIdentity>) {
        let (sourceID, kind) = (pass.scope.sourceID, pass.scope.kind)
        // Gleichstand nach Eingabereihenfolge: Die Ordnung soll nicht vom Sortierverfahren abhängen.
        let ordered = pass.favorites.hits.enumerated().sorted { lhs, rhs in
            let order = lhs.element.sortKey.localizedStandardCompare(rhs.element.sortKey)
            return order == .orderedSame ? lhs.offset < rhs.offset : order == .orderedAscending
        }.map(\.element)
        let keys = try TitleListAnchors.identities(
            rows: ordered.map { TitleListAnchors.Row(streamID: $0.streamID, storedTitleKey: $0.titleKey) },
            scope: pass.scope, filter: pass.lockFilter, hiddenKeys: nil, in: modelContext
        )
        let identities = ordered.map { hit in
            keys[hit.streamID].flatMap { TitleListIdentity(sourceID: sourceID, kind: kind, titleKey: $0) }
        }
        let kept = TitleListBundling.keptIndices(of: identities).map { ordered[$0] }
        return (kept, Set(identities.compactMap { $0 }))
    }

    /// Hauptlauf: seitenweise sammeln, gebündelt auflösen, in Reihenfolge entscheiden.
    private func bundledScan(
        _ pass: TitleChannelPass, seen initial: Set<TitleListIdentity>, scan: ScanContext
    ) throws -> [CachedChannelSnapshot] {
        let (sourceID, kind) = (pass.scope.sourceID, pass.scope.kind)
        var state = TitleScanState(seen: initial)
        var page: [CachedChannel] = []
        var inspected = 0
        var chunks = try modelContext.eagerChunks(
            pass.descriptor, chunkSize: Self.titlePageSize, limit: scan.rawScanCap
        )
        rowScan: while let rows = try chunks.next() {
            for row in rows {
                try Task.checkCancellation()
                inspected += 1
                guard inspected <= scan.rawScanCap else { break rowScan }
                // Favoriten stehen schon vorn; Sichtbarkeit und Sperre fallen VOR jeder Kennung.
                if !pass.favorites.resolvedStreamIDs.contains(row.streamID), isVisibleEntry(
                    name: row.name, groupTitle: row.groupTitle, sourceID: sourceID, kind: kind,
                    hiddenKeys: scan.hiddenKeys, streamID: row.streamID, lockFilter: pass.lockFilter
                ) {
                    page.append(row)
                }
                if inspected.isMultiple(of: Self.titlePageSize) {
                    if try takeCards(from: page, into: &state, pass, scan) { return state.cards }
                    page.removeAll(keepingCapacity: true)
                }
            }
        }
        _ = try takeCards(from: page, into: &state, pass, scan)
        return state.cards
    }

    /// Ein Ankerabruf für die Seite, dann je Zeile: ohne Identität eigene Karte, neue Identität Karte, gesehene
    /// Identität übersprungen. `true`, sobald der Deckel (Karten) erreicht ist.
    private func takeCards(
        from page: [CachedChannel], into state: inout TitleScanState, _ pass: TitleChannelPass, _ scan: ScanContext
    ) throws -> Bool {
        guard !page.isEmpty else { return false }
        let (sourceID, kind) = (pass.scope.sourceID, pass.scope.kind)
        let keys = try TitleListAnchors.identities(
            rows: page.map { TitleListAnchors.Row(streamID: $0.streamID, storedTitleKey: $0.titleKey) },
            scope: pass.scope, filter: pass.lockFilter, hiddenKeys: nil, in: modelContext
        )
        for row in page {
            if let key = keys[row.streamID], let identity = TitleListIdentity(
                sourceID: sourceID, kind: kind, titleKey: key
            ), !state.seen.insert(identity).inserted { continue }
            state.cards.append(CachedChannelSnapshot(
                copying: row, sortKey: pass.usesSortTitle ? row.sortTitle : row.name
            ))
            if state.cards.count >= scan.limit { return true }
        }
        return false
    }

    /// Das Ergebnis eines frühen Rückwegs von `search` (zu kurze Anfrage, keine Quelle, `limitPerKind <= 0`). Es
    /// erfüllt denselben Vertrag wie der volle Lauf: In Betriebsart trägt es die Lesemarke (bei leeren Quellen die
    /// leere Menge), sonst kann die Seite ihre Treffer nie leeren.
    func earlyResult(titleMode: TitleListMode?, visibleSourceIDs: [UUID]) throws -> SearchResults {
        guard titleMode != nil else { return .empty }
        return SearchResults(
            live: [], movies: [], series: [], hiddenMark: try hiddenGroupKeys(visibleSourceIDs: Set(visibleSourceIDs))
        )
    }

    // MARK: - M3U-Verzeichnis

    /// Die erste Stempel-Lesung des Verzeichnisses, **vor** den Favoriten: ab hier liegen deren Kennungen im Fenster
    /// „Stempel vorher und nachher“. Ohne Betriebsart `false` ohne Abfrage. Ist das Fenster offen, löst die Eingriffsnaht
    /// `Probe.directoryWindow` genau einmal aus (Test-Eingriff zwischen Stempel und Favoriten-Lesung).
    func bundledDirectoryStampIsCurrent(sourceID: UUID, scan: ScanContext) throws -> Bool {
        guard scan.titleMode?.isGrouping == true,
              try ChannelFetch.hasCurrentSeriesDirectoryTitleKeys(sourceID: sourceID, in: modelContext)
        else { return false }
        TitleListAnchors.Probe.current?.directoryWindow?()
        return true
    }

    /// Verzeichnis-Treffer mit Bündelung über die Kennung der Verzeichniszeile unter dem Verzeichnis-Stempel (keine
    /// Stream-Kennung, kein Anker). Eine leere Kennung bildet nie eine Identität. `nil` heißt „Basisdurchlauf".
    func bundledDirectoryHits(_ pass: TitleDirectoryPass, scan: ScanContext) throws -> [CachedSeriesSnapshot]? {
        let (descriptor, sourceID, usesSortTitle) = (pass.descriptor, pass.sourceID, pass.usesSortTitle)
        let (favorites, lockFilter) = (pass.favorites, pass.lockFilter)
        guard scan.titleMode?.isGrouping == true, pass.stampWasCurrent else { return nil }
        let ordered = favorites.hits.enumerated().sorted { lhs, rhs in
            let order = lhs.element.sortKey.localizedStandardCompare(rhs.element.sortKey)
            return order == .orderedSame ? lhs.offset < rhs.offset : order == .orderedAscending
        }.map(\.element)
        let identities = ordered.map { TitleListIdentity(sourceID: sourceID, kind: .series, titleKey: $0.titleKey) }
        let front = TitleListBundling.keptIndices(of: identities).map { ordered[$0] }
        var seen = Set(identities.compactMap { $0 })
        var hits: [CachedSeriesSnapshot] = []
        var inspected = 0
        try modelContext.forEachRowEagerly(descriptor, chunkSize: Self.titlePageSize, limit: scan.rawScanCap) { row in
            try Task.checkCancellation()
            inspected += 1
            guard inspected <= scan.rawScanCap else { return .stop }
            guard !favorites.resolved.contains(CatalogFavoriteKeys.Series(
                sourceID: sourceID, groupTitle: FavoriteRepository.foldedSeriesGroup(row.groupTitle),
                seriesKey: row.seriesKey
            )) else { return .next }
            guard isVisibleEntry(
                name: row.displayTitle, groupTitle: row.groupTitle, sourceID: sourceID,
                kind: .series, hiddenKeys: scan.hiddenKeys, lockFilter: lockFilter
            ) else { return .next }
            if let identity = TitleListIdentity(sourceID: sourceID, kind: .series, titleKey: row.titleKey),
               !seen.insert(identity).inserted { return .next }
            hits.append(CachedSeriesSnapshot(
                sourceID: sourceID, groupTitle: row.groupTitle, seriesKey: row.seriesKey,
                displayTitle: row.displayTitle, sortKey: usesSortTitle ? row.sortTitle : row.displayTitle,
                logoURL: row.logoURL, episodeCount: row.episodeCount, firstSeenAt: row.firstSeenAt,
                plot: row.plot, titleKey: row.titleKey
            ))
            if hits.count >= scan.limit { return .stop }
            return .next
        }
        guard try ChannelFetch.hasCurrentSeriesDirectoryTitleKeys(sourceID: sourceID, in: modelContext) else {
            return nil
        }
        return front + hits
    }
}

/// Die Haltung des Hauptlaufs: gesehene Identitäten und die bisherigen Karten.
struct TitleScanState {
    var seen: Set<TitleListIdentity>
    var cards: [CachedChannelSnapshot] = []
}
