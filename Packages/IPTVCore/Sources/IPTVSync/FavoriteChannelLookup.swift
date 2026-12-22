import Foundation
import SwiftData
import IPTVModels

/// Quellübergreifender Favoriten-Join (B-428) für den globalen „Favoriten"-Einstieg der
/// Gruppen-Navigation: liest die (naturgemäß kleine) `FavoriteChannel`-Menge EINES Kinds im
/// Profil-Scope und löst jeden Treffer als Punkt-Lookup gegen den Kanal-Cache — bedient vom
/// `streamID`-Index (B-430/PR #51). Reihenfolge folgt den Favoriten (`addedAt` absteigend,
/// „zuletzt favorisiert zuerst"), fehlende Cache-Treffer (Quelle gelöscht, Cache noch nicht
/// gefüllt) fallen still raus — der Einstieg heilt sich beim nächsten Refresh selbst.
extension ChannelCacheRepository {
    /// Obergrenze rein defensiv: Favoriten sind Nutzer-Auswahl (Dutzende, nicht Tausende) —
    /// der Deckel schützt nur vor pathologischen Sync-Zuständen. Er greift auf die EMITTIERTEN
    /// Snapshots, NICHT auf den Roh-Fetch: ein Vorab-Limit würde
    /// bei vielen neueren Waisen/Duplikaten gültige ältere Favoriten nie mehr betrachten.
    public static let favoriteLookupCap = 500

    public func favoriteChannelRecordIDs(
        kind: ChannelKind, sourceIDs: [UUID]
    ) throws -> [UUID] {
        guard !sourceIDs.isEmpty else { return [] }
        let kindRaw = kind.rawValue
        var descriptor = FetchDescriptor<FavoriteChannel>(
            predicate: #Predicate<FavoriteChannel> { $0.kindRawValue == kindRaw }
        )
        descriptor.includePendingChanges = false
        let visible = Set(sourceIDs)
        return try modelContext.fetch(descriptor).compactMap { favorite in
            guard let sourceID = favorite.sourceID, visible.contains(sourceID) else { return nil }
            return favorite.id
        }
    }

    public func favoriteChannelSnapshots(
        kind: ChannelKind, sourceIDs: [UUID]
    ) throws -> [CachedChannelSnapshot] {
        guard !sourceIDs.isEmpty else { return [] }
        let orderedKeys = try orderedFavoriteKeys(kind: kind, sourceIDs: sourceIDs)

        return favoriteSnapshots(orderedKeys) { resolveFavoriteBlock($0, kind: kind) }
    }

    /// **Der Basis-Rückfall der Gruppenlesung** (B-908 G1b): dieselben Karten, Filter, Sortierung und Deckel wie
    /// `favoriteChannelSnapshots(kind:sourceIDs:locks:)`, aber mit den Schlüsseln der bereits erfassten Favoriten-Tabelle (eine Quelle),
    /// ohne sie ein zweites Mal zu lesen.
    func favoriteChannelSnapshots(
        keys: [FavoriteLookupKey], kind: ChannelKind, sourceID: UUID, locks: ContentLockSnapshot
    ) throws -> [CachedChannelSnapshot] {
        guard locks.isEnforcing else { return favoriteSnapshots(keys) { resolveFavoriteBlock($0, kind: kind) } }
        return try lockedFavoriteChannels(keys: keys, sourceID: sourceID, kind: kind, locks: locks, generationReader: nil)
    }

