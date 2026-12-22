import Foundation
import SwiftData
import IPTVEPG
import IPTVModels

/// Jetzt/Gleich vieler Sender aus **einer** Lesung samt Lesefassung (B-905 PR 3, §4.6).
public struct ProgrammeNowNextBatchRead: Sendable {
    /// Ein Eintrag je angefragtem Sender; ohne Treffer `NowNext(now: nil, next: nil)`.
    public let results: [LiveProgrammeLayout.ChannelLookup: NowNext]
    public let version: EPGReadVersion

    /// Für Leser-Attrappen der Verbraucher (B-905 PR 5d): Die Lesung selbst entsteht nur in `nowNextBatch`.
    public init(results: [LiveProgrammeLayout.ChannelLookup: NowNext], version: EPGReadVersion) {
        self.results = results
        self.version = version
    }
}

extension ProgrammeStore {
    /// Höchstens so viele verschiedene Sender je Seitenlesung von Jetzt/Gleich (wie bei den Logos).
    public static let maxNowNextLookupsPerRead = 64

    /// **Jetzt/Gleich einer Seite von Sendern unter einer Lesefassung** (B-905 PR 3, Plan §4.3).
    ///
    /// Dieselbe Auflösung wie `nowNextRead` je Sender (`resolveNowNext`: E2, `firstHit`-Kette je
    /// Bestand, Rückfall auf den ersten Treffer) — es gibt keine zweite, gesammelte Form der Kette.
    /// Der Unterschied ist die Lesefassung: Sie wird **einmal vorher und einmal nachher** für die ganze
    /// Seite erhoben, und der Seitenzustand (Namenstabelle je Bestand) gilt für die Seite. Je Sender
    /// gibt es nur Punktabfragen. Ohne Beschreibung — die Senderliste braucht sie nicht.
    ///
    /// Bisher ohne Verbraucher in der App: Die Senderliste liest ab PR 5 seitenweise darüber.
    public func nowNextBatch(
        lookups: [ChannelLookup], sourceID: UUID, at: Date
    ) throws -> ProgrammeNowNextBatchRead {
        let distinct = Array(Set(lookups))
        guard distinct.count <= Self.maxNowNextLookupsPerRead else {
            throw ProgrammeWindowError.tooManyLookups(limit: Self.maxNowNextLookupsPerRead, requested: distinct.count)
        }
        if let first = distinct.first {
            _ = logLookupDiagnostics(
                tvgID: first.queryTVGID ?? "", channelNames: first.channelNames, sourceID: sourceID, at: at
            )
        }
        let read = try readScoped(playlist: sourceID) { snapshot in
            let stores = snapshot.version.stores
            // Je Leseversuch neu (Wiederholung beginnt mit leerem Zustand).
            let page = ReadPageState(snapshot: snapshot, lookups: distinct)
            var results: [ChannelLookup: NowNext] = [:]
            for lookup in distinct {
                results[lookup] = try resolveNowNext(
                    tvgID: lookup.queryTVGID ?? "", channelNames: lookup.channelNames, stores: stores, at: at,
                    options: ReadOptions(shiftSeconds: lookup.shiftSeconds, page: page)
                )
                try betweenPageLookupsForTesting?()
            }
            return results
        }
        return ProgrammeNowNextBatchRead(results: read.result, version: read.snapshot.version)
    }

    /// Kanonischer Name → Kennung, nur für eindeutige Namen (dieselbe Regel wie
    /// `ProgrammeFetch.channelTvgID(forChannelName:)`). Eine Abfrage für alle Namen.
    func resolveNames(_ rawNames: [String], store: EPGReadStore) throws -> [String: String] {
        let names = Array(Set(rawNames.compactMap(CachedEPGChannelName.canonical)))
        guard !names.isEmpty else { return [:] }
        readQueryCount += 1
        return try uniqueNames(names, store: store)
    }

    /// Wie `resolveNames`, ohne Zähler — für die Logo-Lesung, die ihre Abfragen selbst zählt.
    func uniqueNames(_ canonicalNames: [String], store: EPGReadStore) throws -> [String: String] {
        let rows = try modelContext.fetch(ProgrammeFetch.channelNames(canonicalNames, store: store))
        var found: [String: [String]] = [:]
        for row in rows { found[row.displayName, default: []].append(row.channelTvgID) }
        return found.compactMapValues { ids in
            guard ids.count == 1, let id = ids.first, !id.isEmpty else { return nil }
            return id
        }
    }
}
