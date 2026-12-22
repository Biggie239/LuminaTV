import Foundation
import SwiftData
import IPTVModels

/// **Genau eine Katalogzeile** (B-908 G1a, Plan §30.r.2.1): die Vertreterzeile einer Kennung als Wert, nicht nur ihre
/// Stream-Kennung. Dieselbe Stream-Kennung kann in einer anderen Generation oder in mehreren Gruppen stehen; erst alle Felder
/// zusammen bezeichnen **die** Zeile, die der Beweis meint.
public struct CatalogRowKey: Hashable, Sendable {
    public let sourceID: UUID
    public let kind: ChannelKind
    public let generation: UUID?
    public let streamID: String
    /// Gefaltet: ein leerer Gruppentitel ist derselbe Eimer wie `nil`.
    public let groupTitle: String?
    public let importOrder: Int
    public let titleKey: String
}

/// Was der Katalog über **eine Titelkennung** beweist (Plan §30.r.3).
enum TitleKeyProof: Sendable, Equatable {
    /// Bewiesen vorhanden: die erste freie, gelistete Fassung in Playlist-Ordnung, als Zeilenwert und als Schnappschuss der Karte.
    case present(CatalogRowKey, CachedChannelSnapshot)
    /// Bewiesen nicht vorhanden: keine freie, gelistete Fassung (innerhalb `versionCap` und `scanCap`, wie der Einzelweg).
    case absent
    /// Nicht entschieden: der Block war abgeschnitten, und vor dem Horizont steht keine Antwort. **Nur Zwischenstand von `scan`** —
    /// das Ergebnis von `scan` enthält ihn nie; die Kennung geht auf den Einzelweg.
    case unproven
}

/// Derselbe Beweisstatus **ohne Karte** (B-908 G1b): die bewiesene Zeile selbst. Sie gehört zum Kontext des Aufrufers und gilt nur in
/// seiner Klammer; die Karte (`CachedChannelSnapshot`) entsteht erst, wenn feststeht, für welche Plätze eine gebraucht wird.
enum TitleKeyRowProof {
    case present(CatalogRowKey, CachedChannel)
    case absent
    case unproven
}

/// **Die eine Rechnung „erste freie, gelistete Fassung je Kennung“** (B-908 G1a, Plan §30.r.3): für viele Kennungen in Blöcken zu 50
/// (`ChannelFetch.rowsByTitleKeys`), die Anker in **Runden** über alle offenen Kennungen (`TitleAnchorCatalog.resolve`, ein Abruf je
/// 50 Stream-Kennungen). Sie liefert je Kennung genau das, was der Einzelaufruf von `readDeck(…).versions.first` liefern würde
/// (Maßstab, Vertrag GL13/GV8): Zeilen der Kennung in Playlist-Ordnung, sichtbar (`TitleVersionLookup.isVisible`, Filter der Klammer),
/// je Stream-Kennung einmal, höchstens `versionCap` sichtbare aus höchstens `scanCap` gelesenen Zeilen; die erste, deren Anker
/// streng frei **und** mit genau dieser Kennung eindeutig ist.
///
/// **Beweisstatus.** Aus einem nicht abgeschnittenen Block ist jede Kennung `present` oder `absent`. Aus einem abgeschnittenen Block
/// ist sie `present`, wenn ihre erste freie Fassung **strikt vor der letzten gelieferten Zeile** in Store-Ordnung liegt (Position,
/// Kennung, Gruppe; alle früheren Zeilen sind dann gelesen), sonst `unproven` — nie `absent` aus einem abgeschnittenen Block,
/// auch nicht bei voller Fassungsliste (`versionCap`, `scanCap`). Alle `unproven` gehen auf den **Einzelweg** (die Seiten der Kennung
/// wie `TitleVersionLookup`, dann die Anker einzeln), höchstens `TitleGoneBudget.singlePathCap` je Lesung; mehr oder ein verbrauchtes Budget werfen `TitleGoneBudget.Exceeded`.
///
/// Läuft in der Klammer des Aufrufers (Generation und Filter stammen aus ihr) und hält nichts zwischen zwei Aufrufen.
enum TitleFreeVersionScan {
    /// Kennungen je Block (wie `TitleAnchorCatalog.chunkSize`).
    static let blockSize = TitleAnchorCatalog.chunkSize
    /// Zeilenlimit je Block. Zwei volle Kennungen (`scanCap`) passen hinein; ein Block, der es sprengt, ist ein Dublettenhaufen und
    /// schickt nur die Kennungen ohne Antwort vor dem Horizont auf den Einzelweg.
    static let blockRowLimit = 2 * TitleVersionLookup.scanCap

