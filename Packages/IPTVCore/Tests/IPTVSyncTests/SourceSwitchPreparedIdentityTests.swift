import Foundation
import Testing
@testable import IPTVSync

@Suite struct SourceSwitchPreparedIdentityTests {
    @Test func matchingFavoritesMayReuseThePreparedSnapshot() {
        let first = UUID(uuidString: "00000000-0000-0000-0000-000000000001")!
        let second = UUID(uuidString: "00000000-0000-0000-0000-000000000002")!
        let prepared = SourceSwitchPreparedIdentity(
            favoriteIDs: [second, first], seriesHealRevision: 3
        )

        #expect(prepared.matches(
            currentFavoriteIDs: [first, second],
            currentHiddenGroupIDs: [],
            seriesHealRevision: 3
        ))
    }

    @Test func laterFavoriteChangeMustNotReuseThePreparedSnapshot() {
        let preparedID = UUID(uuidString: "00000000-0000-0000-0000-000000000001")!
        let currentID = UUID(uuidString: "00000000-0000-0000-0000-000000000002")!
        let prepared = SourceSwitchPreparedIdentity(favoriteIDs: [preparedID])

        #expect(prepared.matches(
            currentFavoriteIDs: [currentID], currentHiddenGroupIDs: []
        ) == false)
        #expect(prepared.matches(
            currentFavoriteIDs: [preparedID, currentID], currentHiddenGroupIDs: []
        ) == false)
        #expect(prepared.matches(
            currentFavoriteIDs: [], currentHiddenGroupIDs: []
        ) == false)
    }

    @Test func laterSeriesHealMustNotReuseThePreparedSnapshot() {
        let favoriteID = UUID(uuidString: "00000000-0000-0000-0000-000000000001")!
        let prepared = SourceSwitchPreparedIdentity(
            favoriteIDs: [favoriteID], seriesHealRevision: 1
        )

        #expect(prepared.matches(
            currentFavoriteIDs: [favoriteID],
            currentHiddenGroupIDs: [],
            seriesHealRevision: 2
        ) == false)
    }

    @Test func laterHiddenGroupChangeMustNotReuseThePreparedSnapshot() {
        let favoriteID = UUID(uuidString: "00000000-0000-0000-0000-000000000001")!
        let hiddenID = UUID(uuidString: "00000000-0000-0000-0000-0000000000aa")!
        let prepared = SourceSwitchPreparedIdentity(
            favoriteIDs: [favoriteID], hiddenGroupIDs: [hiddenID]
        )

        #expect(prepared.matches(
            currentFavoriteIDs: [favoriteID], currentHiddenGroupIDs: []
        ) == false)
        #expect(prepared.matches(
            currentFavoriteIDs: [favoriteID],
            currentHiddenGroupIDs: [UUID(uuidString: "00000000-0000-0000-0000-0000000000bb")!]
        ) == false)
        #expect(prepared.matches(
            currentFavoriteIDs: [favoriteID], currentHiddenGroupIDs: [hiddenID]
        ))
    }

    @Test func laterFavoriteGroupChangeMustNotReuseThePreparedSnapshot() {
        let favoriteID = UUID(uuidString: "00000000-0000-0000-0000-000000000001")!
        let groupID = UUID(uuidString: "00000000-0000-0000-0000-0000000000cc")!
        let prepared = SourceSwitchPreparedIdentity(
            favoriteIDs: [favoriteID], favoriteGroupIDs: [groupID]
        )

        #expect(prepared.matches(
            currentFavoriteIDs: [favoriteID], currentHiddenGroupIDs: []
        ) == false)
        #expect(prepared.matches(
            currentFavoriteIDs: [favoriteID], currentHiddenGroupIDs: [],
            currentFavoriteGroupIDs: [groupID]
        ))
    }
}