    /// **Die Chunk-und-stop-Schleife der Favoriten-Leser, einmal** (B-472; B-908 P6-3a): Die
    /// geordneten Schlüssel werden BLOCKWEISE (je `favoriteLookupCap`) aufgelöst und die Schleife bricht ab, sobald der
    /// Anzeige-Deckel gefüllt ist. Der Auflöser `resolve` unterscheidet die Leser: ohne Sperre eigene Klammer
    /// (`resolveFavoriteBlock(_:kind:)`), unter Sperre das Urteil der Klammer des Aufrufers
    /// (`resolveLockedFavorites`), ohne Sperre in der Klammer des Aufrufers (`resolveUnlockedFavorites`).
    ///
    /// Das hält die beiden Eigenschaften zusammen, die vorher in Spannung standen:
    ///  • DB-Arbeit gedeckelt — die frühere Punkt-Schleife stoppte nach `cap` Emissionen; der reine Batch-Umbau lud
    ///    dagegen ALLE Favoriten, BEVOR der Cap griff, und materialisierte im pathologischen Zustand tausende Zeilen
    ///    nur, um sie zu verwerfen;
    ///  • Cap NACH dem Auflösen (PR #52): Waisen im vorderen Block verdrängen keine gültigen älteren Favoriten — ein
    ///    noch nicht voller Deckel lädt schlicht den nächsten Block.
    /// Normalfall (Dutzende Favoriten): EIN Block = eine Batch-Abfrage je sichtbarer Quelle.
    private func favoriteSnapshots(
        _ orderedKeys: [FavoriteLookupKey],
        resolve: (ArraySlice<FavoriteLookupKey>) throws -> [FavoriteLookupKey: CachedChannel]
    ) rethrows -> [CachedChannelSnapshot] {
        try favoriteRows(orderedKeys, resolve: resolve).map { CachedChannelSnapshot(copying: $0) }
    }

    /// Dieselbe Schleife **ohne Karten** (B-908 G1b): die aufgelösten Zeilen selbst, für Leser, die erst nach ihrer Faltung entscheiden, für
    /// welche Plätze eine Karte entsteht. Die Zeilen gehören zum Kontext des Aufrufers und gelten nur in seiner Klammer.
    private func favoriteRows(
        _ orderedKeys: [FavoriteLookupKey],
        resolve: (ArraySlice<FavoriteLookupKey>) throws -> [FavoriteLookupKey: CachedChannel]
    ) rethrows -> [CachedChannel] {
        var rows: [CachedChannel] = []
        rows.reserveCapacity(min(orderedKeys.count, Self.favoriteLookupCap))
        var start = 0
        while start < orderedKeys.count, rows.count < Self.favoriteLookupCap {
            let block = orderedKeys[start..<min(start + Self.favoriteLookupCap, orderedKeys.count)]
            let channelsByKey = try resolve(block)
            for key in block {
                guard rows.count < Self.favoriteLookupCap else { break }
                guard let channel = channelsByKey[key] else { continue }
                rows.append(channel)
            }
            start += Self.favoriteLookupCap
        }
        return rows
    }

    /// Die Favoriten eines Kinds über die Quellen, **mit Sperr-Urteil**: Ohne greifende Sperre
    /// (`.off`, `.unlocked`) genau `favoriteChannelSnapshots(kind:sourceIDs:)` — dieselben Abfragen,
    /// keine zusätzliche. Unter greifender Sperre je Quelle `lockedFavoriteChannels` (Urteil in der
    /// Klammer der Zeilen; die Reihenfolge „zuletzt favorisiert zuerst" gilt dann je Quelle — die
    /// App liest ohnehin nur die eine aktive Quelle).
    public func favoriteChannelSnapshots(
        kind: ChannelKind, sourceIDs: [UUID], locks: ContentLockSnapshot
    ) throws -> [CachedChannelSnapshot] {
        guard locks.isEnforcing else { return try favoriteChannelSnapshots(kind: kind, sourceIDs: sourceIDs) }
        var result: [CachedChannelSnapshot] = []
        for sourceID in Set(sourceIDs).sorted(by: { $0.uuidString < $1.uuidString }) {
            result += try lockedFavoriteChannels(sourceID: sourceID, kinds: [kind], locks: locks)
        }
        return result
    }

    /// **Favoriten EINER Quelle, gefiltert in der Klammer** (B-876 PR 7a, Schicht B): Die Zeilen und
    /// das Sperr-Urteil stammen je Art aus derselben Konsistenz-Klammer und derselben Generation.
    /// Ein Favorit, der nach einem Import in einer gesperrten (oder neu erkannten) Kategorie steht,
    /// fehlt — ohne dass irgendwo eine Ausschlussmenge herumliegt, die noch zur alten Generation gehört.
    ///
    /// **Ein Eintrag fehlt, sobald EINE seiner Zeilen gesperrt ist** (wie `ContentLockResolver`):
    /// dieselbe Kennung kann bei M3U-Dubletten in mehreren Gruppen stehen. Reihenfolge und Deckel
    /// wie `favoriteChannelSnapshots`. „Alles gesperrt" liest nichts und liefert leer; ein Lesefehler
    /// wirft (der Aufrufer zeigt dann nichts).
    public func lockedFavoriteChannels(
        sourceID: UUID, kinds: [ChannelKind], locks: ContentLockSnapshot
    ) throws -> [CachedChannelSnapshot] {
        try lockedFavoriteChannels(sourceID: sourceID, kinds: kinds, locks: locks, generationReader: nil)
    }

