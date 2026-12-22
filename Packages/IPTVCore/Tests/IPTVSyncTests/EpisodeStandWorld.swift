import Foundation
import SwiftData
import IPTVModels
@testable import IPTVSync

/// **Die Bühne der Folgenstand-Leser-Tests** (B-908 P5d-2, Plan §29.29.4): eine Quelle mit gestempeltem Katalog
/// (Xtream-Serien und M3U-Verzeichnis), Hilfen für Fassungen, gestempelte Fortschrittszeilen, Folgenlisten,
/// Verzeichniszeilen und Sperrstände. Alle Titel, Kennungen und Gruppen sind erfunden. Der Titel trägt die Kennung `t:1`;
/// der Einstieg der Xtream-Tests ist die Serie „a“, der der M3U-Tests die Verzeichnisidentität (`G`, `s-a`).
@MainActor
final class EpisodeStandWorld {
    static let titleKey = "t:1"

    let source = UUID()
    let generation = UUID()
    let container: ModelContainer

    init() throws {
        container = try ModelContainerFactory.makeInMemoryContainer()
        let meta = CachedSourceMeta(sourceID: source, lastRefreshedAt: Date())
        for kind in ChannelKind.allCases { meta.setActiveChannelGeneration(generation, for: kind) }
        meta.setTitleKeyVersion(TitleIdentity.ruleVersion, for: .series)
        meta.seriesDirectoryTitleKeyVersion = TitleIdentity.ruleVersion
        container.mainContext.insert(meta)
    }

    // MARK: Katalog

    /// Eine Xtream-Serie (Fassung des Titels): Katalogzeile der Art `.series` ohne Serienschlüssel.
    func version(
        _ id: String, group: String? = "G", order: Int = 0, key: String? = EpisodeStandWorld.titleKey,
        generation: UUID? = nil
    ) {
        container.mainContext.insert(CachedChannel(
            streamID: id, name: "Serie", groupTitle: group, kind: .series, sourceID: source, importOrder: order,
            generation: generation ?? self.generation, titleKey: key ?? ""
        ))
    }

    /// Eine Zeile des M3U-Serienverzeichnisses (Fassung des Titels).
    func directory(
        _ seriesKey: String, group: String? = "G", order: Int = 0, key: String? = EpisodeStandWorld.titleKey,
        generation: UUID? = nil
    ) {
        container.mainContext.insert(CachedSeries(
            sourceID: source, groupTitle: group, seriesKey: seriesKey, displayTitle: "Serie \(seriesKey)",
            importOrder: order, generation: generation ?? self.generation, titleKey: key ?? ""
        ))
    }

    /// Die Katalogzeile einer M3U-Folge (Art `.series`, mit Serienschlüssel, Staffel und Nummer).
    func episodeRow(
        _ id: String, seriesKey: String, group: String? = "G", season: Int? = 1, number: Int? = 1, order: Int = 0
    ) {
        container.mainContext.insert(CachedChannel(
            streamID: id, name: "Folge", groupTitle: group, kind: .series, sourceID: source, seriesKey: seriesKey,
            seasonNumber: season, episodeNumber: number, importOrder: order, generation: generation, titleKey: ""
        ))
    }

    func groupRow(_ title: String, count: Int = 10, adult: Int = 0) {
        container.mainContext.insert(CachedChannelGroup(
            sourceID: source, kind: .series, groupTitle: title, channelCount: count,
            generation: generation, adultChannelCount: adult
        ))
    }

    func hide(_ title: String?) {
        container.mainContext.insert(HiddenGroup(sourceID: source, kind: .series, groupTitle: title))
    }

    // MARK: Fortschritt

