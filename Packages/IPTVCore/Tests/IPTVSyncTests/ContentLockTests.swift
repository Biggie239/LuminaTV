import Foundation
import IPTVModels
import Testing
@testable import IPTVSync

private let sourceID = UUID(uuidString: "00000000-0000-0000-0000-0000000000A1")!
private let otherSourceID = UUID(uuidString: "00000000-0000-0000-0000-0000000000A2")!

private func key(_ title: String?, kind: ChannelKind = .vod, source: UUID = sourceID) -> HiddenGroupKey {
    HiddenGroupKey(sourceID: source, kind: kind, groupTitle: title)
}

@Suite struct ContentLockListTests {
    private func entries(_ count: Int) -> Set<HiddenGroupKey> {
        Set((0..<count).map { key("G\($0)") })
    }

    @Test func roundTripKeepsEverything() throws {
        let list = try #require(ContentLockList(
            locksRecognizedAdult: false, locksSettings: true,
            lockedGroups: [key("A"), key(nil, kind: .live)], exemptGroups: [key("B")],
            lockedChannels: [LockedChannelKey(sourceID: sourceID, kind: .live, streamID: "42")]
        ))
        #expect(ContentLockList.decode(try list.encoded()) == .list(list))
    }

    @Test(arguments: [(0, true), (1, true), (999, true), (1_000, true), (1_001, false)])
    func capCountsAllThreeSetsTogether(total: Int, accepted: Bool) {
        let groups = entries(total / 2)
        let exempt = Set((0..<(total - total / 2)).map { key("E\($0)") })
        #expect((ContentLockList(lockedGroups: groups, exemptGroups: exempt) != nil) == accepted)
    }

    @Test func channelsCountTowardTheCap() {
        let channels = Set((0..<1_001).map { LockedChannelKey(sourceID: sourceID, kind: .live, streamID: "\($0)") })
        #expect(ContentLockList(lockedChannels: channels) == nil)
    }

    @Test func oversizedStoredListIsUnreadableNotTruncated() throws {
        let json = try JSONSerialization.data(withJSONObject: Self.rawJSON(
            groups: (0..<1_001).map { ["sourceID": sourceID.uuidString, "kind": "vod", "groupTitle": "G\($0)"] }
        ))
        #expect(ContentLockList.decode(json) == .unreadable)
    }

    @Test(arguments: [0, 2, 99, -1])
    func unknownVersionIsReportedAndNeverOverwritable(version: Int) throws {
        let json = try JSONSerialization.data(withJSONObject: Self.rawJSON(version: version))
        let result = ContentLockList.decode(json)
        #expect(result == .unknownVersion(version))
        #expect(!result.isSafeToOverwrite)
    }

    @Test(arguments: ["", "kein json", "[]", "{}", "{\"version\":1}", "{\"version\":\"1\"}"])
    func garbageIsUnreadableButRebuildable(text: String) {
        let result = ContentLockList.decode(Data(text.utf8))
        #expect(result == .unreadable)
        #expect(result.isSafeToOverwrite)
    }

    @Test func validListIsSafeToOverwrite() throws {
        let list = try #require(ContentLockList())
        #expect(ContentLockList.decode(try list.encoded()).isSafeToOverwrite)
    }

    @Test func defaultsLockRecognizedAdultAndSettings() throws {
        let list = try #require(ContentLockList())
        #expect(list.locksRecognizedAdult && list.locksSettings && list.entryCount == 0)
        #expect(list.version == ContentLockList.currentVersion)
    }

    private static func rawJSON(version: Int = 1, groups: [[String: String]] = []) -> [String: Any] {
        [
            "version": version, "locksRecognizedAdult": true, "locksSettings": true,
            "lockedGroups": groups, "exemptGroups": [], "lockedChannels": []
        ]
    }
}

@Suite struct ContentLockRulesTests {
    private let adultTitle = "XXX"
    private let channel = LockedChannelKey(sourceID: sourceID, kind: .live, streamID: "7")

    enum Mode: CaseIterable, Sendable { case off, unlocked, enforced, enforcedNoRecognition, lockEverything }

    struct Case: Sendable, CustomTestStringConvertible {
        let mode: Mode
        let userLocked: Bool
        let recognized: Bool
        let exempt: Bool
        let single: Bool
        var testDescription: String {
            "\(mode) locked=\(userLocked) recognized=\(recognized) exempt=\(exempt) single=\(single)"
        }
    }

    static let cases: [Case] = Mode.allCases.flatMap { mode in
        [false, true].flatMap { locked in
            [false, true].flatMap { recognized in
                [false, true].flatMap { exempt in
                    [false, true].map { Case(mode: mode, userLocked: locked, recognized: recognized, exempt: exempt, single: $0) }
                }
            }
        }
    }

