import Foundation
import SwiftData
import Synchronization
import Testing
import IPTVModels
import IPTVSync
@testable import IPTVPlayer_iOS

/// B-876 PR 7b (H5/H6): Die Auswahllisten der Startseite filtern mit dem Sperrstand, und ein
/// Rückfall, weil die gespeicherte Kategorie gesperrt ist, überschreibt die gespeicherte Wahl nie.
@MainActor
@Suite struct HomeDiscoverLockHostedTests {
    private let source = UUID()
    private let generation = UUID()
    private let container: ModelContainer
    private let locked = ContentLockScope(snapshot: .enforced(ContentLockList()!))

    init() throws {
        container = try ModelContainerFactory.makeInMemoryContainer()
        let meta = CachedSourceMeta(sourceID: source, lastRefreshedAt: Date())
        for kind in ChannelKind.allCases { meta.setActiveChannelGeneration(generation, for: kind) }
        container.mainContext.insert(meta)
        // „Privat" ist als Erwachsenen-Kategorie erkannt und die größere; „Kino" ist unauffällig.
        container.mainContext.insert(CachedChannelGroup(
            sourceID: source, kind: .vod, groupTitle: "Privat", channelCount: 50,
            generation: generation, adultChannelCount: 50
        ))
        container.mainContext.insert(CachedChannelGroup(
            sourceID: source, kind: .vod, groupTitle: "Kino", channelCount: 10, generation: generation
        ))
        try? container.mainContext.save()
        HeroGroupSelectionStore.set(groupTitle: "Privat", sourceID: source)
    }

    private func heroLoader(_ scope: ContentLockScope) -> DiscoverGroupSelectionLoader {
        DiscoverGroupSelectionLoader.live(
            modelContainer: container, surface: .heroStage, lockScope: { scope }
        )
    }

    /// Unter greifender Sperre fehlt die gespeicherte Kategorie in der Liste, die Bühne fällt auf eine
    /// andere zurück — und die gespeicherte Wahl bleibt „Privat".
    @Test func aLockFallbackNeverOverwritesTheStoredStageChoice() async {
        let state = await heroLoader(locked).load(sourceID: source, kind: .vod)
        guard case let .content(groups, selected) = state else { Issue.record("Inhalt erwartet"); return }
        #expect(groups.map(\.groupTitle) == ["Kino"])
        #expect(selected.groupTitle == "Kino")
        #expect(HeroGroupSelectionStore.stored(sourceID: source) == .selected(groupTitle: "Privat"))
    }

    /// Ohne greifende Sperre bleibt alles beim Alten: die Kategorie ist wählbar, nichts wird geändert.
    @Test func withoutAnEnforcingLockTheLockedCategoryIsListedAndKept() async {
        for scope in [ContentLockScope.off, ContentLockScope(snapshot: .unlocked)] {
            let state = await heroLoader(scope).load(sourceID: source, kind: .vod)
            guard case let .content(groups, selected) = state else { Issue.record("Inhalt erwartet"); return }
            #expect(Set(groups.map(\.groupTitle)) == ["Privat", "Kino"])
            #expect(selected.groupTitle == "Privat")
            #expect(HeroGroupSelectionStore.stored(sourceID: source) == .selected(groupTitle: "Privat"))
        }
    }

    /// Gegenprobe: Der Weg schreibt sehr wohl, wenn die gespeicherte Kategorie wirklich fehlt und keine
    /// Sperre greift — die Tests oben beweisen also etwas.
    @Test func aRealFallbackWithoutLockIsStillPersisted() async {
        HeroGroupSelectionStore.set(groupTitle: "Weg", sourceID: source)
        _ = await heroLoader(.off).load(sourceID: source, kind: .vod)
        #expect(HeroGroupSelectionStore.stored(sourceID: source) != .selected(groupTitle: "Weg"))
    }

    @Test func theListLoaderFiltersWithTheLockScope() async {
        let loader = DiscoverGroupSelectionListLoader.live(modelContainer: container, lockScope: { locked })
        let state = await loader.load(sourceID: source, kind: .vod)
        guard case let .content(groups) = state else { Issue.record("Inhalt erwartet"); return }
        #expect(groups.map(\.groupTitle) == ["Kino"])
        let everything = DiscoverGroupSelectionListLoader.live(
            modelContainer: container, lockScope: { ContentLockScope(snapshot: .lockEverything) }
        )
        #expect(await everything.load(sourceID: source, kind: .vod) == .empty)
    }

    /// Zwischen Gruppenlesung und Reparatur wird entsperrt: Der Rückfall stammt aus einer gesperrten
    /// Lesung und wird nie festgeschrieben; die gespeicherte Wahl bleibt „Privat".
    @Test func unlockingBetweenTheReadAndTheRepairNeverPersistsALockFallback() async {
        let calls = Mutex(0)
        let scopes: DiscoverLockScopeProvider = { [locked] in
            let n = calls.withLock { value -> Int in value += 1; return value }
            return n == 1 ? locked : .off
        }
        let loader = DiscoverGroupSelectionLoader.live(modelContainer: container, surface: .heroStage, lockScope: scopes)
        let state = await loader.load(sourceID: source, kind: .vod)
        guard case let .content(_, selected) = state else { Issue.record("Inhalt erwartet"); return }
        #expect(selected.groupTitle == "Kino")
        #expect(HeroGroupSelectionStore.stored(sourceID: source) == .selected(groupTitle: "Privat"))
    }
}