    /// Mit einspritzbarer Marker-Lesung (Testnaht, s. `ChannelFetch.readConsistently`).
    func lockedFavoriteChannels(
        sourceID: UUID, kinds: [ChannelKind], locks: ContentLockSnapshot,
        generationReader: ChannelFetch.GenerationReader?
    ) throws -> [CachedChannelSnapshot] {
        if case .lockEverything = locks { return [] }
        var result: [CachedChannelSnapshot] = []
        for kind in kinds {
            result += try lockedFavoriteChannels(
                keys: try orderedFavoriteKeys(kind: kind, sourceIDs: [sourceID]), sourceID: sourceID, kind: kind, locks: locks,
                generationReader: generationReader
            )
        }
        return result
    }

    /// Die sperrbewussten Karten zu bereits bestimmten Schlüsseln, in einer Klammer (leer, wenn „alles gesperrt“ oder keine Schlüssel).
    private func lockedFavoriteChannels(
        keys: [FavoriteLookupKey], sourceID: UUID, kind: ChannelKind, locks: ContentLockSnapshot,
        generationReader: ChannelFetch.GenerationReader?
    ) throws -> [CachedChannelSnapshot] {
        if case .lockEverything = locks { return [] }
        guard !keys.isEmpty else { return [] }
        let read = LockedRead(sourceID: sourceID, kind: kind, locks: locks, generationReader: generationReader)
        return try read.run(in: modelContext) { generation, filter in
            try resolveLockedFavorites(
                keys, scope: ChannelFetch.Scope(sourceID: sourceID, kind: kind, activeGeneration: generation), filter: filter
            )
        }
    }

    /// Wie die Chunk-und-stop-Schleife von `favoriteChannelSnapshots`, aber innerhalb einer offenen
    /// Klammer, mit dem Urteil dieser Klammer und mit geworfenen Lesefehlern.
    func resolveLockedFavorites(
        _ orderedKeys: [FavoriteLookupKey], scope: ChannelFetch.Scope, filter: GenerationLockFilter
    ) throws -> [CachedChannelSnapshot] {
        try resolveLockedFavoriteRows(orderedKeys, scope: scope, filter: filter).map { CachedChannelSnapshot(copying: $0) }
    }

    /// Dasselbe ohne Karten (B-908 G1b): die Zeilen, die der Filter der Klammer zeigt.
    func resolveLockedFavoriteRows(
        _ orderedKeys: [FavoriteLookupKey], scope: ChannelFetch.Scope, filter: GenerationLockFilter
    ) throws -> [CachedChannel] {
        try favoriteRows(orderedKeys) { block in
            let allowed = try lockedAllowedFirstRows(block, scope: scope, filter: filter)
            return block.reduce(into: [:]) { result, key in
                if let first = allowed[key.streamID] { result[key] = first }
            }
        }
    }

    /// **Die Sperr-Regel der Favoriten an einer Stelle:** je Kennung des Blocks die erste Zeile —
    /// aber nur, wenn **alle** Zeilen dieser Kennung (auch die in anderen Gruppen) vom Filter
    /// erlaubt sind. Eine Kennung mit einer gesperrten Zeile fehlt.
    private func lockedAllowedFirstRows(
        _ block: ArraySlice<FavoriteLookupKey>, scope: ChannelFetch.Scope, filter: GenerationLockFilter
    ) throws -> [String: CachedChannel] {
        var rowsByStreamID: [String: [CachedChannel]] = [:]
        for row in try CachedChannelLookup.channelsThrowing(
            in: modelContext, uniqueStreamIDs: Array(Set(block.map(\.streamID))), scope: scope
        ) {
            rowsByStreamID[row.streamID, default: []].append(row)
        }
        var allowed: [String: CachedChannel] = [:]
        for (streamID, rows) in rowsByStreamID {
            guard let first = rows.first,
                  rows.allSatisfy({ filter.allows(streamID: $0.streamID, groupTitle: $0.groupTitle) })
            else { continue }
            allowed[streamID] = first
        }
        return allowed
    }

