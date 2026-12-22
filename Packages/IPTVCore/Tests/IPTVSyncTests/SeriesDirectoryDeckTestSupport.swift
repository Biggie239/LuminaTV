import Testing
import Foundation
import SwiftData
import IPTVModels
@testable import IPTVSync

/// Die gemeinsame Bühne der Verzeichnis-Deck-Tests (B-908 P4c-2): eine Quelle mit gestempeltem Serienverzeichnis und
/// die Hilfen für Zeilen, Sperrstände und den Aufruf des Lesers.
@MainActor
protocol DirectoryDeckWorld {
    var source: UUID { get }
    var generation: UUID { get }
    var container: ModelContainer { get }
    var key: String { get }
}

extension DirectoryDeckWorld {
    static func makeWorldContainer(source: UUID, generation: UUID) throws -> ModelContainer {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let meta = CachedSourceMeta(sourceID: source, lastRefreshedAt: Date())
        for kind in ChannelKind.allCases { meta.setActiveChannelGeneration(generation, for: kind) }
        meta.seriesDirectoryTitleKeyVersion = TitleIdentity.ruleVersion
        container.mainContext.insert(meta)
        return container
    }

    func dir(
        _ seriesKey: String, group: String?, order: Int = 0, key: String? = nil, generation: UUID? = nil
    ) {
        container.mainContext.insert(CachedSeries(
            sourceID: source, groupTitle: group, seriesKey: seriesKey, displayTitle: "Serie \(seriesKey)",
            importOrder: order, generation: generation ?? self.generation, titleKey: key ?? self.key
        ))
    }

    func groupKey(_ title: String) -> HiddenGroupKey {
        HiddenGroupKey(sourceID: source, kind: .series, groupTitle: title)
    }

    func enforced(
        recognized: Bool = true, locked: Set<String> = [], exempt: Set<String> = []
    ) -> ContentLockSnapshot {
        .enforced(ContentLockList(
            locksRecognizedAdult: recognized, lockedGroups: Set(locked.map(groupKey)),
            exemptGroups: Set(exempt.map(groupKey)), lockedChannels: []
        )!)
    }

    func ref(_ seriesKey: String, group: String?) -> SeriesDirectoryRef {
        SeriesDirectoryRef(sourceID: source, groupTitle: group, seriesKey: seriesKey)
    }

    func deck(
        _ seriesKey: String, group: String?, titleKey: String? = nil, locks: ContentLockSnapshot = .off,
        enabled: Bool = true, open: Bool = true, probe: ChannelCacheRepository.DeckReadProbe = .init()
    ) async throws -> SeriesDirectoryDeckResult {
        try container.mainContext.save()
        let repository = ChannelCacheRepository.make(modelContainer: container)
        let entry = ref(seriesKey, group: group)
        return try await TitleGroupingReadGate.$testOverride.withValue(open) {
            try await repository.seriesDirectoryDeck(
                entry: entry, titleKey: titleKey ?? key, locks: locks, userEnabled: enabled, probe: probe
            )
        }
    }

    func ids(_ result: SeriesDirectoryDeckResult) -> [String]? {
        result.deck?.versions.map { "\($0.groupTitle ?? "-")/\($0.seriesKey)" }
    }

    func verdict(_ group: String?, _ locks: ContentLockSnapshot) async throws -> ContentLockVerdict {
        try container.mainContext.save()
        let target = ContentLockTarget.group(HiddenGroupKey(sourceID: source, kind: .series, groupTitle: group))
        return await ContentLockResolver.make(modelContainer: container).verdict(for: target, snapshot: locks)
    }

    func meta() throws -> CachedSourceMeta {
        try #require(try container.mainContext.fetch(FetchDescriptor<CachedSourceMeta>()).first)
    }

    func counting(_ counter: DeckReadCounter) -> ChannelFetch.GenerationReader {
        let fixed = generation
        return { _, _ in
            counter.hit()
            return fixed
        }
    }
}
