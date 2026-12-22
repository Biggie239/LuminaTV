import Testing
import Foundation
import Synchronization
import SwiftData
import IPTVModels
@testable import IPTVSync

/// Zählt Marker-Lesungen: Ohne Lesung gab es unterhalb der Fassade keinen titelweiten Zugriff.
final class DeckReadCounter: Sendable {
    private let count = Mutex(0)
    var value: Int { count.withLock { $0 } }
    func hit() { count.withLock { $0 += 1 } }
}

/// Die gemeinsame Bühne der Deck-Tests (B-908 P4a): eine Quelle mit gestempeltem Katalog und die Hilfen
/// für Zeilen, Sperrstände und den Aufruf des Lesers. Die Suiten halten die Werte und übernehmen die
/// Hilfen über dieses Protokoll.
@MainActor
protocol DeckTestWorld {
    var source: UUID { get }
    var generation: UUID { get }
    var container: ModelContainer { get }
    var key: String { get }
}

extension DeckTestWorld {
    static func makeWorldContainer(source: UUID, generation: UUID) throws -> ModelContainer {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let meta = CachedSourceMeta(sourceID: source, lastRefreshedAt: Date())
        for kind in ChannelKind.allCases { meta.setActiveChannelGeneration(generation, for: kind) }
        meta.setTitleKeyVersion(TitleIdentity.ruleVersion, for: .vod)
        container.mainContext.insert(meta)
        return container
    }

    func row(
        _ id: String, group: String?, order: Int = 0, key: String? = nil, name: String = "Titel",
        source: UUID? = nil, generation: UUID? = nil
    ) {
        container.mainContext.insert(CachedChannel(
            streamID: id, name: name, groupTitle: group, kind: .vod, sourceID: source ?? self.source,
            importOrder: order, generation: generation ?? self.generation, titleKey: key ?? self.key
        ))
    }

    func groupRow(_ title: String, count: Int = 10, adult: Int = 0) {
        container.mainContext.insert(CachedChannelGroup(
            sourceID: source, kind: .vod, groupTitle: title, channelCount: count,
            generation: generation, adultChannelCount: adult
        ))
    }

    func hide(_ title: String) {
        container.mainContext.insert(HiddenGroup(sourceID: source, kind: .vod, groupTitle: title))
    }

    func vodKey(_ title: String) -> HiddenGroupKey {
        HiddenGroupKey(sourceID: source, kind: .vod, groupTitle: title)
    }

    func enforced(
        recognized: Bool = true, locked: Set<String> = [], exempt: Set<String> = [], channels: Set<String> = []
    ) -> ContentLockSnapshot {
        .enforced(ContentLockList(
            locksRecognizedAdult: recognized, lockedGroups: Set(locked.map(vodKey)),
            exemptGroups: Set(exempt.map(vodKey)),
            lockedChannels: Set(channels.map { LockedChannelKey(sourceID: source, kind: .vod, streamID: $0) })
        )!)
    }

    func deck(
        _ entry: String, source: UUID? = nil, locks: ContentLockSnapshot = .off, enabled: Bool = true,
        open: Bool = true, probe: ChannelCacheRepository.DeckReadProbe = .init()
    ) async throws -> TitleVersionDeckResult {
        try container.mainContext.save()
        let repository = ChannelCacheRepository.make(modelContainer: container)
        let ref = TitleEntryRef.film(sourceID: source ?? self.source, streamID: entry)
        return try await TitleGroupingReadGate.$testOverride.withValue(open) {
            try await repository.titleVersionDeck(entry: ref, locks: locks, userEnabled: enabled, probe: probe)
        }
    }

    func ids(_ result: TitleVersionDeckResult) -> [String]? { result.deck?.versions.map(\.streamID) }

    func countingReader(_ counter: DeckReadCounter) -> ChannelFetch.GenerationReader {
        let fixed = generation
        return { _, _ in
            counter.hit()
            return fixed
        }
    }
}
