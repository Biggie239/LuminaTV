import Foundation
import SwiftData
import Testing
import IPTVModels
@testable import IPTVSync

/// B-906: `ChannelCacheRepository.contentOverview` — Fenster, Gesamtzahl, Sperrstände und die
/// Zusage, dass `groupListing` unverändert bleibt.
@Suite struct ContentOverviewReadingTests {
    private let source = UUID()

    private func key(_ title: String?) -> HiddenGroupKey { OverviewFixture.key(source, title) }

    private func read(
        _ container: ModelContainer, scope: ContentLockScope = .off, offset: Int = 0, limit: Int = 100
    ) async throws -> ContentOverviewListing {
        try await ChannelCacheRepository.make(modelContainer: container).contentOverview(
            sourceID: source, kind: .vod, locks: scope, offset: offset, limit: limit
        )
    }

    private func seedMixed(_ container: ModelContainer) throws {
        try OverviewFixture.seed(container, source: source, groups: [
            ("Kino", 5), ("Privat", 7), ("XXX Movies", 9), (nil, 3), ("", 4), ("### Intern", 1)
        ])
    }

    @Test func keepsHiddenRowsAndFlagsThemAndFoldsDuplicates() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        try seedMixed(container)
        let hidden = HiddenGroupRepository.make(modelContainer: container)
        try await hidden.hide(sourceID: source, kind: .vod, groupTitle: "Kino")
        try await hidden.insertForTest(sourceID: source, kind: .vod, groupTitle: "Kino")
        try await hidden.insertForTest(sourceID: source, kind: .vod, groupTitle: "")

        let listing = try await read(container)
        #expect(listing.rows.map(\.key.groupTitle) == [nil, "Kino", "Privat", "XXX Movies"])
        #expect(listing.rows.map(\.isHidden) == [true, true, false, false])
        #expect(listing.totalCount == 4)
        #expect(listing.hiddenCount == 2)
    }

    @Test func windowAndTotalCount() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let groups = (1...250).map { (Optional("Kat \(String(format: "%03d", $0))"), $0) }
        try OverviewFixture.seed(container, source: source, groups: groups)

        let first = try await read(container, offset: 0, limit: 100)
        #expect(first.rows.count == 100)
        #expect(first.totalCount == 250)
        #expect(first.hasMore)
        #expect(first.rows.first?.key.groupTitle == "Kat 001")

        let last = try await read(container, offset: 200, limit: 100)
        #expect(last.rows.count == 50)
        #expect(!last.hasMore)
        #expect(last.rows.last?.key.groupTitle == "Kat 250")

        let beyond = try await read(container, offset: 900, limit: 100)
        #expect(beyond.rows.isEmpty)
        #expect(beyond.totalCount == 250)

        let capped = try await read(container, offset: 0, limit: 50_000)
        #expect(capped.rows.count == 250)
        let negative = try await read(container, offset: -5, limit: 0)
        #expect(negative.rows.isEmpty)
        #expect(negative.totalCount == 250)
    }

    @Test func enforcedWindowCountsOnlyWhatTheListShows() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        try seedMixed(container)
        let list = OverviewFixture.list(locked: [key("Privat")])
        let scope = ContentLockScope(snapshot: .enforced(list))
        let listing = try await read(container, scope: scope, offset: 0, limit: 1)
        // Gesamtzahl nach dem Sperrfilter: ohne „Privat" und ohne die erkannte Kategorie.
        #expect(listing.totalCount == 2)
        #expect(listing.rows.map(\.key.groupTitle) == [nil])
        let all = try await read(container, scope: scope)
        #expect(all.rows.map(\.key.groupTitle) == [nil, "Kino"])
    }

    @Test func openSessionShowsStatesAndStaleLocks() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        try seedMixed(container)
        let list = OverviewFixture.list(locked: [key("Privat"), key("Weg")], exempt: [key("XXX Movies")])
        let listing = try await read(container, scope: ContentLockScope(snapshot: .unlocked, marking: list))
        let states = Dictionary(uniqueKeysWithValues: listing.rows.map { ($0.key.groupTitle ?? "-", $0.lockState) })
        #expect(states["Privat"] == .locked)
        #expect(states["XXX Movies"] == .recognizedReleased)
        #expect(states["Kino"] == ContentOverviewRow.LockState.none)
        #expect(listing.staleLockedGroups == [key("Weg")])
    }

    @Test func lockEverythingReadsNothing() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        try seedMixed(container)
        let listing = try await read(container, scope: ContentLockScope(snapshot: .lockEverything))
        #expect(listing == .empty)
    }

    @Test func groupListingOfTheTabsStaysUnchangedAndKeepsHiddenOut() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        try seedMixed(container)
        let hidden = HiddenGroupRepository.make(modelContainer: container)
        try await hidden.hide(sourceID: source, kind: .vod, groupTitle: "Kino")
        let tabs = try await ChannelCacheRepository.make(modelContainer: container)
            .groupListing(sourceIDs: [source], kind: .vod, locks: .off)
        // Die Tabs verbergen Ausgeblendetes weiterhin; „Ohne Gruppe" steht zuerst.
        #expect(tabs.summaries.map(\.groupTitle).contains("Kino") == false)
        #expect(tabs.summaries.first?.groupTitle == nil)
        let lockEverything = try await ChannelCacheRepository.make(modelContainer: container)
            .groupListing(sourceIDs: [source], kind: .vod, locks: ContentLockScope(snapshot: .lockEverything))
        #expect(lockEverything.hasLockedContent)
        #expect(lockEverything.summaries.isEmpty)
    }
}