    /// Das wirksame Zeilenlimit eines Blocks: im Release `blockRowLimit`; ein Test verkleinert es (nur Debug, Task-Local), um den Einzelweg
    /// ohne riesigen Bestand zu erzwingen.
    static var effectiveRowLimit: Int {
        #if DEBUG
        rowLimitOverride ?? blockRowLimit
        #else
        blockRowLimit
        #endif
    }

    #if DEBUG
    @TaskLocal static var rowLimitOverride: Int?
    #endif

    static func scan( // swiftlint:disable:this function_parameter_count
        keys: [String], scope: ChannelFetch.Scope, filter: GenerationLockFilter, hiddenKeys: Set<HiddenGroupKey>,
        budget: inout TitleGoneBudget, rowLimit: Int = effectiveRowLimit, in context: ModelContext
    ) throws -> [String: TitleKeyProof] {
        try scanRows(
            keys: keys, scope: scope, filter: filter, hiddenKeys: hiddenKeys, budget: &budget, rowLimit: rowLimit, in: context
        ).mapValues { proof -> TitleKeyProof in
            switch proof {
            case .present(let key, let row):
                CardBuildProbe.noteBuilt()
                return .present(key, CachedChannelSnapshot(copying: row))
            case .absent: return .absent
            case .unproven: return .unproven
            }
        }
    }

    /// Dieselbe Rechnung **ohne Karten**: Die Gruppenlesung faltet mit den Zeilenwerten und baut Karten erst für die gewählten Plätze.
    static func scanRows( // swiftlint:disable:this function_parameter_count
        keys: [String], scope: ChannelFetch.Scope, filter: GenerationLockFilter, hiddenKeys: Set<HiddenGroupKey>,
        budget: inout TitleGoneBudget, rowLimit: Int = effectiveRowLimit, in context: ModelContext
    ) throws -> [String: TitleKeyRowProof] {
        var seen = Set<String>()
        let wanted = keys.filter { !$0.isEmpty && seen.insert($0).inserted }
        let visibility = Visibility(scope: scope, filter: filter, hiddenKeys: hiddenKeys)
        var pending: [String: Pending] = [:]
        var index = 0
        while index < wanted.count {
            try Task.checkCancellation()
            let chunk = Array(wanted[index..<min(index + blockSize, wanted.count)])
            index += blockSize
            try budget.charge(.versionBlock)
            TitleFavoriteGoneRead.note(.versionBlock)
            try TitleFavoriteGoneRead.failIfRequested(.versionBlock)
            let block = try ChannelFetch.rowsByTitleKeys(chunk: chunk, scope: scope, rowLimit: rowLimit, fetch: { try context.fetch($0) })
            let byKey = Dictionary(grouping: block.rows, by: \.titleKey)
            for key in chunk {
                TitleFavoriteGoneRead.note(.versionKey)
                var candidates = Candidates()
                candidates.consume(byKey[key] ?? [], visibility)
                // Aus einem abgeschnittenen Block beweist nur eine freie Fassung strikt vor dem Horizont (Plan §30.r.3 Regel 3): auch eine
                // volle Fassungsliste (`isFull`) entscheidet dort nichts, weil Zeilen gleicher Stelle am Horizont fehlen könnten.
                pending[key] = Pending(candidates: candidates, settled: !block.truncated, horizon: block.horizon)
            }
        }
        var proofs = try anchorRounds(wanted: wanted, pending: pending, visibility: visibility, budget: &budget, in: context)
        for key in wanted {
            guard case .unproven? = proofs[key] else { continue }
            proofs[key] = try singlePath(key, visibility: visibility, budget: &budget, in: context)
        }
        return proofs
    }

