import Foundation
import SwiftData
import IPTVModels
@testable import IPTVSync

/// Gemeinsame Bühne der B-908-P3-Tests: eine Quelle mit gestempeltem Katalog (Marker und Stempel
/// aktuell), Hilfen für Katalog-, Fortschritts- und Favoritenzeilen und für Sperrstände.
struct TitleWorld: Sendable {
    let container: ModelContainer
    let source = UUID()
    let generation = UUID()
    let key = "t:603"

    init(kind: SourceKind = .m3uURL, stamped: Bool = true, store: ModelContainer? = nil) throws {
        container = try store ?? ModelContainerFactory.makeInMemoryContainer()
        let context = ModelContext(container)
        let row = Source(kind: kind, displayName: "Test")
        row.id = source
        context.insert(row)
        let meta = CachedSourceMeta(sourceID: source, lastRefreshedAt: Date())
        for kind in ChannelKind.allCases { meta.setActiveChannelGeneration(generation, for: kind) }
        if stamped {
            for kind in [ChannelKind.vod, .series] { meta.setTitleKeyVersion(TitleIdentity.ruleVersion, for: kind) }
            meta.seriesDirectoryTitleKeyVersion = TitleIdentity.ruleVersion
        }
        context.insert(meta)
        try context.save()
    }

    var scope: TitleVersionLookup.Scope { .init(sourceID: source, kind: .vod, titleKey: key) }
    func scope(_ kind: ChannelKind, key: String? = nil) -> TitleVersionLookup.Scope {
        .init(sourceID: source, kind: kind, titleKey: key ?? self.key)
    }

    // MARK: Katalog

    func channel(
        _ id: String, kind: ChannelKind = .vod, group: String = "Frei", key: String? = nil,
        seriesKey: String? = nil, season: Int? = nil, episode: Int? = nil
    ) throws {
        let context = ModelContext(container)
        context.insert(CachedChannel(
            streamID: id, name: "Titel", groupTitle: group, kind: kind, sourceID: source,
            seriesKey: seriesKey, seasonNumber: season, episodeNumber: episode,
            generation: generation, titleKey: key ?? self.key
        ))
        try context.save()
    }

    func directory(seriesKey: String, group: String? = "Frei", key: String? = nil) throws {
        let context = ModelContext(container)
        context.insert(CachedSeries(
            sourceID: source, groupTitle: group, seriesKey: seriesKey, displayTitle: "Serie",
            generation: generation, titleKey: key ?? self.key
        ))
        try context.save()
    }

    /// Ändert die Kennung einer Katalogzeile (Anker mit anderer Kennung).
    func rekey(_ id: String, to newKey: String) throws {
        let context = ModelContext(container)
        for row in try context.fetch(FetchDescriptor<CachedChannel>()) where row.streamID == id { row.titleKey = newKey }
        try context.save()
    }

    func removeChannel(_ id: String) throws {
        let context = ModelContext(container)
        for row in try context.fetch(FetchDescriptor<CachedChannel>()) where row.streamID == id { context.delete(row) }
        try context.save()
    }

    // MARK: Nutzerdaten

    @discardableResult
    func progress(
        _ id: String, kind: ChannelKind = .vod, key: String? = nil, position: Double = 100, duration: Double = 6000,
        updated: TimeInterval = 0, finished: Bool = false, hidden: Bool = false,
        season: Int? = nil, episode: Int? = nil, parent: String? = nil
    ) throws -> UUID {
        let context = ModelContext(container)
        let row = WatchProgress(
            streamID: id, sourceID: source, kind: kind, positionSeconds: position, durationSeconds: duration,
            finished: finished
        )
        // Die Titel-Felder setzt nur der Trichter (Setter ist modulintern); die Testbühne öffnet das
        // Gate dafür ausdrücklich, damit „vorbelegte“ Zeilen entstehen.
        Self.prefill(row, key: key, season: season, episode: episode, parent: parent)
        row.updatedAt = Date(timeIntervalSince1970: 1_000_000 + updated)
        row.hiddenFromContinueWatching = hidden
        context.insert(row)
        try context.save()
        return row.id
    }

    @discardableResult
    func favorite(
        _ id: String, kind: ChannelKind = .vod, key: String? = nil, added: TimeInterval = 0,
        seriesKey: String? = nil, group: String? = nil
    ) throws -> UUID {
        let context = ModelContext(container)
        let row = FavoriteChannel(
            channelStreamID: id, sourceID: source, kind: kind, seriesKey: seriesKey, seriesGroupTitle: group
        )
        Self.prefill(row, key: key)
        row.addedAt = Date(timeIntervalSince1970: 1_000_000 + added)
        context.insert(row)
        try context.save()
        return row.id
    }

    func progressRows() throws -> [WatchProgress] {
        try ModelContext(container).fetch(FetchDescriptor<WatchProgress>(sortBy: [SortDescriptor(\.streamID)]))
    }

    func favoriteRows() throws -> [FavoriteChannel] {
        try ModelContext(container).fetch(FetchDescriptor<FavoriteChannel>(sortBy: [SortDescriptor(\.channelStreamID)]))
    }

    func progressIDs() throws -> [String] { try progressRows().map(\.streamID) }
    func favoriteIDs() throws -> [String] { try favoriteRows().map(\.channelStreamID) }

    // MARK: Sperren

    func locked(_ groups: [String], kind: ChannelKind = .vod) -> ContentLockSnapshot {
        .enforced(ContentLockList(
            locksRecognizedAdult: false,
            lockedGroups: Set(groups.map { HiddenGroupKey(sourceID: source, kind: kind, groupTitle: $0) })
        )!)
    }

    func lockedStream(_ id: String, kind: ChannelKind = .vod) -> ContentLockSnapshot {
        .enforced(ContentLockList(
            locksRecognizedAdult: false,
            lockedChannels: [LockedChannelKey(sourceID: source, kind: kind, streamID: id)]
        )!)
    }

    // MARK: Trichter

    /// Belegt Titel-Felder über den Trichter bei geöffnetem Gate.
    static func prefill(
        _ row: WatchProgress, key: String? = nil, season: Int? = nil, episode: Int? = nil, parent: String? = nil
    ) {
        TitleGroupingReleaseGate.$testOverride.withValue(true) {
            _ = SyncedTitleFields.fill(
                row, titleKey: key, seasonNumber: season, episodeNumber: episode, parentSeriesStreamID: parent
            )
        }
    }

    static func prefill(_ row: FavoriteChannel, key: String?) {
        TitleGroupingReleaseGate.$testOverride.withValue(true) { _ = SyncedTitleFields.fill(row, titleKey: key) }
    }

    func progressRepository() -> WatchProgressRepository { .make(modelContainer: container) }
    func favoriteRepository() -> FavoriteRepository { .make(modelContainer: container) }
}
