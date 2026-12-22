import Foundation
import Testing
import IPTVModels
@testable import IPTVSync

/// B-876 PR 7a: Der Abdruck des Sperrstands (für Dateien auf der Platte).
struct ContentLockFingerprintTests {
    private let source = UUID(uuidString: "00000000-0000-0000-0000-0000000000A1")!

    private var list: ContentLockList { ContentLockList()! }

    @Test func fingerprintIsNilWithoutAnEnforcingLock() {
        #expect(ContentLockSnapshot.off.cacheFingerprint == nil)
        #expect(ContentLockSnapshot.unlocked.cacheFingerprint == nil)
        #expect(ContentLockSnapshot.lockEverything.cacheFingerprint != nil)
        #expect(ContentLockSnapshot.enforced(list).cacheFingerprint?.count == 64)
    }

    @Test func fingerprintIgnoresTheOrderOfEntries() {
        let a = HiddenGroupKey(sourceID: source, kind: .vod, groupTitle: "A")
        let b = HiddenGroupKey(sourceID: source, kind: .vod, groupTitle: "B")
        let first = ContentLockSnapshot.enforced(ContentLockList(lockedGroups: [a, b])!)
        let second = ContentLockSnapshot.enforced(ContentLockList(lockedGroups: [b, a])!)
        #expect(first.cacheFingerprint == second.cacheFingerprint)
    }

    @Test func everyListFieldChangesTheFingerprint() {
        let key = HiddenGroupKey(sourceID: source, kind: .vod, groupTitle: "A")
        let channel = LockedChannelKey(sourceID: source, kind: .live, streamID: "7")
        let variants: [ContentLockList] = [
            ContentLockList()!,
            ContentLockList(locksRecognizedAdult: false)!,
            ContentLockList(locksSettings: false)!,
            ContentLockList(lockedGroups: [key])!,
            ContentLockList(exemptGroups: [key])!,
            ContentLockList(lockedChannels: [channel])!
        ]
        let prints = variants.map { ContentLockSnapshot.enforced($0).cacheFingerprint }
        #expect(Set(prints.compactMap { $0 }).count == variants.count)
    }

    @Test func fingerprintCarriesNoCategoryName() {
        let key = HiddenGroupKey(sourceID: source, kind: .vod, groupTitle: "Geheimname")
        let print = ContentLockSnapshot.enforced(ContentLockList(lockedGroups: [key])!).cacheFingerprint ?? ""
        #expect(!print.contains("Geheimname"))
    }
}