    private func snapshot(_ testCase: Case, group: HiddenGroupKey) throws -> ContentLockSnapshot {
        switch testCase.mode {
        case .off: return .off
        case .unlocked: return .unlocked
        case .lockEverything: return .lockEverything
        case .enforced, .enforcedNoRecognition:
            let list = try #require(ContentLockList(
                locksRecognizedAdult: testCase.mode == .enforced,
                lockedGroups: testCase.userLocked ? [group] : [],
                exemptGroups: testCase.exempt ? [group] : [],
                lockedChannels: testCase.single ? [channel] : []
            ))
            return .enforced(list)
        }
    }

    /// Erwartung in Worten der Regel: Gruppe gesperrt, wenn ausdrücklich gesperrt ODER
    /// (Erkennung an UND erkannt UND nicht freigegeben); Sender zusätzlich bei Einzelsperre.
    private func expectedGroupAllowed(_ testCase: Case) -> Bool {
        switch testCase.mode {
        case .off, .unlocked: return true
        case .lockEverything: return false
        case .enforced: return !(testCase.userLocked || (testCase.recognized && !testCase.exempt))
        case .enforcedNoRecognition: return !testCase.userLocked
        }
    }

    private func expectedChannelAllowed(_ testCase: Case) -> Bool {
        guard expectedGroupAllowed(testCase) else { return false }
        return testCase.mode == .enforced || testCase.mode == .enforcedNoRecognition ? !testCase.single : true
    }

    @Test(arguments: cases)
    func groupRule(testCase: Case) throws {
        let group = key(adultTitle)
        let adultKeys: Set<HiddenGroupKey> = testCase.recognized ? [group] : []
        let snap = try snapshot(testCase, group: group)
        #expect(ContentLockRules.allows(group: group, snapshot: snap, adultKeys: adultKeys) == expectedGroupAllowed(testCase))
    }

    @Test(arguments: cases)
    func channelRule(testCase: Case) throws {
        let group = key(adultTitle, kind: .live)
        let adultKeys: Set<HiddenGroupKey> = testCase.recognized ? [group] : []
        let snap = try snapshot(testCase, group: group)
        #expect(
            ContentLockRules.allows(channel: channel, groupTitle: adultTitle, snapshot: snap, adultKeys: adultKeys)
                == expectedChannelAllowed(testCase)
        )
    }

    @Test(arguments: cases)
    func effectiveExcludedSet(testCase: Case) throws {
        let group = key(adultTitle)
        let adultKeys: Set<HiddenGroupKey> = testCase.recognized ? [group] : []
        let result = ContentLockRules.effectiveExcludedGroups(
            snapshot: try snapshot(testCase, group: group), adultKeys: adultKeys
        )
        if testCase.mode == .lockEverything {
            #expect(result == .everything)
        } else {
            #expect(result == .groups(expectedGroupAllowed(testCase) ? [] : [group]))
        }
    }

    @Test func otherGroupsAndSourcesStayAllowed() throws {
        let list = try #require(ContentLockList(lockedGroups: [key("A")], lockedChannels: [channel]))
        let snap = ContentLockSnapshot.enforced(list)
        #expect(ContentLockRules.allows(group: key("B"), snapshot: snap, adultKeys: []))
        #expect(ContentLockRules.allows(group: key("A", source: otherSourceID), snapshot: snap, adultKeys: []))
        #expect(ContentLockRules.allows(group: key("A", kind: .live), snapshot: snap, adultKeys: []))
        #expect(!ContentLockRules.allows(group: key("A"), snapshot: snap, adultKeys: []))
        // Einzelsperre gilt genau für diese Identität: andere ID, andere Art, andere Quelle bleiben frei.
        for other in [
            LockedChannelKey(sourceID: sourceID, kind: .live, streamID: "8"),
            LockedChannelKey(sourceID: sourceID, kind: .vod, streamID: "7"),
            LockedChannelKey(sourceID: otherSourceID, kind: .live, streamID: "7")
        ] {
            #expect(ContentLockRules.allows(channel: other, groupTitle: "Z", snapshot: snap, adultKeys: []))
        }
        #expect(!ContentLockRules.allows(channel: channel, groupTitle: "Z", snapshot: snap, adultKeys: []))
    }

    @Test func emptyTitleFoldsToNilOnBothSides() throws {
        let nilKey = key(nil)
        let emptyKey = key("")
        let lockedNil = ContentLockSnapshot.enforced(try #require(ContentLockList(lockedGroups: [nilKey])))
        let lockedEmpty = ContentLockSnapshot.enforced(try #require(ContentLockList(lockedGroups: [emptyKey])))
        for snap in [lockedNil, lockedEmpty] {
            #expect(!ContentLockRules.allows(group: nilKey, snapshot: snap, adultKeys: []))
            #expect(!ContentLockRules.allows(group: emptyKey, snapshot: snap, adultKeys: []))
            #expect(ContentLockRules.effectiveExcludedGroups(snapshot: snap, adultKeys: []) == .groups([nilKey]))
        }
        // Erkannt als "" , freigegeben als nil (und umgekehrt) hebt sich auf.
        let exempt = ContentLockSnapshot.enforced(try #require(ContentLockList(exemptGroups: [nilKey])))
        #expect(ContentLockRules.allows(group: emptyKey, snapshot: exempt, adultKeys: [emptyKey]))
        #expect(!ContentLockRules.allows(
            group: nilKey, snapshot: .enforced(try #require(ContentLockList())), adultKeys: [emptyKey]
        ))
        // Sender ohne und mit leerem Gruppentitel treffen denselben Eimer.
        let liveNil = ContentLockSnapshot.enforced(try #require(ContentLockList(lockedGroups: [key(nil, kind: .live)])))
        #expect(!ContentLockRules.allows(channel: channel, groupTitle: "", snapshot: liveNil, adultKeys: []))
        #expect(!ContentLockRules.allows(channel: channel, groupTitle: nil, snapshot: liveNil, adultKeys: []))
    }

    @Test func recognitionSwitchedOffIgnoresAdultKeysButKeepsUserLocks() throws {
        let list = try #require(ContentLockList(locksRecognizedAdult: false, lockedGroups: [key("A")]))
        let snap = ContentLockSnapshot.enforced(list)
        #expect(ContentLockRules.allows(group: key("XXX"), snapshot: snap, adultKeys: [key("XXX")]))
        #expect(!ContentLockRules.allows(group: key("A"), snapshot: snap, adultKeys: [key("XXX")]))
    }
}
