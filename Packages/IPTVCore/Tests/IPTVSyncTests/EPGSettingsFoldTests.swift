import Foundation
import Testing
import IPTVModels
@testable import IPTVSync

/// B-905 PR 1: `EPGSettings.fold` ist eine reine Funktion der Zeilenmenge (Plan §3.2, §9.1).
@Suite struct EPGSettingsFoldTests {
    /// Ein Vorrat gemischter Zeilen über drei Quellen und zwei Playlists, mit gewollten Gleichständen.
    private func pool(seed: UInt64) -> [EPGChangeRow] {
        var rng = SeededGenerator(seed: seed)
        let entries = (0..<3).map { _ in rng.uuid() }
        let playlists = [rng.uuid(), rng.uuid()]
        var rows: [EPGChangeRow] = []
        for (position, entry) in entries.enumerated() {
            rows.append(epgRow(position == 0 ? .create : .adopt, entry, at: Double(rng.next() % 4),
                               name: "N\(position)", version: rng.uuid(), flag: true, index: position,
                               playlist: position == 0 ? nil : playlists[0], id: rng.uuid()))
        }
        let kinds: [EPGChangeKind] = [.name, .address, .enabled, .interval, .order, .delete,
                                      .providerEnabled, .providerInterval]
        for _ in 0..<40 {
            let kind = kinds[Int(rng.next() % UInt64(kinds.count))]
            let entry = kind == .providerEnabled || kind == .providerInterval
                ? playlists[Int(rng.next() % 2)] : entries[Int(rng.next() % 3)]
            // Zeit nur aus wenigen Werten, damit Gleichstände vorkommen.
            rows.append(epgRow(kind, entry, counter: Int(rng.next() % 4), at: Double(rng.next() % 3),
                               name: "X\(rng.next() % 5)", version: rng.uuid(), flag: rng.next() % 2 == 0,
                               hours: [0, 6, 12][Int(rng.next() % 3)], index: Int(rng.next() % 3), id: rng.uuid()))
        }
        rows.append(epgRow(.name, entries[0], counter: 1, name: "unbekannt-art").withKind("zukunft"))
        return rows
    }

    @Test func resultIsTheSameForEveryPermutation() {
        for seed in 1...6 {
            let rows = pool(seed: UInt64(seed))
            let baseline = EPGSettings.fold(rows)
            var rng = SeededGenerator(seed: UInt64(seed) &* 77)
            for _ in 0..<60 {
                #expect(EPGSettings.fold(rows.shuffled(using: &rng)) == baseline)
            }
        }
    }