    // MARK: - Favoriten einer Live-Gruppe (B-903)

    /// **Die Favoriten EINER Live-Gruppe in der gewählten Reihenfolge** (B-903, tvOS-★-Chip). Sie
    /// folgen derselben Ordnung wie `liveChannelPage(order:)` — bei jedem Sortierwechsel sieht der
    /// Chip dieselbe Reihenfolge wie die Liste.
    ///
    /// Alles in **einer** Konsistenz-Klammer (ohne greifende Sperre `ChannelFetch.readConsistently`,
    /// mit Sperre `LockedRead.run`):
    /// 1. die erlaubten Favoriten-Kennungen der Quelle (mit Sperre nach der Regel „fehlt, sobald
    ///    EINE Zeile derselben Kennung gesperrt ist", geteilt mit `lockedFavoriteChannels`);
    /// 2. die Zeilen DIESER Gruppe DB-seitig, mit demselben Gruppenprädikat und denselben
    ///    Deskriptoren wie die Seite, blockweise je 500 Kennungen, gedeckelt auf 500 Treffer;
    /// 3. je Kennung nur die erste Zeile (Dubletten in derselben Gruppe einmal).
    ///
    /// Ein leerer Gruppentitel wird wie in der Zählung auf `nil` gefaltet. „Alles gesperrt" und
    /// eine gesperrte Gruppe liefern leer; ein Lesefehler wirft.
    public func liveGroupFavorites(
        sourceID: UUID, groupTitle: String?, order: LiveChannelSortOrder, locks: ContentLockSnapshot
    ) throws -> [CachedChannelSnapshot] {
        if case .lockEverything = locks { return [] }
        let groupTitle = Self.foldEmptyGroupTitle(groupTitle)
        let orderedKeys = try orderedFavoriteKeys(kind: .live, sourceIDs: [sourceID])
        guard !orderedKeys.isEmpty else { return [] }
        guard locks.isEnforcing else {
            let streamIDs = orderedKeys.map(\.streamID)
            return try ChannelFetch.readConsistently(
                sourceID: sourceID, kind: .live, in: modelContext
            ) { generation in
                try liveGroupFavoriteRows(
                    streamIDs: streamIDs, groupTitle: groupTitle, order: order,
                    scope: ChannelFetch.Scope(sourceID: sourceID, kind: .live, activeGeneration: generation)
                )
            }
        }
        return try LockedRead(sourceID: sourceID, kind: .live, locks: locks).run(
            in: modelContext
        ) { generation, filter in
            guard filter.allows(groupTitle: groupTitle) else { return [] }
            let scope = ChannelFetch.Scope(sourceID: sourceID, kind: .live, activeGeneration: generation)
            var allowed: [String] = []
            var start = 0
            while start < orderedKeys.count {
                let block = orderedKeys[start..<min(start + Self.favoriteLookupCap, orderedKeys.count)]
                let rows = try lockedAllowedFirstRows(block, scope: scope, filter: filter)
                allowed += block.map(\.streamID).filter { rows[$0] != nil }
                start += Self.favoriteLookupCap
            }
            return try liveGroupFavoriteRows(
                streamIDs: allowed, groupTitle: groupTitle, order: order, scope: scope
            )
        }
    }

