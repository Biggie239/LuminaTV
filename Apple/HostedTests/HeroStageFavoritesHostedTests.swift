import Foundation
import SwiftData
import Testing
import IPTVModels
import IPTVSync
@testable import IPTVPlayer_iOS

/// B-979 PR 1: Die sperrgerechte Favoriten-Zählung der Start-Bühne (E1) und die Fassade der Wahlen.
/// Die Zählung liest unter der Lese-Epoche, die der Aufrufer festhält: gesperrte und verwaiste Favoriten zählen nicht,
/// die Wahl selbst bleibt davon unberührt.
@MainActor
@Suite struct HeroStageFavoritesHostedTests {
    private let source = UUID()
    private let generation = UUID()
    private let container: ModelContainer

    init() throws {
        container = try ModelContainerFactory.makeInMemoryContainer()
        let meta = CachedSourceMeta(sourceID: source, lastRefreshedAt: Date())
        for kind in ChannelKind.allCases { meta.setActiveChannelGeneration(generation, for: kind) }
        container.mainContext.insert(meta)
        container.mainContext.insert(CachedChannelGroup(
            sourceID: source, kind: .vod, groupTitle: "Privat", channelCount: 10,
            generation: generation, adultChannelCount: 10
        ))
        container.mainContext.insert(CachedChannelGroup(
            sourceID: source, kind: .vod, groupTitle: "Kino", channelCount: 10, generation: generation
        ))
        for (id, group) in [("kino-1", "Kino"), ("kino-2", "Kino"), ("privat-1", "Privat")] {
            container.mainContext.insert(CachedChannel(
                streamID: id, name: id, groupTitle: group, kind: .vod, sourceID: source, generation: generation
            ))
        }
        try container.mainContext.save()
    }

    private func favorites(_ ids: [String], kind: ChannelKind = .vod) -> [FavoriteChannel] {
        ids.map { FavoriteChannel(channelStreamID: $0, sourceID: source, kind: kind) }
    }

    private func count(_ rows: [FavoriteChannel], _ snapshot: ContentLockSnapshot) async -> HeroStageFavoriteCountState {
        await HeroStageFavoriteCountLoader.load(
            sourceID: source, favorites: rows, container: container,
            epoch: ContentLockEpoch(scope: ContentLockScope(snapshot: snapshot), catalog: 0)
        )
    }

    /// Sperre an/aus: Der Favorit aus der gesperrten Kategorie zählt nur ohne greifende Sperre.
    @Test func lockedFavoritesDoNotCountUnderAnEnforcingLock() async {
        let rows = favorites(["kino-1", "privat-1"])
        #expect(await count(rows, .off) == .known(2))
        #expect(await count(rows, .unlocked) == .known(2))
        #expect(await count(rows, .enforced(ContentLockList()!)) == .known(1))
        #expect(await count(rows, .lockEverything) == .known(0))
    }

    /// Verwaiste, fremde Arten und leere Mengen zählen nicht; nie ein Lesefehler als Zahl.
    @Test func orphanedAndForeignKindFavoritesDoNotCount() async {
        #expect(await count(favorites(["kino-1", "weg"]), .off) == .known(1))
        #expect(await count(favorites(["kino-1"], kind: .live), .off) == .known(0))
        #expect(await count([], .off) == .known(0))
    }

    /// Die Wahl geht über die Fassade; die Kategorie bleibt unberührt, bis eine Kategorie gewählt wird.
    @Test func theFacadeKeepsTheCategoryWhileFavoritesAreChosen() throws {
        let suite = "HeroStageFavoritesHostedTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        HeroGroupSelectionStore.chooseCategory("Kino", sourceID: source, defaults)
        HeroGroupSelectionStore.chooseFavorites(sourceID: source, defaults)
        #expect(HeroGroupSelectionStore.favoritesChosen(sourceID: source, defaults))
        #expect(HeroGroupSelectionStore.stored(sourceID: source, defaults) == .selected(groupTitle: "Kino"))
        HeroGroupSelectionStore.chooseCategory("Kino", sourceID: source, defaults)
        #expect(!HeroGroupSelectionStore.favoritesChosen(sourceID: source, defaults))
        HeroGroupSelectionStore.chooseFavorites(sourceID: source, defaults)
        HeroGroupSelectionStore.chooseFollowDefault(sourceID: source, defaults)
        #expect(!HeroGroupSelectionStore.favoritesChosen(sourceID: source, defaults))
        #expect(HeroGroupSelectionStore.stored(sourceID: source, defaults) == .unset)
    }
}