    @Test func everySubsetYieldsAValidState() {
        for seed in 1...6 {
            let rows = pool(seed: UInt64(seed))
            var rng = SeededGenerator(seed: UInt64(seed) &* 131)
            for _ in 0..<120 {
                let subset = rows.filter { _ in rng.next() % 3 != 0 }
                let state = EPGSettings.fold(subset)
                #expect(state.effectiveEntries.count <= EPGSettings.maxEffectiveSources)
                #expect(state.effectiveEntries.allSatisfy { $0.isEnabled && !$0.isDeleted })
                #expect(Set(state.entries.map(\.entryID)).count == state.entries.count)
                let order = state.entries.map { ($0.sortIndex, $0.entryID) }
                #expect(order.indices.dropFirst().allSatisfy { index in
                    order[index - 1].0 < order[index].0
                        || (order[index - 1].0 == order[index].0 && epgUUIDPrecedes(order[index - 1].1, order[index].1))
                })
                let created = Set(subset.filter { $0.kindRaw == "create" || $0.kindRaw == "adopt" }.map(\.entryID))
                #expect(Set(state.entries.map(\.entryID)) == created)
            }
        }
    }

    @Test func aDeleteRowCannotBeUndoneByAnyOtherRow() {
        for seed in 1...6 {
            let rows = pool(seed: UInt64(seed))
            let target = rows[0].entryID
            let delete = epgRow(.delete, target, counter: 1, at: -50)
            var rng = SeededGenerator(seed: UInt64(seed) &* 9)
            for _ in 0..<80 {
                var subset = rows.filter { _ in rng.next() % 2 == 0 }
                subset.append(delete)
                // Zusätzlich Gegenzeilen mit höchstem Zähler und spätester Uhr.
                subset.append(epgRow(.enabled, target, counter: 99, at: 9_999, flag: true))
                subset.append(epgRow(.adopt, target, at: 9_999, name: "neu", flag: true, index: 0, playlist: UUID()))
                #expect(EPGSettings.fold(subset).entry(target)?.isDeleted == true)
                #expect(EPGSettings.fold(subset).deletedEntryIDs.contains(target))
            }
        }
    }

    @Test func anExplicitChangeBeatsEveryInitialValue() {
        let entry = UUID()
        for offset in [-86_400.0, 0, 86_400.0 * 2] {
            let initial = epgRow(.adopt, entry, at: 86_400, name: "Start", flag: true, index: 0, playlist: UUID())
            let change = epgRow(.name, entry, counter: 1, at: offset, name: "Eigen")
            #expect(EPGSettings.fold([initial, change]).entry(entry)?.name == "Eigen")
            #expect(EPGSettings.fold([change, initial]).entry(entry)?.name == "Eigen")
        }
    }

    @Test func unknownKindsAndRowsWithoutTheirValueAreSkipped() {
        let entry = UUID()
        let rows = [
            epgRow(.create, entry, name: "A", flag: true, index: 0),
            epgRow(.name, entry, counter: 5, name: "Neuere Art").withKind("zukunft"),
            epgRow(.name, entry, counter: 6, name: nil)
        ]
        #expect(EPGSettings.fold(rows).entry(entry)?.name == "A")
    }

    @Test func duplicatesCountOnce() {
        let entry = UUID()
        let create = epgRow(.create, entry, name: "A", flag: true, index: 0)
        let state = EPGSettings.fold([create, create, create])
        #expect(state.entries.count == 1)
        #expect(state.rowCount == 1)
    }

    @Test func conflictingDuplicatesAreDecidedByContentNotByArrival() {
        let entry = UUID(), shared = UUID(), versionA = UUID(), versionB = UUID()
        let create = epgRow(.create, entry, name: "A", flag: true, index: 0)
        let one = epgRow(.name, entry, counter: 1, at: 5, name: "Eins", id: shared)
        var two = epgRow(.address, entry, counter: 1, at: 5, version: versionA, id: shared)
        two.flag = true
        let three = epgRow(.name, entry, counter: 1, at: 5, name: "Zwei", version: versionB, id: shared)
        let candidates = [one, two, three]
        let expected = EPGSettings.fold([create] + candidates)
        for order in [[0, 1, 2], [2, 1, 0], [1, 0, 2], [1, 2, 0], [0, 2, 1], [2, 0, 1]] {
            #expect(EPGSettings.fold([create] + order.map { candidates[$0] }) == expected)
            #expect(EPGSettings.fold(order.map { candidates[$0] } + [create]) == expected)
        }
        // Gleiche Kennung mit abweichender Nutzlast, sonst identisch: ebenfalls reihenfolgeunabhängig.
        var alt = one; alt.displayName = "Anders"
        #expect(EPGSettings.fold([create, one, alt]) == EPGSettings.fold([create, alt, one]))
        var alt2 = one; alt2.sortIndex = 3
        #expect(EPGSettings.fold([create, one, alt2]) == EPGSettings.fold([create, alt2, one]))
        var alt3 = one; alt3.intervalHours = 6
        #expect(EPGSettings.fold([create, one, alt3]) == EPGSettings.fold([create, alt3, one]))
        var alt4 = one; alt4.legacyPlaylistSourceID = UUID()
        #expect(EPGSettings.fold([create, one, alt4]) == EPGSettings.fold([create, alt4, one]))
    }

    @Test func rowsBeforeTheirCreateDoNotMakeASourceExist() {
        let entry = UUID()
        let rows = [epgRow(.name, entry, counter: 1, name: "X"), epgRow(.delete, entry, counter: 1)]
        let state = EPGSettings.fold(rows)
        #expect(state.entries.isEmpty)
        #expect(state.deletedEntryIDs == [entry])
        // Kommt `create` später, gelten die früheren Zeilen — und die Löschung.
        #expect(EPGSettings.fold(rows + [epgRow(.create, entry, name: "A", flag: true, index: 0)])
            .entry(entry)?.isDeleted == true)
    }

    @Test func onlyTheFirstFiveEnabledSourcesAreEffective() {
        let ids = (0..<6).map { _ in UUID() }
        let rows = ids.enumerated().map { epgRow(.create, $1, name: "S\($0)", flag: true, index: $0) }
        let state = EPGSettings.fold(rows)
        #expect(state.effectiveEntries.map(\.entryID) == Array(ids.prefix(5)))
        #expect(state.entry(ids[5])?.isEnabled == true)
        #expect(state.entry(ids[5])?.isEffective == false)
        // Eine ausgeschaltete Quelle gibt ihren Platz frei.
        let off = rows + [epgRow(.enabled, ids[1], counter: 1, flag: false)]
        #expect(EPGSettings.fold(off).entry(ids[5])?.isEffective == true)
    }

    @Test func providerDefaultFollowsAdoptionAndExplicitRowWins() {
        let playlist = UUID(), entry = UUID()
        let adopt = epgRow(.adopt, entry, name: "A", flag: true, index: 0, playlist: playlist)
        #expect(EPGSettings.fold([]).providerIsEnabled(playlist: playlist))
        #expect(!EPGSettings.fold([adopt]).providerIsEnabled(playlist: playlist))
        #expect(EPGSettings.fold([adopt, epgRow(.delete, entry, counter: 1)]).providerIsEnabled(playlist: playlist))
        #expect(EPGSettings.fold([adopt, epgRow(.providerEnabled, playlist, counter: 1, flag: true)])
            .providerIsEnabled(playlist: playlist))
        #expect(EPGSettings.fold([adopt]).adoptedPlaylistIDs == [playlist])
    }

    @Test func providerRowsOfAnUnknownPlaylistHaveNoEffect() {
        let playlist = UUID()
        let row = epgRow(.providerEnabled, playlist, counter: 1, flag: false)
        #expect(EPGSettings.fold([row], livePlaylistIDs: []).providerEnabledByPlaylist.isEmpty)
        #expect(EPGSettings.fold([row], livePlaylistIDs: [playlist]).providerEnabledByPlaylist[playlist] == false)
    }

    @Test func nextCounterIsOnePastTheHighestKnown() {
        let entry = UUID()
        let rows = [
            epgRow(.create, entry, name: "A", flag: true, index: 0),
            epgRow(.name, entry, counter: 4, name: "B"),
            epgRow(.name, entry, counter: 2, name: "C")
        ]
        let state = EPGSettings.fold(rows)
        #expect(state.nextCounter(entryID: entry, attribute: .name) == 5)
        #expect(state.nextCounter(entryID: entry, attribute: .enabled) == 1)
    }
}

extension EPGChangeRow {
    func withKind(_ raw: String) -> EPGChangeRow { var copy = self; copy.kindRaw = raw; return copy }
}
