import Foundation
import SwiftData
import IPTVModels

/// Fehler einer Logo-Lesung, die der Aufrufer selbst verursacht (B-904).
public enum EPGIconReadError: Error, Equatable, Sendable {
    /// Mehr Schlüssel in einem Aufruf als `ProgrammeStore.maxIconKeysPerRead`.
    case tooManyKeys(limit: Int, requested: Int)
}

/// Ergebnis einer Logo-Lesung (B-904).
public struct EPGIconRead: Sendable, Equatable {
    /// Die Adresse je Schlüssel — **nur Schlüssel mit Treffer**. Ein Schlüssel ohne Eintrag hat
    /// nachweislich kein Logo (die Lesung ist gelungen); ein Lesefehler wirft stattdessen.
    public let addresses: [EPGIconKey: String]
    /// Die gelesene Generation je Quelle (`nil` = die Quelle hat noch nie umgeschwenkt). Daran
    /// erkennt der Abnehmer einen stillen Umschwenk, auch ohne Signal. Gemeint ist der eigene
    /// Bestand der Playlist; der Eintrag fehlt nur, wenn die Lesung dieser Quelle nicht gelang.
    public let generations: [UUID: UUID?]
    /// Wie viele Datenbankabfragen diese Lesung gebraucht hat (Mengenabfragen plus
    /// Namensrückfall) — für die Messkriterien (Plan A8), nie für die Anzeige.
    public let queryCount: Int
    /// **Die Lesefassung je Quelle (Playlist)** (B-905, Plan §12): Die Logos dieser Quelle wurden
    /// gegen genau diese Fassung gelesen; die erste Quelle der Lesereihenfolge mit Logo gewinnt.
    public let versions: [UUID: EPGReadVersion]

    init(
        addresses: [EPGIconKey: String], generations: [UUID: UUID?], queryCount: Int,
        versions: [UUID: EPGReadVersion] = [:]
    ) {
        self.addresses = addresses
        self.generations = generations
        self.queryCount = queryCount
        self.versions = versions
    }
}

extension ProgrammeStore {
    /// Mehr Schlüssel nimmt eine Lesung nicht an — der Deckel ist eine Vorgabe an den Aufrufer
    /// (`EPGIconBatchReader` bündelt entsprechend), keine stille Kürzung.
    public static let maxIconKeysPerRead = 64

    /// **Die Senderlogos zu bis zu 64 Schlüsseln** (B-904, Plan §2.4).
    ///
    /// - **Je Quelle eine konsistente Lesung** (`readScoped`): Ein Umschwenk mitten im Lesen
    ///   ergibt nie einen Misch-Stand. Die gelesene Generation und die Lesefassung kommen mit zurück.
    /// - **Lesereihenfolge (B-905, Plan §12):** Die Bestände der Lesefassung werden der Reihe nach
    ///   gefragt; je Schlüssel gewinnt der erste Bestand mit Logo. Bei geschlossenem Freigabeschalter
    ///   ist das genau der eigene Bestand.
    /// - **Zuordnung in der Reihenfolge von `firstHit`:** erst die kanonische Kennung, dann die
    ///   Namen in Vorrangfolge über `ProgrammeFetch.channelTvgID(forChannelName:)` und mit der dort
    ///   gefundenen Kennung erneut in die Logo-Tabelle. Die Rohkennung entfällt: Logo-Zeilen gibt
    ///   es nur in kanonischer Form. Ein mehrdeutiger Name liefert nichts.
    /// - **Bekannte Grenze:** Die Namenstabelle enthält nur eindeutige, „besessene“ Namen
    ///   (`+EPGStreaming`). Ein Sender ohne Sendungen findet sein Logo nur über die Kennung.
    /// - **Lesefehler werden geworfen**, nie als „kein Logo“ verkleidet.
    public func channelIcons(keys: [EPGIconKey]) throws -> EPGIconRead {
        guard keys.count <= Self.maxIconKeysPerRead else {
            throw EPGIconReadError.tooManyKeys(limit: Self.maxIconKeysPerRead, requested: keys.count)
        }
        var addresses: [EPGIconKey: String] = [:]
        var generations: [UUID: UUID?] = [:]
        var versions: [UUID: EPGReadVersion] = [:]
        var queryCount = 0
        for (sourceID, sourceKeys) in Dictionary(grouping: keys, by: \.sourceID) {
            let read = try readScoped(playlist: sourceID) { snapshot in
                try readIcons(for: sourceKeys, stores: snapshot.version.stores)
            }
            addresses.merge(read.result.addresses) { first, _ in first }
            generations[sourceID] = read.snapshot.ownGeneration
            versions[sourceID] = read.snapshot.version
            queryCount += read.result.queries
        }
        return EPGIconRead(
            addresses: addresses, generations: generations, queryCount: queryCount, versions: versions
        )
    }