    // MARK: - Verzeichnisform

    /// **Die erste sichtbare Verzeichniszeile je Kennung** (M3U-Serie), dieselbe Rechnung wie `TitleVersionLookup.directoryRows(…).first`:
    /// Die Fassungen sind die Verzeichniszeilen der Kennung in Playlist-Ordnung (Anker-Auflösung gibt es hier nicht). Blöcke zu 50 über
    /// `SeriesFetch.byTitleKeys` (Index `[sourceID, titleKey]`, Messung G1a: tragend); derselbe Beweisstatus wie `scan`: ein
    /// abgeschnittener Block beweist nur, was vor seinem Horizont liegt, der Rest geht auf den Einzelweg (`TitleVersionLookup.directoryRows`).
    static func scanDirectories( // swiftlint:disable:this function_parameter_count
        keys: [String], scope: SeriesFetch.Scope, filter: GenerationLockFilter, hiddenKeys: Set<HiddenGroupKey>,
        budget: inout TitleGoneBudget, rowLimit: Int = effectiveRowLimit, in context: ModelContext
    ) throws -> [String: CachedSeriesSnapshot] {
        try scanDirectoryRows(
            keys: keys, scope: scope, filter: filter, hiddenKeys: hiddenKeys, budget: &budget, rowLimit: rowLimit, in: context
        ).mapValues(snapshot)
    }

    /// Dieselbe Rechnung **ohne Karten** (die Verzeichniszeile selbst).
    static func scanDirectoryRows( // swiftlint:disable:this function_parameter_count
        keys: [String], scope: SeriesFetch.Scope, filter: GenerationLockFilter, hiddenKeys: Set<HiddenGroupKey>,
        budget: inout TitleGoneBudget, rowLimit: Int = effectiveRowLimit, in context: ModelContext
    ) throws -> [String: CachedSeries] {
        var seen = Set<String>()
        let wanted = keys.filter { !$0.isEmpty && seen.insert($0).inserted }
        func isVisible(_ row: CachedSeries) -> Bool {
            TitleVersionLookup.isVisible(
                name: row.displayTitle, groupTitle: row.groupTitle, sourceID: scope.sourceID, kind: .series, hiddenKeys: hiddenKeys
            ) && filter.allows(groupTitle: row.groupTitle.flatMap { $0.isEmpty ? nil : $0 })
        }
        var result: [String: CachedSeries] = [:]
        var unproven: [String] = []
        var index = 0
        while index < wanted.count {
            try Task.checkCancellation()
            let chunk = Array(wanted[index..<min(index + blockSize, wanted.count)])
            index += blockSize
            try budget.charge(.versionBlock)
            TitleFavoriteGoneRead.note(.versionBlock)
            try TitleFavoriteGoneRead.failIfRequested(.versionBlock)
            let rows = try context.fetch(SeriesFetch.byTitleKeys(chunk: chunk, scope: scope, page: SeriesFetch.Page(limit: rowLimit, offset: 0)))
            let truncated = rows.count >= rowLimit
            let horizon = truncated ? rows.last : nil
            let byKey = Dictionary(grouping: rows, by: \.titleKey)
            for key in chunk {
                TitleFavoriteGoneRead.note(.versionKey)
                let ofKey = (byKey[key] ?? []).prefix(TitleVersionLookup.scanCap)
                if let first = ofKey.first(where: isVisible) {
                    // Strikt vor der letzten Zeile in Store-Ordnung (Identität, nicht ein nachgebauter Positionsvergleich).
                    if first === horizon { unproven.append(key) } else { result[key] = first }
                } else if truncated {
                    // Keine sichtbare Zeile vor dem Horizont: aus einem abgeschnittenen Block folgt kein „nicht vorhanden“ (Regel 3).
                    unproven.append(key)
                }
            }
        }
        for key in unproven {
            try budget.beginSinglePathKey()
            // Jede Seite der Kennung wird **vor** ihrem Abruf gebucht (der Hook läuft unmittelbar vor `context.fetch`); wirft eine Seite
            // oder ist das Budget leer, läuft kein weiterer Abruf.
            // Der Existenzbeweis braucht nur die erste sichtbare Zeile (derselbe paginierte Filter wie die Fassungsliste); jede Seite wird
            // **vor** ihrem Abruf gebucht. Die Karte entsteht später, nach der Faltung.
            let listed = try TitleVersionLookup.visibleDirectoryRows(
                in: context, sourceID: scope.sourceID, titleKey: key, generation: scope.activeGeneration, filter: filter,
                hiddenKeys: hiddenKeys, limit: 1, onQuery: {
                    try budget.charge(.singlePath)
                    TitleFavoriteGoneRead.note(.singlePath)
                    try TitleFavoriteGoneRead.failIfRequested(.singlePath)
                }
            )
            if let first = listed.first { result[key] = first }
        }
        return result
    }

