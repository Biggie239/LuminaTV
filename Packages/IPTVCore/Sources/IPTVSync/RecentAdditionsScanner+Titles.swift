import Foundation
import OSLog
import SwiftData
import IPTVModels

// B-908 P6-5-1 (Plan §30.b E): Die Titel-Kennung der Neuzugänge, **in der Klammer des Scans**. Der Scan kennt die vom
// Nutzer ausgeblendeten Gruppen weiterhin nicht; die Kennung hängt nur am Anker und am Stempel. Gebündelt wird erst in
// `CatalogHeroSelection.rank`, nachdem dort die ausgeblendeten Gruppen gefiltert sind (Filter vor dem Bündeln).
/// Die Kennungen eines Scans und ob der Kennungs-Stempel dafür aktuell war (vor dem Scan **und** nach dem Ankerabruf).
struct BundleKeysReading {
    let keys: [String: String]
    let stampWasCurrent: Bool

    /// „Kennungen blieben aus“: Betriebsart, Zeilen vorhanden, aber der Stempel war nicht aktuell. Ohne Betriebsart und ohne
    /// Zeilen gibt es nichts zu bündeln und nichts, was ausblieb.
    func unavailable(mode: TitleListMode?, rows: Int) -> Bool {
        guard let mode, mode.isGrouping, rows > 0 else { return false }
        return !stampWasCurrent
    }
}

extension RecentAdditionsScanner {
    /// Ob der Kennungs-Stempel der Art **jetzt** aktuell ist. Betriebsart und Art entscheiden vor der ersten Abfrage:
    /// ohne Betriebsart (und für Live) `false`, ohne jede Abfrage.
    func titleStampIsCurrent(sourceID: UUID, kind: ChannelKind, mode: TitleListMode?) throws -> Bool {
        guard let mode, mode.isGrouping, kind != .live else { return false }
        return try ChannelFetch.hasCurrentTitleKeys(sourceID: sourceID, kind: kind, in: modelContext)
    }

    func directoryStampIsCurrent(sourceID: UUID, mode: TitleListMode?) throws -> Bool {
        guard let mode, mode.isGrouping else { return false }
        return try ChannelFetch.hasCurrentSeriesDirectoryTitleKeys(sourceID: sourceID, in: modelContext)
    }

    /// Die Kennung je Kanal-Schnappschuss (`CachedChannelSnapshot.id`). War der Stempel vor dem Scan nicht aktuell, gibt es
    /// keine Kennungen und keinen Abruf; er wird nach dem Ankerabruf erneut gelesen (abweichend: keine Kennungen). Ein
    /// Ankeraufruf, höchstens ⌈Zeilen/50⌉ Abrufe. Die Identität entsteht nur über `TitleListAnchors.identities` (Anker und
    /// `TitleMembership`), nie aus der rohen `titleKey` der Zeile.
    func channelBundleKeys(
        rows: [CachedChannelSnapshot], scope: ChannelFetch.Scope, filter: GenerationLockFilter, stampedBefore: Bool
    ) throws -> BundleKeysReading {
        guard stampedBefore, !rows.isEmpty else { return BundleKeysReading(keys: [:], stampWasCurrent: stampedBefore) }
        let signpost = HeroBundleKeysSignpost.begin()
        defer { HeroBundleKeysSignpost.end(signpost) }
        let keys = try TitleListAnchors.identities(
            rows: rows.map { TitleListAnchors.Row(streamID: $0.streamID, storedTitleKey: $0.titleKey) },
            scope: scope, filter: filter, hiddenKeys: nil, in: modelContext
        )
        guard try ChannelFetch.hasCurrentTitleKeys(sourceID: scope.sourceID, kind: scope.kind, in: modelContext) else {
            return BundleKeysReading(keys: [:], stampWasCurrent: false)
        }
        var result: [String: String] = [:]
        for row in rows {
            if let key = keys[row.streamID], !key.isEmpty { result[row.id] = key }
        }
        return BundleKeysReading(keys: result, stampWasCurrent: true)
    }

    /// Die Kennung je Verzeichnis-Schnappschuss (M3U-Serien): die Kennung der Verzeichniszeile unter dem
    /// **Verzeichnis-Stempel** (vor dem Scan und danach gelesen), leere Kennung nie. Kein Abruf; die Zeilen liegen vor.
    func directoryBundleKeys(
        rows: [CachedSeriesSnapshot], sourceID: UUID, stampedBefore: Bool
    ) throws -> BundleKeysReading {
        guard stampedBefore, !rows.isEmpty else { return BundleKeysReading(keys: [:], stampWasCurrent: stampedBefore) }
        var result: [String: String] = [:]
        for row in rows where !row.titleKey.isEmpty { result[row.id] = row.titleKey }
        guard try ChannelFetch.hasCurrentSeriesDirectoryTitleKeys(sourceID: sourceID, in: modelContext) else {
            return BundleKeysReading(keys: [:], stampWasCurrent: false)
        }
        return BundleKeysReading(keys: result, stampWasCurrent: true)
    }
}

/// Messpunkt „Kennungen der Neuzugänge“ (`HeroBundleKeys`): ein fester Name, keine Inhalte (Plan §30.o).
enum HeroBundleKeysSignpost {
    private static let signposter = OSSignposter(subsystem: "de.lokalwerk.iptv", category: "CatalogHeroTitles")

    static func begin() -> OSSignpostIntervalState {
        signposter.beginInterval("HeroBundleKeys", id: signposter.makeSignpostID())
    }

    static func end(_ state: OSSignpostIntervalState) { signposter.endInterval("HeroBundleKeys", state) }
}
