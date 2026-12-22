import Foundation
import IPTVModels
import SwiftData

/// **Woran eine gespeicherte Katalogzeile wiedererkannt wird** (B-980): Kennung, Kategorie und Name
/// zusammen. Die Kennung allein genügt nicht — eine Playlist führt dieselbe Adresse in mehreren
/// Gruppen, und ein Panel kann eine Nummer neu vergeben. Weicht etwas ab, gilt die Zeile als fort.
public struct CatalogStoredRowIdentity: Hashable, Sendable {
    /// `streamID` einer Kanalzeile bzw. `seriesKey` einer Verzeichnis-Serie.
    let key: String
    let groupTitle: String?
    let name: String

    public init(_ channel: CachedChannelSnapshot) {
        key = channel.streamID
        groupTitle = channel.groupTitle
        name = channel.name
    }

    public init(_ series: CachedSeriesSnapshot) {
        key = series.seriesKey
        groupTitle = series.groupTitle
        name = series.displayTitle
    }
}

/// Die nachzuschlagenden Zeilen: Kanalzeilen (Filme, Xtream-Serien) und Verzeichnis-Serien (M3U).
public struct CatalogStoredRowsRequest: Sendable {
    public var channels: [CatalogStoredRowIdentity] = []
    public var series: [CatalogStoredRowIdentity] = []

    public init() {}
}

/// Die wiedergefundenen Zeilen in ihrer **aktuellen** Fassung, samt der Generation, aus der sie stammen.
public struct CatalogStoredRows: Sendable {
    public let generation: UUID?
    public let channels: [CatalogStoredRowIdentity: CachedChannelSnapshot]
    public let series: [CatalogStoredRowIdentity: CachedSeriesSnapshot]
}

/// **Gibt es diese gespeicherten Zeilen im aktuellen Katalog noch, und sind sie erlaubt?** (B-980.)
///
/// Punktabfragen über den Kennungs-Index statt eines Katalog-Scans: höchstens so viele Zeilen, wie
/// ein gespeicherter Plakat-Kopf Fassungen trägt. Zeilen und Sperr-Urteil entstehen in derselben
/// Konsistenz-Klammer (`LockedRead`). Ein Lesefehler wirft und heißt nie „nicht gefunden“.
public enum CatalogStoredRowsReader {
    /// Abseits des Aufrufers, Form und Begründung wie `CatalogDurableStateReader.read`.
    public static func read(
        modelContainer: ModelContainer, sourceID: UUID, kind: ChannelKind,
        wanted: CatalogStoredRowsRequest, locks: ContentLockSnapshot
    ) async throws -> CatalogStoredRows {
        try Task.checkCancellation()
        let reading = Task.detached(priority: .userInitiated) { () -> CatalogStoredRows in
            try Task.checkCancellation()
            if case .lockEverything = locks { return CatalogStoredRows(generation: nil, channels: [:], series: [:]) }
            let context = ModelContext(modelContainer)
            return try LockedRead(sourceID: sourceID, kind: kind, locks: locks).run(in: context) { generation, filter in
                CatalogStoredRows(
                    generation: generation,
                    channels: try currentChannels(
                        wanted.channels, scope: .init(sourceID: sourceID, kind: kind, activeGeneration: generation),
                        filter: filter, in: context
                    ),
                    series: try currentSeries(
                        wanted.series, scope: .init(sourceID: sourceID, activeGeneration: generation),
                        filter: filter, in: context
                    )
                )
            }
        }
        return try await withTaskCancellationHandler {
            try await reading.value
        } onCancel: {
            reading.cancel()
        }
    }

    private static func currentChannels(
        _ wanted: [CatalogStoredRowIdentity], scope: ChannelFetch.Scope, filter: GenerationLockFilter,
        in context: ModelContext
    ) throws -> [CatalogStoredRowIdentity: CachedChannelSnapshot] {
        let identities = Set(wanted)
        guard !identities.isEmpty else { return [:] }
        let rows = try CachedChannelLookup.channelsThrowing(
            in: context, uniqueStreamIDs: Array(Set(identities.map(\.key))), scope: scope
        )
        var found: [CatalogStoredRowIdentity: CachedChannelSnapshot] = [:]
        for row in rows where filter.allows(streamID: row.streamID, groupTitle: row.groupTitle) {
            let snapshot = CachedChannelSnapshot(copying: row)
            let identity = CatalogStoredRowIdentity(snapshot)
            if identities.contains(identity), found[identity] == nil { found[identity] = snapshot }
        }
        return found
    }

    private static func currentSeries(
        _ wanted: [CatalogStoredRowIdentity], scope: SeriesFetch.Scope, filter: GenerationLockFilter,
        in context: ModelContext
    ) throws -> [CatalogStoredRowIdentity: CachedSeriesSnapshot] {
        var found: [CatalogStoredRowIdentity: CachedSeriesSnapshot] = [:]
        for identity in Set(wanted) {
            try Task.checkCancellation()
            guard filter.allows(groupTitle: identity.groupTitle),
                  ChannelGroupVisibility.isVisibleGroupTitle(identity.groupTitle) else { continue }
            let descriptor = SeriesFetch.byIdentity(
                scope: scope, seriesKey: identity.key, groupTitle: identity.groupTitle
            )
            guard let row = try context.fetch(descriptor).first, row.displayTitle == identity.name else { continue }
            found[identity] = CachedSeriesSnapshot(
                sourceID: row.sourceID, groupTitle: row.groupTitle, seriesKey: row.seriesKey,
                displayTitle: row.displayTitle, logoURL: row.logoURL, episodeCount: row.episodeCount,
                firstSeenAt: row.firstSeenAt, plot: row.plot, titleKey: row.titleKey
            )
        }
        return found
    }
}