    /// Eine gestempelte Fortschrittszeile einer Folge der Art `.series` (Xtream: mit `parent`, M3U: ohne).
    @discardableResult
    func progress(
        _ id: String, parent: String? = nil, season: Int? = 1, number: Int? = 1,
        key: String? = EpisodeStandWorld.titleKey, position: Double = 300, duration: Double = 2400,
        updated: TimeInterval = 0, finished: Bool = false, sourceID: UUID? = nil, kind: ChannelKind = .series
    ) -> WatchProgress {
        let row = WatchProgress(
            streamID: id, sourceID: sourceID ?? source, kind: kind, positionSeconds: position,
            durationSeconds: duration, finished: finished
        )
        TitleWorld.prefill(row, key: key, season: season, episode: number, parent: parent)
        row.updatedAt = Date(timeIntervalSince1970: 1_000_000 + updated)
        container.mainContext.insert(row)
        return row
    }

    // MARK: Folgenlisten

    struct ListedEpisode {
        let id: Int
        let season: Int
        let number: Int
    }

    /// Die gespeicherte Folgenliste einer Elternserie (`age` Sekunden vor „jetzt“: größer heißt älter).
    func list(_ parent: String, _ episodes: [ListedEpisode], age: TimeInterval = 0, json: String? = nil, version: Int = 1) {
        let body = episodes.map { #"{"id":\#($0.id),"episodeNum":\#($0.number),"season":\#($0.season)}"# }
            .joined(separator: ",")
        container.mainContext.insert(CachedSeriesEpisodeList(
            sourceID: source, seriesID: parent,
            payload: Data((json ?? #"{"seasons":[{"number":1,"episodes":[\#(body)]}]}"#).utf8),
            payloadVersion: version, fetchedAt: Date().addingTimeInterval(-age)
        ))
    }

    // MARK: Sperren

    func groupKey(_ title: String?) -> HiddenGroupKey {
        HiddenGroupKey(sourceID: source, kind: .series, groupTitle: title)
    }

    func channelKey(_ id: String, kind: ChannelKind = .series) -> LockedChannelKey {
        LockedChannelKey(sourceID: source, kind: kind, streamID: id)
    }

    func enforced(
        recognized: Bool = true, locked: Set<String> = [], exempt: Set<String> = [], channels: Set<String> = [],
        channelKind: ChannelKind = .series
    ) -> ContentLockSnapshot {
        .enforced(ContentLockList(
            locksRecognizedAdult: recognized, lockedGroups: Set(locked.map { groupKey($0) }),
            exemptGroups: Set(exempt.map { groupKey($0) }),
            lockedChannels: Set(channels.map { channelKey($0, kind: channelKind) })
        )!)
    }

    // MARK: Einstiege

    func xtreamEntry(_ id: String = "a") -> TitleEntryRef { .series(sourceID: source, streamID: id) }

    func directoryRef(_ seriesKey: String = "s-a", group: String? = "G") -> SeriesDirectoryRef {
        SeriesDirectoryRef(sourceID: source, groupTitle: group, seriesKey: seriesKey)
    }

    func directoryEntry(_ seriesKey: String = "s-a", group: String? = "G") -> TitleEntryRef {
        .directory(directoryRef(seriesKey, group: group))
    }

    func save() throws { try container.mainContext.save() }

    /// Ändert den Stempel der Kennung (Katalogzähler der Art) aus einem eigenen Kontext, wie ein anderer Schreiber.
    nonisolated static func unstampSeries(container: ModelContainer, source: UUID) {
        let context = ModelContext(container)
        let metas = (try? context.fetch(FetchDescriptor<CachedSourceMeta>())) ?? []
        metas.filter { $0.sourceID == source }.forEach { $0.setTitleKeyVersion(TitleIdentity.ruleVersion - 1, for: .series) }
        try? context.save()
    }

    nonisolated static func unstampDirectory(container: ModelContainer, source: UUID) {
        let context = ModelContext(container)
        let metas = (try? context.fetch(FetchDescriptor<CachedSourceMeta>())) ?? []
        metas.filter { $0.sourceID == source }.forEach { $0.seriesDirectoryTitleKeyVersion = TitleIdentity.ruleVersion - 1 }
        try? context.save()
    }
}
