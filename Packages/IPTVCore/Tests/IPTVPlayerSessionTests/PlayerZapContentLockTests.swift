import Foundation
import Testing
import IPTVModels
import IPTVSync
@testable import IPTVPlayerSession

/// B-876 PR 6: Gesperrte Sender zählen beim Zappen wie Platzhalter als unsichtbar — Nachbarn und
/// absolute Ziele überspringen sie, ohne Sperre bleibt das Verhalten unverändert.
@MainActor
struct PlayerZapContentLockTests {
    private let source = UUID()

    private func snapshot(_ id: String, name: String = "Sender", kind: ChannelKind = .live) -> CachedChannelSnapshot {
        CachedChannelSnapshot(
            streamID: id, name: name, tvgID: nil, streamURL: nil, kind: kind,
            containerExtension: nil, sourceID: source
        )
    }

    private func box(_ locked: Set<String>) -> ContentLockSnapshotBox {
        let keys = Set(locked.map { LockedChannelKey(sourceID: source, kind: .live, streamID: $0) })
        return ContentLockSnapshotBox(.enforced(ContentLockList(lockedChannels: keys)!))
    }

    @Test func withoutALockNothingChanges() {
        let visible = PlayerZapController.visibility(contentLock: nil)
        #expect(visible(snapshot("1")))
        #expect(!visible(snapshot("2", name: "#### ab 2026 ####")))
        let off = PlayerZapController.visibility(contentLock: ContentLockSnapshotBox(.off))
        #expect(off(snapshot("1")))
    }

    @Test func lockedChannelIsSkippedAndOthersStay() {
        let visible = PlayerZapController.visibility(contentLock: box(["2"]))
        #expect(visible(snapshot("1")))
        #expect(!visible(snapshot("2")))
        #expect(visible(snapshot("3")))
    }

    @Test func placeholderStaysInvisibleUnderTheLockToo() {
        let visible = PlayerZapController.visibility(contentLock: box([]))
        #expect(!visible(snapshot("1", name: "#### ab 2026 ####")))
    }

    @Test func everythingLockedLeavesNoZapTarget() {
        let visible = PlayerZapController.visibility(contentLock: ContentLockSnapshotBox(.lockEverything))
        #expect(!visible(snapshot("1")))
    }
}
