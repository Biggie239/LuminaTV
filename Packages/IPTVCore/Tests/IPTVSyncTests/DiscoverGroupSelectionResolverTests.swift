import Foundation
import Testing
import IPTVModels
@testable import IPTVSync

@Suite struct DiscoverGroupSelectionResolverTests {
    private enum TestError: Error {
        case userDefaultsUnavailable
    }

    private let sourceID = UUID(uuidString: "00000000-0000-0000-0000-000000000001") ?? UUID()

    private func group(_ title: String?, count: Int) -> ChannelGroupSummary {
        ChannelGroupSummary(sourceID: sourceID, groupTitle: title, channelCount: count)
    }

    private func makeDefaults() throws -> UserDefaults {
        let suiteName = "DiscoverGroupSelectionResolverTests.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suiteName) else {
            throw TestError.userDefaultsUnavailable
        }
        defaults.removePersistentDomain(forName: suiteName)
        return defaults
    }

    @Test func unsetSelectionFallsBackToLargestGroupAndRequestsPersistence() {
        let result = DiscoverGroupSelectionResolver.resolve(
            available: [group("Drama", count: 4), group("Action", count: 9)],
            stored: .unset
        )

        #expect(result.selected == group("Action", count: 9))
        #expect(result.shouldPersist)
    }

    @Test func validStoredSelectionWinsEvenWhenAnotherGroupIsLarger() {
        let result = DiscoverGroupSelectionResolver.resolve(
            available: [group("Drama", count: 4), group("Action", count: 9)],
            stored: .selected(groupTitle: "Drama")
        )

        #expect(result.selected == group("Drama", count: 4))
        #expect(!result.shouldPersist)
    }

    @Test func explicitlySelectedUngroupedBucketWins() {
        let result = DiscoverGroupSelectionResolver.resolve(
            available: [group(nil, count: 2), group("Action", count: 9)],
            stored: .selected(groupTitle: nil)
        )

        #expect(result.selected == group(nil, count: 2))
        #expect(!result.shouldPersist)
    }

    @Test func staleSelectionFallsBackAndRequestsPersistence() {
        let result = DiscoverGroupSelectionResolver.resolve(
            available: [group("Drama", count: 4), group("Action", count: 9)],
            stored: .selected(groupTitle: "Removed")
        )

        #expect(result.selected == group("Action", count: 9))
        #expect(result.shouldPersist)
    }

    @Test func tieBreaksByEarlierNameAndPlacesUngroupedLast() {
        let available = [
            group(nil, count: 9),
            group("Zulu", count: 9),
            group("Action", count: 9)
        ]

        let result = DiscoverGroupSelectionResolver.resolve(available: available, stored: .unset)

        #expect(result.selected == group("Action", count: 9))
        #expect(result.shouldPersist)
    }

    @Test func rawStringTieBreaksWhenNaturalComparisonCollides() {
        let result = DiscoverGroupSelectionResolver.resolve(
            available: [group("Zulu", count: 9), group("Alpha", count: 9)],
            stored: .unset,
            localizedComparison: { _, _ in .orderedSame }
        )

        #expect(result.selected == group("Alpha", count: 9))
    }

    @Test func emptyGroupsReturnNilWithoutOverwritingStoredChoice() {
        let unset = DiscoverGroupSelectionResolver.resolve(available: [], stored: .unset)
        let selected = DiscoverGroupSelectionResolver.resolve(
            available: [], stored: .selected(groupTitle: "Drama")
        )

        #expect(unset.selected == nil)
        #expect(!unset.shouldPersist)
        #expect(selected.selected == nil)
        #expect(!selected.shouldPersist)
    }

    @Test func storageKeysIsolateSourceAndKind() {
        let otherSource = UUID(uuidString: "00000000-0000-0000-0000-000000000002") ?? UUID()
        let vod = DiscoverGroupSelectionStorageKey(sourceID: sourceID, kind: .vod)
        let series = DiscoverGroupSelectionStorageKey(sourceID: sourceID, kind: .series)
        let otherSourceVOD = DiscoverGroupSelectionStorageKey(sourceID: otherSource, kind: .vod)

        #expect(vod.rawValue != series.rawValue)
        #expect(vod.rawValue != otherSourceVOD.rawValue)
        #expect(series.rawValue != otherSourceVOD.rawValue)
    }

    @Test func encodedStateDistinguishesUnsetUngroupedAndRealTitles() throws {
        let encoder = JSONEncoder()
        let decoder = JSONDecoder()
        let states: [DiscoverGroupSelectionState] = [
            .unset,
            .selected(groupTitle: nil),
            .selected(groupTitle: "__ungrouped__")
        ]

        let encoded = try states.map { try encoder.encode($0) }
        let roundTrips = try encoded.map { try decoder.decode(DiscoverGroupSelectionState.self, from: $0) }

        #expect(roundTrips == states)
        #expect(Set(encoded).count == states.count)
    }

    @Test func persistenceIsolatesSourceAndKind() throws {
        let defaults = try makeDefaults()
        let otherSource = UUID(uuidString: "00000000-0000-0000-0000-000000000002") ?? UUID()

        DiscoverGroupSelectionPersistence.set(
            groupTitle: "Action", sourceID: sourceID, kind: .vod, defaults: defaults
        )

        #expect(DiscoverGroupSelectionPersistence.stored(sourceID: sourceID, kind: .vod, defaults: defaults)
            == .selected(groupTitle: "Action"))
        #expect(DiscoverGroupSelectionPersistence.stored(sourceID: sourceID, kind: .series, defaults: defaults)
            == .unset)
        #expect(DiscoverGroupSelectionPersistence.stored(sourceID: otherSource, kind: .vod, defaults: defaults)
            == .unset)
    }

    @Test func persistenceRoundTripsExplicitUngroupedSelection() throws {
        let defaults = try makeDefaults()

        DiscoverGroupSelectionPersistence.set(
            groupTitle: nil, sourceID: sourceID, kind: .vod, defaults: defaults
        )

        #expect(DiscoverGroupSelectionPersistence.stored(sourceID: sourceID, kind: .vod, defaults: defaults)
            == .selected(groupTitle: nil))
    }

    @Test func unchangedPersistenceDoesNotIncreaseRevision() throws {
        let defaults = try makeDefaults()
        DiscoverGroupSelectionPersistence.set(
            groupTitle: "Action", sourceID: sourceID, kind: .vod, defaults: defaults
        )
        let revision = defaults.integer(forKey: DiscoverGroupSelectionPersistence.revisionKey)

        DiscoverGroupSelectionPersistence.set(
            groupTitle: "Action", sourceID: sourceID, kind: .vod, defaults: defaults
        )

        #expect(defaults.integer(forKey: DiscoverGroupSelectionPersistence.revisionKey) == revision)
    }

    @Test func changedPersistenceIncreasesRevisionExactlyOnce() throws {
        let defaults = try makeDefaults()
        DiscoverGroupSelectionPersistence.set(
            groupTitle: "Action", sourceID: sourceID, kind: .vod, defaults: defaults
        )
        let revision = defaults.integer(forKey: DiscoverGroupSelectionPersistence.revisionKey)

        DiscoverGroupSelectionPersistence.set(
            groupTitle: "Drama", sourceID: sourceID, kind: .vod, defaults: defaults
        )

        #expect(defaults.integer(forKey: DiscoverGroupSelectionPersistence.revisionKey) == revision + 1)
    }

    @Test func corruptedPersistenceReadsAsUnset() throws {
        let defaults = try makeDefaults()
        let key = DiscoverGroupSelectionStorageKey(sourceID: sourceID, kind: .vod).rawValue
        defaults.set(Data([0xFF]), forKey: key)

        #expect(DiscoverGroupSelectionPersistence.stored(sourceID: sourceID, kind: .vod, defaults: defaults)
            == .unset)
    }
}