    static func snapshot(_ row: CachedSeries) -> CachedSeriesSnapshot {
        CardBuildProbe.noteBuilt()
        return CachedSeriesSnapshot(
            sourceID: row.sourceID, groupTitle: row.groupTitle, seriesKey: row.seriesKey, displayTitle: row.displayTitle,
            sortKey: row.sortTitle, logoURL: row.logoURL, episodeCount: row.episodeCount, firstSeenAt: row.firstSeenAt,
            plot: row.plot, titleKey: row.titleKey
        )
    }

    // MARK: - Runden

    /// Runde n löst für alle noch offenen Kennungen die n-te sichtbare Zeile auf (ein `resolve` über höchstens 50 Stream-Kennungen je
    /// Abruf); die Kennung ist entschieden, sobald ihre Zeile frei und eindeutig ist oder keine weitere sichtbare Zeile kommt.
    private static func anchorRounds(
        wanted: [String], pending: [String: Pending], visibility: Visibility, budget: inout TitleGoneBudget, in context: ModelContext
    ) throws -> [String: TitleKeyRowProof] {
        var proofs: [String: TitleKeyRowProof] = [:]
        var open = wanted
        var anchors: [String: TitleStreamAnchor] = [:]
        var round = 0
        while !open.isEmpty {
            try Task.checkCancellation()
            var asked: [(key: String, row: CachedChannel)] = []
            for key in open {
                guard let entry = pending[key] else { continue }
                if round < entry.candidates.rows.count {
                    asked.append((key, entry.candidates.rows[round]))
                } else {
                    proofs[key] = entry.settled ? .absent : .unproven
                }
            }
            guard !asked.isEmpty else { break }
            let unresolved = Array(Set(asked.map(\.row.streamID)).subtracting(anchors.keys))
            if !unresolved.isEmpty {
                try budget.charge(.anchorRound, count: (unresolved.count + blockSize - 1) / blockSize)
                TitleFavoriteGoneRead.note(.anchorRound)
                try TitleFavoriteGoneRead.failIfRequested(.anchorRound)
                anchors.merge(
                    try TitleAnchorCatalog.resolve(streamIDs: unresolved, scope: visibility.scope, filter: visibility.filter, in: context)
                ) { current, _ in current }
            }
            open = []
            for (key, row) in asked {
                TitleFavoriteGoneRead.note(.anchorResolve)
                guard let anchor = anchors[row.streamID], anchor.isFree, anchor.titleKey == key else { open.append(key); continue }
                // Die letzte Zeile des abgeschnittenen Blocks beweist nichts (Zeilen gleicher Stelle dahinter könnten fehlen); jede Zeile
                // strikt davor in Store-Ordnung (`titleKeyOrder`, mit Gruppe) ist mit allen früheren gelesen.
                proofs[key] = row === pending[key]?.horizon ? .unproven : .present(visibility.rowKey(row, key), row)
            }
            round += 1
        }
        return proofs
    }

    // MARK: - Einzelweg

