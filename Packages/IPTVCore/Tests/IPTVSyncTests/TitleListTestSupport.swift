import Foundation
import Synchronization
import SwiftData
import IPTVModels
@testable import IPTVSync

/// Zählt Aufrufe einer Naht (Marker-Lesung, Abruf-Haken) über die Aktor-Grenze hinweg.
final class TitleListCounter: Sendable {
    private let count = Mutex(0)
    var value: Int { count.withLock { $0 } }
    func hit() { count.withLock { $0 += 1 } }
}

/// Die gemeinsame Bühne der Titel-Listen-Tests (B-908 P6-1): eine Quelle mit gestempeltem Katalog (Filme, Serien und
/// Serienverzeichnis), Zeilen mit **erfundenen** Titeln und Kennungen, Sperrstände und die Hilfen für die Nähte.
@MainActor
final class TitleListWorld {
    let source = UUID()
    let generation = UUID()
    let container: ModelContainer

    static let grouping = TitleListMode(isGrouping: true, gate: .init(isOpen: true, generation: 0))
    static let ungrouped = TitleListMode(isGrouping: false, gate: .init(isOpen: false, generation: 0))

    init() throws {
        container = try ModelContainerFactory.makeInMemoryContainer()
        let meta = CachedSourceMeta(sourceID: source, lastRefreshedAt: Date())
        for kind in ChannelKind.allCases { meta.setActiveChannelGeneration(generation, for: kind) }
        meta.setTitleKeyVersion(TitleIdentity.ruleVersion, for: .vod)
        meta.setTitleKeyVersion(TitleIdentity.ruleVersion, for: .series)
        meta.seriesDirectoryTitleKeyVersion = TitleIdentity.ruleVersion
        container.mainContext.insert(meta)
    }

    // MARK: - Zeilen

    @discardableResult
    func row(
        _ id: String, name: String = "Testfilm", group: String? = "G", key: String = "t:1",
        kind: ChannelKind = .vod, order: Int = 0, generation: UUID? = nil, seriesKey: String? = nil
    ) -> CachedChannel {
        let channel = CachedChannel(
            streamID: id, name: name, groupTitle: group, kind: kind, sourceID: source,
            seriesKey: seriesKey, importOrder: order, generation: generation ?? self.generation, titleKey: key
        )
        container.mainContext.insert(channel)
        return channel
    }

    func dir(_ seriesKey: String, title: String = "Testserie", group: String? = "G", key: String = "t:1", order: Int = 0) {
        container.mainContext.insert(CachedSeries(
            sourceID: source, groupTitle: group, seriesKey: seriesKey, displayTitle: title,
            importOrder: order, generation: generation, titleKey: key
        ))
    }

    func hide(_ group: String?, kind: ChannelKind = .vod) {
        container.mainContext.insert(HiddenGroup(sourceID: source, kind: kind, groupTitle: group))
    }

    func favorite(_ streamID: String, kind: ChannelKind = .vod) {
        container.mainContext.insert(FavoriteChannel(
            channelStreamID: streamID, sourceID: source, kind: kind
        ))
    }

    func save() throws { try container.mainContext.save() }

    // MARK: - Sperren, Stempel

    func locked(_ groups: Set<String>, kind: ChannelKind = .vod) -> ContentLockSnapshot {
        .enforced(ContentLockList(
            locksRecognizedAdult: false,
            lockedGroups: Set(groups.map { HiddenGroupKey(sourceID: source, kind: kind, groupTitle: $0) }),
            exemptGroups: [], lockedChannels: []
        )!)
    }

    /// Stellt den Kennungs-Stempel einer Art über einen **eigenen** Kontext um (wie ein Heiler im Hintergrund).
    nonisolated static func setStamp(_ version: Int, kind: ChannelKind, container: ModelContainer) {
        let context = ModelContext(container)
        guard let meta = try? context.fetch(FetchDescriptor<CachedSourceMeta>()).first else { return }
        meta.setTitleKeyVersion(version, for: kind)
        try? context.save()
    }

    /// Ein Sperrstand, der nur einen einzelnen Sender sperrt (nicht seine Kategorie).
    func lockedChannel(_ streamID: String, kind: ChannelKind = .vod) -> ContentLockSnapshot {
        .enforced(ContentLockList(
            locksRecognizedAdult: false, lockedGroups: [], exemptGroups: [],
            lockedChannels: [LockedChannelKey(sourceID: source, kind: kind, streamID: streamID)]
        )!)
    }

    /// Ein Haken, der beim ersten Abruf `action` ausführt (Eingriff mitten im Lauf).
    func onFirstFetch(_ action: @escaping @Sendable () -> Void) -> TitleListAnchors.Probe {
        let fired = Mutex(false)
        let once: @Sendable () -> Void = {
            guard fired.withLock({ let was = $0; $0 = true; return !was }) else { return }
            action()
        }
        return TitleListAnchors.Probe(read: once, directoryWindow: once)
    }