    /// Schritt 2 und 3 von `liveGroupFavorites`, innerhalb der offenen Klammer.
    private func liveGroupFavoriteRows(
        streamIDs: [String], groupTitle: String?, order: LiveChannelSortOrder, scope: ChannelFetch.Scope
    ) throws -> [CachedChannelSnapshot] {
        guard !streamIDs.isEmpty else { return [] }
        let (usesSortTitle, usesChannelNumbers) = try ChannelFetch.sortFlags(
            sourceID: scope.sourceID, kind: .live, in: modelContext
        )
        // Derselbe vollständige Deskriptorsatz wie die Seite — für die Abfrage UND das Zusammenführen.
        let sort = ChannelCacheRepository.liveSortDescriptors(
            for: order, usesSortTitle: usesSortTitle, usesChannelNumbers: usesChannelNumbers
        )
        // Entdoppelt wird beim Lesen: Jede Kennung gehört zu genau einem Block,
        // und die erste Zeile einer Kennung in der sortierten Folge ist ihre beste. Ein Block endet,
        // sobald jede gesuchte Kennung gefunden ist oder ein Fenster unvoll bleibt; danach behält das
        // Gesamtergebnis nur die besten `favoriteLookupCap` Kandidaten. Dubletten verdrängen so keine
        // eindeutige Kennung, und im Speicher liegen höchstens ein Fenster, ein Block und der Deckel.
        var best: [CachedChannel] = []
        var seen = Set<String>()
        var start = 0
        while start < streamIDs.count {
            let chunk = Array(streamIDs[start..<min(start + Self.favoriteLookupCap, streamIDs.count)])
            var blockRows: [CachedChannel] = []
            var offset = 0
            while true {
                let window = try modelContext.fetch(ChannelFetch.liveGroupFavorites(
                    scope: scope, groupTitle: groupTitle, streamIDs: chunk, sort: sort,
                    page: ChannelFetch.Page(limit: Self.favoriteLookupCap, offset: offset)
                ))
                for row in window where seen.insert(row.streamID).inserted {
                    blockRows.append(row)
                }
                guard window.count == Self.favoriteLookupCap, blockRows.count < chunk.count else { break }
                offset += window.count
            }
            if best.isEmpty {
                best = blockRows
            } else if !blockRows.isEmpty {
                // Mehrere Blöcke (pathologisch viele Favoriten): je Block geordnet, gemeinsam ordnet
                // derselbe Deskriptorsatz im Speicher — über höchstens Deckel plus einen Block.
                best += blockRows
                best.sort(using: sort)
            }
            if best.count > Self.favoriteLookupCap { best.removeSubrange(Self.favoriteLookupCap...) }
            start += Self.favoriteLookupCap
        }
        let snapshots = best.map {
            CachedChannelSnapshot(copying: $0, sortKey: usesSortTitle ? $0.sortTitle : $0.name)
        }
        return snapshots
    }

    /// Die sichtbaren Favoriten eines Kinds in Reihenfolge (addedAt absteigend), je Kombination
    /// einmal. Die Favoriten-Tabelle hängt an keiner Katalog-Generation.
    func orderedFavoriteKeys(kind: ChannelKind, sourceIDs: [UUID]) throws -> [FavoriteLookupKey] {
        let kindRaw = kind.rawValue
        var favoritesDescriptor = FetchDescriptor<FavoriteChannel>(
            predicate: #Predicate<FavoriteChannel> {
                $0.kindRawValue == kindRaw
            },
            sortBy: [SortDescriptor(\FavoriteChannel.addedAt, order: .reverse)]
        )
        favoritesDescriptor.includePendingChanges = false
        let favorites = try modelContext.fetch(favoritesDescriptor)