    /// Alle Bestände der Lesefassung in Reihenfolge; gefragt werden nur Schlüssel, die noch kein Logo
    /// haben — der erste Bestand mit Logo gewinnt.
    private func readIcons(for keys: [EPGIconKey], stores: [EPGReadStore]) throws -> SourceIconRead {
        var result = SourceIconRead()
        var remaining = keys
        for store in stores where !remaining.isEmpty {
            let read = try readIcons(for: remaining, store: store, namesInOneQuery: stores.count > 1)
            result.addresses.merge(read.addresses) { first, _ in first }
            result.queries += read.queries
            remaining = remaining.filter { result.addresses[$0] == nil }
        }
        readQueryCount += result.queries
        return result
    }

    private struct SourceIconRead {
        var addresses: [EPGIconKey: String] = [:]
        var generation: UUID?
        var queries = 0
    }

    /// Eine Lesung eines Bestands gegen seine feste Generation.
    /// Läuft innerhalb einer konsistenten Lesung und darf deshalb beliebig oft wiederholt werden —
    /// sie hält keinen Zustand außerhalb.
    ///
    /// **`namesInOneQuery` (Plan §4.3 Nr. 5):** Mit mehr als einem Bestand in der Lesefassung kommen
    /// die Kennungen aller Rückfallnamen aus einer Mengenabfrage auf die Namenstabelle (beim ersten
    /// Bedarf) statt aus einer Abfrage je Name. Mit einem Bestand bleibt es bei der Abfrage je Name
    /// (Abfragezahl wie B-904). Beide Wege gelten je Playlistgruppe der Lesung.
    private func readIcons(
        for keys: [EPGIconKey], store: EPGReadStore, namesInOneQuery: Bool
    ) throws -> SourceIconRead {
        var result = SourceIconRead(generation: store.generation)

        // ① Die kanonische Kennung — eine Mengenabfrage für alle Schlüssel.
        let direct = try iconRows(keys.compactMap(\.channelID), store: store, queries: &result.queries)
        var unresolved: [EPGIconKey] = []
        for key in keys {
            if let id = key.channelID, let address = direct[id] {
                result.addresses[key] = address
            } else {
                unresolved.append(key)
            }
        }

        try resolveIconsByName(
            unresolved.filter { !$0.channelNames.isEmpty }, store: store, namesInOneQuery: namesInOneQuery,
            into: &result
        )
        return result
    }

    /// Die Logo-Zeilen einer Kennungsmenge in einem Bestand (eine Mengenabfrage; leere Menge: keine).
    private func iconRows(_ ids: [String], store: EPGReadStore, queries: inout Int) throws -> [String: String] {
        let distinct = Array(Set(ids))
        guard !distinct.isEmpty else { return [:] }
        queries += 1
        let rows = try modelContext.fetch(
            ProgrammeFetch.channelIcons(
                channelIDs: distinct, sourceID: store.storeID, activeGeneration: store.generation
            )
        )
        // Der strenge Filter steht im Deskriptor; hier wird nur Doppeltes aufgelöst (der
        // Schreibweg schreibt je Kennung eine Zeile, ein fremder Schreiber könnte mehr).
        return Dictionary(rows.map { ($0.channelTvgID, $0.iconURL) }) { first, _ in first }
    }

    /// ② Der Namensrückfall — nur für Schlüssel ohne Treffer. Jeder Name wird je Lesung nur einmal
    /// aufgelöst; die gefundenen Kennungen gehen gebündelt zurück in die Logo-Tabelle.
    private func resolveIconsByName(
        _ unresolved: [EPGIconKey], store: EPGReadStore, namesInOneQuery: Bool, into result: inout SourceIconRead
    ) throws {
        var resolvedByName: [String: String?] = [:]
        var nameTable: [String: String]?
        var nameQueries = 0
        func resolve(_ name: String) throws -> String? {
            if let known = resolvedByName[name] { return known }
            let id: String?
            if namesInOneQuery {
                if nameTable == nil {
                    let names = Set(unresolved.flatMap(\.channelNames).compactMap(CachedEPGChannelName.canonical))
                    nameQueries += names.isEmpty ? 0 : 1
                    nameTable = names.isEmpty ? [:] : try uniqueNames(Array(names), store: store)
                }
                id = CachedEPGChannelName.canonical(name).flatMap { nameTable?[$0] }
            } else {
                nameQueries += 1
                id = try ProgrammeFetch.channelTvgID(
                    forChannelName: name, sourceID: store.storeID, activeGeneration: store.generation,
                    in: modelContext
                )
            }
            resolvedByName[name] = id
            return id
        }
        var candidates: [(key: EPGIconKey, ids: [String])] = []
        for key in unresolved {
            var ids: [String] = []
            for name in key.channelNames {
                // Dieselbe Regel wie `firstHit`: Eine Kennung, die der Schlüssel schon selbst
                // gefragt hat, wird nicht noch einmal gefragt.
                if let id = try resolve(name), id != key.channelID, !ids.contains(id) { ids.append(id) }
            }
            if !ids.isEmpty { candidates.append((key, ids)) }
        }
        result.queries += nameQueries
        let viaName = try iconRows(candidates.flatMap(\.ids), store: store, queries: &result.queries)
        for (key, ids) in candidates {
            // Der Vorrang der Namen bleibt erhalten: der erste Name, dessen Kennung ein Logo hat.
            if let address = ids.lazy.compactMap({ viaName[$0] }).first { result.addresses[key] = address }
        }
    }
}