    /// Schreibt die Kennung einer Verzeichniszeile über einen **eigenen** Kontext um (wie eine Heilung).
    nonisolated static func setDirectoryKey(_ seriesKey: String, to key: String, container: ModelContainer) {
        let context = ModelContext(container)
        guard let row = try? context.fetch(FetchDescriptor<CachedSeries>()).first(where: { $0.seriesKey == seriesKey })
        else { return }
        row.titleKey = key
        try? context.save()
    }

    /// Stellt den Verzeichnis-Stempel über einen **eigenen** Kontext um.
    nonisolated static func setDirectoryStamp(_ version: Int, container: ModelContainer) {
        let context = ModelContext(container)
        guard let meta = try? context.fetch(FetchDescriptor<CachedSourceMeta>()).first else { return }
        meta.seriesDirectoryTitleKeyVersion = version
        try? context.save()
    }

    /// Ein Haken, der beim ersten Abruf den Verzeichnis-Stempel auf `version` stellt.
    func flipDirectoryStampOnFirstFetch(to version: Int) -> TitleListAnchors.Probe {
        let container = self.container
        let flipped = Mutex(false)
        let once: @Sendable () -> Void = {
            guard flipped.withLock({ let was = $0; $0 = true; return !was }) else { return }
            Self.setDirectoryStamp(version, container: container)
        }
        return TitleListAnchors.Probe(read: once, directoryWindow: once)
    }

    func setStamp(_ version: Int, kind: ChannelKind = .vod) throws {
        try save()
        Self.setStamp(version, kind: kind, container: container)
    }

    /// Ein Haken, der beim ersten Abruf den Stempel der Art auf `version` stellt.
    func flipStampOnFirstFetch(to version: Int, kind: ChannelKind = .vod) -> TitleListAnchors.Probe {
        let container = self.container
        let flipped = Mutex(false)
        return TitleListAnchors.Probe(read: {
            guard flipped.withLock({ let was = $0; $0 = true; return !was }) else { return }
            Self.setStamp(version, kind: kind, container: container)
        })
    }

    /// Zählt nur die Eingriffsnaht des Verzeichnis-Durchlaufs (Stempelfenster offen).
    func windowProbe(_ counter: TitleListCounter) -> TitleListAnchors.Probe {
        TitleListAnchors.Probe(directoryWindow: { counter.hit() })
    }

    func countingProbe(_ counter: TitleListCounter) -> TitleListAnchors.Probe {
        TitleListAnchors.Probe(read: { counter.hit() })
    }

    func countingReader(_ counter: TitleListCounter) -> ChannelFetch.GenerationReader {
        let fixed = generation
        return { _, _ in
            counter.hit()
            return fixed
        }
    }

    // MARK: - Aufruf

    func channels(
        _ rows: [TitleListAnchors.Row], kind: ChannelKind = .vod, locks: ContentLockSnapshot = .off,
        mode: TitleListMode = TitleListWorld.grouping, listing: TitleListAnchors.Listing = .rowsAreListed,
        reader: ChannelFetch.GenerationReader? = nil, probe: TitleListAnchors.Probe? = nil
    ) throws -> TitleListAnchors.Reading {
        try save()
        let context = ModelContext(container)
        return try TitleListAnchors.Probe.$current.withValue(probe) {
            try TitleListAnchors.channels(
                in: context, rows: rows, sourceID: source, kind: kind, locks: locks, mode: mode,
                listing: listing, generationReader: reader
            )
        }
    }

    func identity(_ key: String, kind: ChannelKind = .vod) -> TitleListIdentity? {
        TitleListIdentity(sourceID: source, kind: kind, titleKey: key)
    }
}

extension TitleListAnchors.Row {
    /// Eine Zeile mit der Kennung, die der Katalog für sie speichert.
    static func stored(_ streamID: String, _ key: String? = "t:1") -> TitleListAnchors.Row {
        TitleListAnchors.Row(streamID: streamID, storedTitleKey: key)
    }
}

// MARK: - Suche

extension TitleListWorld {
    /// Ein Suchlauf über den Sucher dieser Quelle. Gesucht wird nach „Testfilm“ bzw. dem übergebenen Wort.
    func search(
        _ query: String = "testfilm", mode: TitleListMode? = TitleListWorld.grouping,
        locks: ContentLockSnapshot = .off, limit: Int = 30, kinds: Set<ChannelKind> = [.vod],
        m3uSources: [UUID] = [], probe: TitleListAnchors.Probe? = nil
    ) async throws -> SearchResults {
        try save()
        let searcher = CatalogSearcher.make(modelContainer: container)
        let sources = [source]
        return try await TitleListAnchors.Probe.$current.withValue(probe) {
            try await searcher.search(
                query: query, visibleSourceIDs: sources, m3uSourceIDs: m3uSources, limitPerKind: limit,
                kinds: kinds, locks: locks, titleMode: mode
            )
        }
    }

    /// Eine Fassung eines Titels: Name „Testfilm <Zusatz>“, damit die Sortierfolge der Namen die Reihenfolge bestimmt.
    func version(_ id: String, _ suffix: String, key: String = "t:1", group: String? = "G", order: Int = 0) {
        row(id, name: "Testfilm \(suffix)", group: group, key: key, order: order)
    }
}
