import Foundation
import Testing
import IPTVModels
@testable import IPTVSync

@Suite struct HeroGroupSelectionPersistenceTests {
    private enum TestError: Error {
        case userDefaultsUnavailable
    }

    private let sourceID = UUID(uuidString: "00000000-0000-0000-0000-000000000001") ?? UUID()

    private func makeDefaults() throws -> UserDefaults {
        let suiteName = "HeroGroupSelectionPersistenceTests.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suiteName) else {
            throw TestError.userDefaultsUnavailable
        }
        defaults.removePersistentDomain(forName: suiteName)
        return defaults
    }

    @Test func storageKeysIsolateSourcesAndStayOnVOD() {
        let otherSource = UUID(uuidString: "00000000-0000-0000-0000-000000000002") ?? UUID()
        let first = HeroGroupSelectionStorageKey(sourceID: sourceID)
        let second = HeroGroupSelectionStorageKey(sourceID: otherSource)
        let discover = DiscoverGroupSelectionStorageKey(sourceID: sourceID, kind: .vod)

        #expect(first.rawValue != second.rawValue)
        #expect(first.rawValue != discover.rawValue)
        #expect(first.rawValue.contains("heroGroupSelection."))
        #expect(first.rawValue.hasSuffix(".\(ChannelKind.vod.rawValue)"))
    }

    @Test func persistenceIsolatesSourcesAndLeavesDiscoverUntouched() throws {
        let defaults = try makeDefaults()
        let otherSource = UUID(uuidString: "00000000-0000-0000-0000-000000000002") ?? UUID()

        HeroGroupSelectionPersistence.set(
            groupTitle: "Action", sourceID: sourceID, defaults: defaults
        )

        #expect(HeroGroupSelectionPersistence.stored(sourceID: sourceID, defaults: defaults)
            == .selected(groupTitle: "Action"))
        #expect(HeroGroupSelectionPersistence.stored(sourceID: otherSource, defaults: defaults)
            == .unset)
        #expect(DiscoverGroupSelectionPersistence.stored(
            sourceID: sourceID, kind: .vod, defaults: defaults
        ) == .unset)
    }

    @Test func persistenceRoundTripsExplicitUngroupedSelection() throws {
        let defaults = try makeDefaults()

        HeroGroupSelectionPersistence.set(
            groupTitle: nil, sourceID: sourceID, defaults: defaults
        )

        #expect(HeroGroupSelectionPersistence.stored(sourceID: sourceID, defaults: defaults)
            == .selected(groupTitle: nil))
    }

    @Test func unchangedPersistenceDoesNotIncreaseRevision() throws {
        let defaults = try makeDefaults()
        HeroGroupSelectionPersistence.set(
            groupTitle: "Action", sourceID: sourceID, defaults: defaults
        )
        let revision = defaults.integer(forKey: HeroGroupSelectionPersistence.revisionKey)

        HeroGroupSelectionPersistence.set(
            groupTitle: "Action", sourceID: sourceID, defaults: defaults
        )

        #expect(defaults.integer(forKey: HeroGroupSelectionPersistence.revisionKey) == revision)
    }

    @Test func changedPersistenceIncreasesRevisionExactlyOnce() throws {
        let defaults = try makeDefaults()
        HeroGroupSelectionPersistence.set(
            groupTitle: "Action", sourceID: sourceID, defaults: defaults
        )
        let revision = defaults.integer(forKey: HeroGroupSelectionPersistence.revisionKey)

        HeroGroupSelectionPersistence.set(
            groupTitle: "Drama", sourceID: sourceID, defaults: defaults
        )

        #expect(defaults.integer(forKey: HeroGroupSelectionPersistence.revisionKey) == revision + 1)
    }

    @Test func corruptedPersistenceReadsAsUnset() throws {
        let defaults = try makeDefaults()
        let key = HeroGroupSelectionStorageKey(sourceID: sourceID).rawValue
        defaults.set(Data([0xFF]), forKey: key)

        #expect(HeroGroupSelectionPersistence.stored(sourceID: sourceID, defaults: defaults)
            == .unset)
    }

    @Test func heroRevisionKeyDiffersFromDiscoverRevisionKey() {
        #expect(
            HeroGroupSelectionPersistence.revisionKey
                != DiscoverGroupSelectionPersistence.revisionKey
        )
    }

    @Test func unsetStateNeverRepairsInheritedFallback() {
        #expect(!HeroGroupSelectionPersistence.shouldRepairStaleSelection(
            stored: .unset, shouldPersist: true
        ))
        #expect(!HeroGroupSelectionPersistence.shouldRepairStaleSelection(
            stored: .unset, shouldPersist: false
        ))
    }

    @Test func explicitSelectionRepairsOnlyWhenResolverRequestsPersist() {
        #expect(HeroGroupSelectionPersistence.shouldRepairStaleSelection(
            stored: .selected(groupTitle: "Action"), shouldPersist: true
        ))
        #expect(HeroGroupSelectionPersistence.shouldRepairStaleSelection(
            stored: .selected(groupTitle: nil), shouldPersist: true
        ))
        #expect(!HeroGroupSelectionPersistence.shouldRepairStaleSelection(
            stored: .selected(groupTitle: "Action"), shouldPersist: false
        ))
    }
}
