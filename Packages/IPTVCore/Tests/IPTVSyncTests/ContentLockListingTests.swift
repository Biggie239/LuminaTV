import Foundation
import SwiftData
import Testing
import IPTVModels
@testable import IPTVSync

/// B-876 PR 7: Kategorielisten verbergen Gesperrtes beim Bauen (Schicht B). Das Alphabet:
/// gesperrt, erkannt, freigegeben, einzeln gesperrt, „alles gesperrt" gegen die Sitzungszustände
/// (keine PIN, gesperrt, offen, nicht lesbar).
@MainActor
struct ContentLockListingTests {
    private let source = UUID()

    private func makeContainer() throws -> ModelContainer {
        try ModelContainerFactory.makeInMemoryContainer()
    }

    private func group(
        _ container: ModelContainer, kind: ChannelKind = .vod, title: String?, count: Int = 10, adult: Int = 0
    ) {
        container.mainContext.insert(CachedChannelGroup(
            sourceID: source, kind: kind, groupTitle: title, channelCount: count, adultChannelCount: adult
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

    private func listing(
        _ container: ModelContainer, _ scope: ContentLockScope, kind: ChannelKind = .vod
    ) async throws -> ChannelGroupListing {
        try container.mainContext.save()
        return try await ChannelCacheRepository.make(modelContainer: container)
            .groupListing(sourceIDs: [source], kind: kind, locks: scope)
    }

    private func titles(_ listing: ChannelGroupListing) -> [String?] { listing.summaries.map(\.groupTitle) }

    private func seed(_ container: ModelContainer) {
        group(container, title: "Kino")
        group(container, title: "Privat")
        group(container, title: "XXX Movies")
        group(container, title: nil)
    }

    // MARK: - Alphabet

    @Test func noPINListsEverythingWithoutAnyMarking() async throws {
        let container = try makeContainer()
        seed(container)
        let result = try await listing(container, .off)
        #expect(titles(result) == [nil, "Kino", "Privat", "XXX Movies"])
        #expect(result.hasLockedContent == false)
        #expect(result.summaries.allSatisfy { !$0.isLocked })
    }

    @Test func lockedSessionHidesLockedAndRecognizedCategories() async throws {
        let container = try makeContainer()
        seed(container)
        let scope = ContentLockScope(snapshot: .enforced(list(locked: [key("Privat")])))
        let result = try await listing(container, scope)
        #expect(titles(result) == [nil, "Kino"])
        #expect(result.hasLockedContent)
    }

    @Test func releasedRecognizedCategoryStaysButExplicitLockWins() async throws {
        let container = try makeContainer()
        seed(container)
        let released = ContentLockScope(snapshot: .enforced(list(exempt: [key("XXX Movies")])))
        #expect(titles(try await listing(container, released)) == [nil, "Kino", "Privat", "XXX Movies"])
        let both = ContentLockScope(snapshot: .enforced(list(
            locked: [key("XXX Movies")], exempt: [key("XXX Movies")]
        )))
        let result = try await listing(container, both)
        #expect(titles(result) == [nil, "Kino", "Privat"])
        #expect(result.hasLockedContent)
    }

    @Test func switchingRecognitionOffKeepsOnlyExplicitLocks() async throws {
        let container = try makeContainer()
        seed(container)
        let scope = ContentLockScope(snapshot: .enforced(list(recognized: false)))
        let result = try await listing(container, scope)
        #expect(titles(result) == [nil, "Kino", "Privat", "XXX Movies"])
        #expect(result.hasLockedContent == false)
    }

    @Test func lockedGroupWithEmptyTitleIsTheNilBucket() async throws {
        let container = try makeContainer()
        group(container, title: "")
        group(container, title: "Kino")
        let scope = ContentLockScope(snapshot: .enforced(list(locked: [key(nil)])))
        let result = try await listing(container, scope)
        #expect(titles(result) == ["Kino"])
    }

    @Test func singleLockedChannelDoesNotHideItsCategory() async throws {
        let container = try makeContainer()
        group(container, kind: .live, title: "Sport")
        let channel = LockedChannelKey(sourceID: source, kind: .live, streamID: "7")
        let scope = ContentLockScope(snapshot: .enforced(list(channels: [channel])))
        let result = try await listing(container, scope, kind: .live)
        #expect(titles(result) == ["Sport"])
        #expect(result.hasLockedContent == false)
    }

    @Test func openSessionShowsEverythingWithLocksMarkedOnlyWhenMarkingIsGiven() async throws {
        let container = try makeContainer()
        seed(container)
        let plain = try await listing(container, ContentLockScope(snapshot: .unlocked))
        #expect(titles(plain) == [nil, "Kino", "Privat", "XXX Movies"])
        #expect(plain.summaries.allSatisfy { !$0.isLocked })
        #expect(plain.hasLockedContent == false)

        let marking = list(locked: [key("Privat")])
        let marked = try await listing(container, ContentLockScope(snapshot: .unlocked, marking: marking))
        #expect(titles(marked) == [nil, "Kino", "Privat", "XXX Movies"])
        #expect(marked.summaries.filter(\.isLocked).compactMap(\.groupTitle).sorted() == ["Privat", "XXX Movies"])
        #expect(marked.hasLockedContent == false)
    }

    @Test func unreadableStateListsNothingAndReadsNothing() async throws {
        let container = try makeContainer()
        seed(container)
        let result = try await listing(container, ContentLockScope(snapshot: .lockEverything))
        #expect(result.summaries.isEmpty)
        #expect(result.hasLockedContent)
    }

    @Test func hiddenCategoryWinsAndRaisesNoLockedContentRow() async throws {
        let container = try makeContainer()
        group(container, title: "Kino")
        group(container, title: "Privat")
        container.mainContext.insert(HiddenGroup(sourceID: source, kind: .vod, groupTitle: "Privat"))
        let scope = ContentLockScope(snapshot: .enforced(list(locked: [key("Privat")])))
        let result = try await listing(container, scope)
        #expect(titles(result) == ["Kino"])
        #expect(result.hasLockedContent == false)
    }

    @Test func otherKindsAreNotAffectedByTheirOwnLocks() async throws {
        let container = try makeContainer()
        group(container, kind: .vod, title: "Privat")
        group(container, kind: .series, title: "Privat")
        let scope = ContentLockScope(snapshot: .enforced(list(locked: [key("Privat", .vod)])))
        #expect(titles(try await listing(container, scope, kind: .vod)).isEmpty)
        #expect(titles(try await listing(container, scope, kind: .series)) == ["Privat"])
    }

    @Test func groupsIsTheSummariesOfTheListing() async throws {
        let container = try makeContainer()
        seed(container)
        try container.mainContext.save()
        let scope = ContentLockScope(snapshot: .enforced(list(locked: [key("Privat")])))
        let cache = ChannelCacheRepository.make(modelContainer: container)
        let plain = try await cache.groups(sourceIDs: [source], kind: .vod, locks: scope)
        #expect(plain.map(\.groupTitle) == [nil, "Kino"])
        #expect(try await cache.liveGroups(sourceIDs: [source], locks: scope).isEmpty)
    }
}