        // Sichtbare Favoriten in Reihenfolge (addedAt absteigend) deduplizieren — quellen-gemischt.
        // CloudKit kann Favoriten-Duplikate erzeugen (Repository ist schreibseitig
        // duplikat-tolerant, PR #24) — die Anzeige zeigt jede Kombination genau einmal.
        let visible = Set(sourceIDs)
        var seen = Set<FavoriteLookupKey>()
        var orderedKeys: [FavoriteLookupKey] = []
        for favorite in favorites {
            guard let sourceID = favorite.sourceID, visible.contains(sourceID) else { continue }
            let key = FavoriteLookupKey(streamID: favorite.channelStreamID, sourceID: sourceID)
            guard seen.insert(key).inserted else { continue }
            orderedKeys.append(key)
        }
        return orderedKeys
    }

    /// Löst EINEN Favoriten-Block gegen den Kanal-Cache auf: nach Quelle gruppieren → je Quelle
    /// EINE Batch-Abfrage (`CachedChannelLookup`); erste Zeile je Schlüssel gewinnt, exakt wie das
    /// frühere `fetchLimit 1` („erster Treffer"). Ausgelagert aus `favoriteChannelSnapshots`, damit
    /// dessen Chunk-und-stop-Schleife unter der Komplexitäts-Schwelle bleibt.
    private func resolveFavoriteBlock(
        _ block: ArraySlice<FavoriteLookupKey>, kind: ChannelKind
    ) -> [FavoriteLookupKey: CachedChannel] {
        var streamIDsBySource: [UUID: [String]] = [:]
        for key in block {
            streamIDsBySource[key.sourceID, default: []].append(key.streamID)
        }
        var channelsByKey: [FavoriteLookupKey: CachedChannel] = [:]
        for (sourceID, streamIDs) in streamIDsBySource {
            // Die Fassung ohne Sperr-Urteil (nur ohne greifende Sperre; mit Sperre `lockedFavoriteChannels`).
            for channel in (try? CachedChannelLookup.channels(
                in: modelContext, streamIDs: streamIDs, sourceID: sourceID, kind: kind, locks: .off
            )) ?? [] {
                let mapKey = FavoriteLookupKey(streamID: channel.streamID, sourceID: sourceID)
                if channelsByKey[mapKey] == nil { channelsByKey[mapKey] = channel }
            }
        }
        return channelsByKey
    }

    /// **Der Block-Auflöser ohne greifende Sperre in der Klammer des Aufrufers** (B-908 P6-3a): wie
    /// `resolveFavoriteBlock(_:kind:)`, aber ohne eigene Klammer und **ohne `try?`**. Die Zeilen kommen mit der Generation
    /// des Aufrufers (`scope`), und ein Lesefehler wirft: Ein verschluckter Fehler sähe wie „Zeile nicht gelistet“ aus,
    /// eine verschachtelte Klammer wäre eine zweite Erfassung. `resolveFavoriteBlock(_:kind:)` bleibt für die bestehenden
    /// Aufrufer unverändert. `fetch` ist die Prüfnaht für einen eingespielten Lesefehler.
    ///
    /// **Die Quelle steckt im Scope, nicht in den Eingaben:** Der Auflöser nimmt nur Stream-Kennungen, die Abfrage läuft
    /// in `scope.sourceID`, und jeder Ergebnisschlüssel trägt diese Quelle. Ein Schlüssel einer anderen Quelle lässt sich
    /// gar nicht übergeben (kein Absturz im Release, keine Falschzuordnung); wer Schlüssel hat, filtert sie vorher auf die
    /// Quelle (`resolveUnlockedFavorites`).
    func resolveFavoriteBlockInCallerBracket(
        _ streamIDs: [String], scope: ChannelFetch.Scope,
        fetch: (@Sendable (FetchDescriptor<CachedChannel>) throws -> [CachedChannel])? = nil
    ) throws -> [FavoriteLookupKey: CachedChannel] {
        var channelsByKey: [FavoriteLookupKey: CachedChannel] = [:]
        for row in try CachedChannelLookup.channelsThrowing(
            in: modelContext, uniqueStreamIDs: Array(Set(streamIDs)), scope: scope, fetch: fetch
        ) {
            let key = FavoriteLookupKey(streamID: row.streamID, sourceID: scope.sourceID)
            if channelsByKey[key] == nil { channelsByKey[key] = row }
        }
        return channelsByKey
    }

    /// Das Gegenstück zu `resolveLockedFavorites` ohne greifende Sperre: dieselbe Schleife und derselbe Deckel
    /// (`favoriteSnapshots`), mit `resolveFavoriteBlockInCallerBracket` in der Klammer des Aufrufers.
    func resolveUnlockedFavorites(
        _ orderedKeys: [FavoriteLookupKey], scope: ChannelFetch.Scope,
        fetch: (@Sendable (FetchDescriptor<CachedChannel>) throws -> [CachedChannel])? = nil
    ) throws -> [CachedChannelSnapshot] {
        try resolveUnlockedFavoriteRows(orderedKeys, scope: scope, fetch: fetch).map { CachedChannelSnapshot(copying: $0) }
    }

    /// Dasselbe ohne Karten (B-908 G1b).
    func resolveUnlockedFavoriteRows(
        _ orderedKeys: [FavoriteLookupKey], scope: ChannelFetch.Scope,
        fetch: (@Sendable (FetchDescriptor<CachedChannel>) throws -> [CachedChannel])? = nil
    ) throws -> [CachedChannel] {
        try favoriteRows(orderedKeys) { block in
            // Nur Schlüssel der Quelle des Scopes: Fremde fänden ohnehin keine Zeile und fallen still heraus.
            let own = block.filter { $0.sourceID == scope.sourceID }.map(\.streamID)
            return try resolveFavoriteBlockInCallerBracket(own, scope: scope, fetch: fetch)
        }
    }
}

/// Dedup-Schlüssel des Favoriten-Joins — `kind` steckt bereits im Abfrage-Scope.
struct FavoriteLookupKey: Hashable {
    let streamID: String
    let sourceID: UUID
}
