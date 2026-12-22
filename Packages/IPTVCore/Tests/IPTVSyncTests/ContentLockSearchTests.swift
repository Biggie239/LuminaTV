import Foundation
import SwiftData
import Testing
import IPTVModels
@testable import IPTVSync

/// B-876 PR 7: Die Suche verbirgt Gesperrtes, bevor der Deckel greift. Das Alphabet gegen die
/// Sitzungszustände; dazu das Zusammenspiel mit dem B-838-Schalter.
@MainActor
struct ContentLockSearchTests {
    private let source = UUID()

    private func makeContainer() throws -> ModelContainer {
        try ModelContainerFactory.makeInMemoryContainer()
    }

    private func channel(
        _ container: ModelContainer, id: String, kind: ChannelKind, group: String?
    ) {
        container.mainContext.insert(CachedChannel(
            streamID: id, name: "Treffer \(id)", groupTitle: group, kind: kind, sourceID: source
        ))
    }

    private func group(_ container: ModelContainer, kind: ChannelKind, title: String?, adult: Int = 0) {
        container.mainContext.insert(CachedChannelGroup(
            sourceID: source, kind: kind, groupTitle: title, channelCount: 10, adultChannelCount: adult
        ))
    }

    private func key(_ title: String?, _ kind: ChannelKind = .vod) -> HiddenGroupKey {
        HiddenGroupKey(sourceID: source, kind: kind, groupTitle: title)
    }

    private func list(
        recognized: Bool = true, locked: Set<HiddenGroupKey> = [], exempt: Set<HiddenGroupKey> = [],
        channels: Set<LockedChannelKey> = []
    ) -> ContentLockList {
        ContentLockList(
            locksRecognizedAdult: recognized, lockedGroups: locked, exemptGroups: exempt, lockedChannels: channels
        )!
    }

    private func search(
        _ container: ModelContainer, _ locks: ContentLockSnapshot, excludesAdult: Bool = false, limit: Int = 30
    ) async throws -> SearchResults {
        try container.mainContext.save()
        return try await CatalogSearcher.make(modelContainer: container).search(
            query: "treffer", visibleSourceIDs: [source], limitPerKind: limit,
            excludesAdultGroups: excludesAdult, locks: locks
        )
    }

    private func seed(_ container: ModelContainer) {
        channel(container, id: "1", kind: .vod, group: "Kino")
        channel(container, id: "2", kind: .vod, group: "Privat")
        channel(container, id: "3", kind: .vod, group: "XXX Movies")
        group(container, kind: .vod, title: "Kino")
        group(container, kind: .vod, title: "Privat")
        group(container, kind: .vod, title: "XXX Movies")
    }

    private func ids(_ results: SearchResults) -> [String] { results.movies.map(\.streamID).sorted() }

    @Test func noPINAndOpenSessionFindEverything() async throws {
        let container = try makeContainer()
        seed(container)
        #expect(ids(try await search(container, .off)) == ["1", "2", "3"])
        #expect(ids(try await search(container, .unlocked)) == ["1", "2", "3"])
    }

    @Test func lockedSessionHidesLockedAndRecognizedCategories() async throws {
        let container = try makeContainer()
        seed(container)
        let snapshot = ContentLockSnapshot.enforced(list(locked: [key("Privat")]))
        #expect(ids(try await search(container, snapshot)) == ["1"])
    }

    @Test func releasedRecognizedCategoryIsFoundButExplicitLockWins() async throws {
        let container = try makeContainer()
        seed(container)
        let released = ContentLockSnapshot.enforced(list(exempt: [key("XXX Movies")]))
        #expect(ids(try await search(container, released)) == ["1", "2", "3"])
        let both = ContentLockSnapshot.enforced(list(locked: [key("XXX Movies")], exempt: [key("XXX Movies")]))
        #expect(ids(try await search(container, both)) == ["1", "2"])
    }

    @Test func recognitionSwitchedOffKeepsExplicitLocksOnly() async throws {
        let container = try makeContainer()
        seed(container)
        let snapshot = ContentLockSnapshot.enforced(list(recognized: false, locked: [key("Privat")]))
        #expect(ids(try await search(container, snapshot)) == ["1", "3"])
    }

    @Test func singleLockedChannelFallsOutOfLiveHitsAndFavorites() async throws {
        let container = try makeContainer()
        channel(container, id: "7", kind: .live, group: "Sport")
        channel(container, id: "8", kind: .live, group: "Sport")
        group(container, kind: .live, title: "Sport")
        container.mainContext.insert(FavoriteChannel(channelStreamID: "7", sourceID: source, kind: .live))
        let locked = LockedChannelKey(sourceID: source, kind: .live, streamID: "7")
        let snapshot = ContentLockSnapshot.enforced(list(channels: [locked]))
        let result = try await search(container, snapshot)
        #expect(result.live.map(\.streamID) == ["8"])
        #expect(result.favoriteChannelIDs.isEmpty)
    }

    @Test func unreadableStateFindsNothing() async throws {
        let container = try makeContainer()
        seed(container)
        #expect(try await search(container, .lockEverything).isEmpty)
    }

    /// Verborgenes verdrängt keine sichtbaren Treffer: Der Ausschluss greift vor dem Deckel.
    @Test func lockedHitsDoNotConsumeTheLimit() async throws {
        let container = try makeContainer()
        for index in 0..<5 { channel(container, id: "a\(index)", kind: .vod, group: "Privat") }
        channel(container, id: "z", kind: .vod, group: "Kino")
        group(container, kind: .vod, title: "Privat")
        group(container, kind: .vod, title: "Kino")
        let snapshot = ContentLockSnapshot.enforced(list(locked: [key("Privat")]))
        #expect(ids(try await search(container, snapshot, limit: 1)) == ["z"])
    }

    // MARK: - B-838-Schalter

    @Test func lockWinsOverTheSwitchWhileLockedAndTheSwitchWorksWhileOpen() async throws {
        let container = try makeContainer()
        seed(container)
        let enforced = ContentLockSnapshot.enforced(list(locked: [key("Privat")]))
        // Schalter aus, Sperre greift trotzdem.
        #expect(ids(try await search(container, enforced, excludesAdult: false)) == ["1"])
        // Offene Sitzung: Der Schalter wirkt wie bisher.
        #expect(ids(try await search(container, .unlocked, excludesAdult: true)) == ["1", "2"])
        #expect(ids(try await search(container, .unlocked, excludesAdult: false)) == ["1", "2", "3"])
        // Ohne PIN ebenso.
        #expect(ids(try await search(container, .off, excludesAdult: true)) == ["1", "2"])
    }
}