    /// Der Einzelweg einer unbewiesenen Kennung: die Seiten der Kennung genau wie `TitleVersionLookup.versionRows` (Generation im
    /// Prädikat, Seite 100, `scanCap`), danach die Anker einzeln bis zur ersten freien Fassung. Nie `unproven`.
    private static func singlePath(
        _ key: String, visibility: Visibility, budget: inout TitleGoneBudget, in context: ModelContext
    ) throws -> TitleKeyRowProof {
        try budget.beginSinglePathKey()
        TitleFavoriteGoneRead.note(.singlePath)
        var candidates = Candidates()
        var offset = 0
        while !candidates.isFull, offset < TitleVersionLookup.scanCap {
            try Task.checkCancellation()
            try budget.charge(.singlePath)
            try TitleFavoriteGoneRead.failIfRequested(.singlePath)
            let rows = try context.fetch(ChannelFetch.byTitleKeys(
                chunk: [key], scope: visibility.scope, page: ChannelFetch.Page(limit: TitleVersionLookup.pageSize, offset: offset)
            ))
            candidates.consume(rows, visibility)
            offset += rows.count
            if rows.count < TitleVersionLookup.pageSize { break }
        }
        for row in candidates.rows {
            try Task.checkCancellation()
            try budget.charge(.singlePath)
            TitleFavoriteGoneRead.note(.anchorResolve)
            let anchor = try TitleAnchorCatalog.resolve(
                streamIDs: [row.streamID], scope: visibility.scope, filter: visibility.filter, in: context
            )[row.streamID]
            if let anchor, anchor.isFree, anchor.titleKey == key {
                return .present(visibility.rowKey(row, key), row)
            }
        }
        return .absent
    }

    // MARK: - Bausteine

    /// Die Sicht der Klammer: Geltungsbereich, Filter, ausgeblendete Kategorien.
    private struct Visibility {
        let scope: ChannelFetch.Scope
        let filter: GenerationLockFilter
        let hiddenKeys: Set<HiddenGroupKey>

        func allows(_ row: CachedChannel) -> Bool {
            TitleVersionLookup.isVisible(
                name: row.name, groupTitle: row.groupTitle, sourceID: scope.sourceID, kind: scope.kind, hiddenKeys: hiddenKeys
            ) && filter.allows(streamID: row.streamID, groupTitle: Self.folded(row.groupTitle))
        }

        func rowKey(_ row: CachedChannel, _ key: String) -> CatalogRowKey {
            CatalogRowKey(
                sourceID: scope.sourceID, kind: scope.kind, generation: scope.activeGeneration, streamID: row.streamID,
                groupTitle: Self.folded(row.groupTitle), importOrder: row.importOrder, titleKey: key
            )
        }

        /// Ein leerer Gruppentitel ist derselbe Eimer wie `nil` (wie in `TitleVersionLookup` und `TitleAnchorCatalog`).
        private static func folded(_ groupTitle: String?) -> String? { groupTitle.flatMap { $0.isEmpty ? nil : $0 } }
    }

    /// Die sichtbaren Zeilen **einer** Kennung in Playlist-Ordnung — die Schleife von `TitleVersionLookup.versionRows`: höchstens
    /// `versionCap` sichtbare, aus höchstens `scanCap` gelesenen Zeilen, je Stream-Kennung die erste.
    private struct Candidates {
        private(set) var rows: [CachedChannel] = []
        private var scanned = 0
        private var streamIDs = Set<String>()

        /// Voll heißt: weitere Zeilen können das Ergebnis nicht mehr ändern.
        var isFull: Bool { rows.count >= TitleVersionLookup.versionCap || scanned >= TitleVersionLookup.scanCap }

        mutating func consume(_ chunk: [CachedChannel], _ visibility: Visibility) {
            for row in chunk where !isFull {
                scanned += 1
                guard visibility.allows(row), streamIDs.insert(row.streamID).inserted else { continue }
                rows.append(row)
            }
        }
    }

    /// Was ein Block über eine Kennung weiß.
    private struct Pending {
        let candidates: Candidates
        /// Der Block war **vollständig**: Fehlt die erste freie Fassung in `candidates`, ist die Kennung `absent`. Ein abgeschnittener
        /// Block ist nie `settled`, auch nicht bei voller Fassungsliste; dann gilt nur `present` strikt vor `horizon`.
        let settled: Bool
        /// Die letzte Zeile des abgeschnittenen Blocks (`TitleKeyBlock.horizon`); `nil` bei vollständigem Block.
        let horizon: CachedChannel?
    }
}
