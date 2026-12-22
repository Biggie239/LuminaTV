import Foundation
import Testing
import IPTVModels
@testable import IPTVSync

/// B-906: Die reine Zusammensetzung der Übersicht „Inhalt" über alle Kombinationen aus
/// Ausgeblendet, Gesperrt, Erkannt, Freigegeben und den vier Sperrständen.
@Suite struct ContentOverviewComposerTests {
    private let source = UUID()

    private func summary(_ title: String?, count: Int = 10) -> ChannelGroupSummary {
        ChannelGroupSummary(sourceID: source, groupTitle: title, channelCount: count)
    }

    private func key(_ title: String?) -> HiddenGroupKey { OverviewFixture.key(source, title) }

    private func compose(
        _ groups: [ChannelGroupSummary], hidden: Set<HiddenGroupKey> = [], adult: Set<HiddenGroupKey> = [],
        scope: ContentLockScope = .off
    ) -> ContentOverviewComposer.Composition {
        ContentOverviewComposer.compose(
            .init(sourceID: source, kind: .vod, groups: groups, hiddenKeys: hidden, adultKeys: adult),
            scope: scope
        )
    }

    private func titles(_ composition: ContentOverviewComposer.Composition) -> [String?] {
        composition.rows.map(\.key.groupTitle)
    }

    private func marking(
        _ list: ContentLockList
    ) -> ContentLockScope { ContentLockScope(snapshot: .unlocked, marking: list) }

    // MARK: - Reihenfolge und Falten

    @Test func ohneGruppeComesFirstThenNaturalAlphabeticalWithoutFavoritePrecedence() {
        let groups = [summary("Film 10"), summary("film 2"), summary(nil), summary("Action"), summary("Zebra")]
        let result = compose(groups)
        #expect(titles(result) == [nil, "Action", "film 2", "Film 10", "Zebra"])
        #expect(result.rows.allSatisfy { !$0.isHidden && $0.lockState == .none })
    }

    @Test func emptyTitleIsTheSameBucketAsNilAndDuplicatesFold() {
        let groups = [summary(""), summary(nil, count: 99), summary("Kino"), summary("Kino", count: 77)]
        let result = compose(groups)
        #expect(titles(result) == [nil, "Kino"])
        #expect(result.rows.map(\.channelCount) == [10, 10])
    }

    @Test func hashMarkedCategoriesNeverAppear() {
        let result = compose([summary("### Intern"), summary("Kino")])
        #expect(titles(result) == ["Kino"])
    }

    @Test func hiddenKeysFoldDuplicatesAndEmptyTitles() {
        let hidden: Set<HiddenGroupKey> = [key(""), key("Kino")]
        let result = compose([summary(nil), summary("Kino"), summary("Doku")], hidden: hidden)
        #expect(result.rows.map(\.isHidden) == [true, false, true])
        #expect(result.hiddenCount == 2)
    }

    // MARK: - Sperrstände

    private var adultKeys: Set<HiddenGroupKey> { [key("XXX Movies")] }
    private var all: [ChannelGroupSummary] {
        [summary("Kino"), summary("Privat"), summary("XXX Movies"), summary(nil)]
    }

    @Test func offShowsEverythingUnlockedAndKeepsTheStoredListOutOfIt() {
        let result = compose(all, hidden: [key("Privat")], adult: adultKeys, scope: .off)
        #expect(titles(result) == [nil, "Kino", "Privat", "XXX Movies"])
        #expect(result.rows.allSatisfy { $0.lockState == .none && !$0.isRecognized })
        #expect(result.staleLockedGroups.isEmpty)
    }

    @Test func openSessionShowsLockedRecognizedAndReleasedWithTheirState() {
        let list = OverviewFixture.list(locked: [key("Privat"), key("Alt")], exempt: [key("XXX Movies")])
        let result = compose(all, hidden: [key("Privat")], adult: adultKeys, scope: marking(list))
        let states = Dictionary(uniqueKeysWithValues: result.rows.map { ($0.key.groupTitle ?? "-", $0) })
        #expect(states["Kino"]?.lockState == ContentOverviewRow.LockState.none)
        #expect(states["Privat"]?.lockState == .locked)
        #expect(states["Privat"]?.isHidden == true)
        #expect(states["XXX Movies"]?.lockState == .recognizedReleased)
        #expect(states["XXX Movies"]?.isRecognized == true)
        #expect(result.staleLockedGroups == [key("Alt")])
        #expect(result.hiddenCount == 1)
    }

    @Test func openSessionMarksUnreleasedRecognizedAndKeepsExplicitLockOverRecognition() {
        let recognized = compose(all, adult: adultKeys, scope: marking(OverviewFixture.list()))
        #expect(recognized.rows.first { $0.key.groupTitle == "XXX Movies" }?.lockState == .recognized)

        let both = OverviewFixture.list(locked: [key("XXX Movies")], exempt: [key("XXX Movies")])
        let explicit = compose(all, adult: adultKeys, scope: marking(both))
        let row = explicit.rows.first { $0.key.groupTitle == "XXX Movies" }
        #expect(row?.lockState == .locked)
        #expect(row?.isRecognized == true)
    }

    @Test func recognitionSwitchedOffShowsNoRecognizedState() {
        let list = OverviewFixture.list(recognized: false, locked: [key("Privat")])
        let result = compose(all, adult: [], scope: marking(list))
        #expect(result.rows.first { $0.key.groupTitle == "XXX Movies" }?.lockState == ContentOverviewRow.LockState.none)
        #expect(result.rows.first { $0.key.groupTitle == "Privat" }?.lockState == .locked)
    }

    @Test func staleLocksNeedKnownGroupRows() {
        let list = OverviewFixture.list(locked: [key("Alt")])
        #expect(compose([], scope: marking(list)).staleLockedGroups.isEmpty)
    }

    @Test func enforcedHidesLockedAndRecognizedRowsAndTheirHiddenFlagAndShowsNoLockWords() {
        let list = OverviewFixture.list(locked: [key("Privat")])
        let scope = ContentLockScope(snapshot: .enforced(list))
        let result = compose(all, hidden: [key("Privat"), key("Kino")], adult: adultKeys, scope: scope)
        #expect(titles(result) == [nil, "Kino"])
        #expect(result.rows.allSatisfy { $0.lockState == .none && !$0.isRecognized })
        // Das Ausgeblendet-Kennzeichen der gesperrten Zeile zählt nicht mit.
        #expect(result.hiddenCount == 1)
        #expect(result.staleLockedGroups.isEmpty)
    }

    @Test func enforcedKeepsAReleasedRecognizedRowButWithoutAnyLockWord() {
        let list = OverviewFixture.list(exempt: [key("XXX Movies")])
        let result = compose(all, adult: adultKeys, scope: ContentLockScope(snapshot: .enforced(list)))
        let row = result.rows.first { $0.key.groupTitle == "XXX Movies" }
        #expect(row != nil)
        #expect(row?.lockState == ContentOverviewRow.LockState.none)
        #expect(row?.isRecognized == false)
    }

    @Test func explicitLockWinsOverReleaseWhenEnforced() {
        let list = OverviewFixture.list(locked: [key("XXX Movies")], exempt: [key("XXX Movies")])
        let result = compose(all, adult: adultKeys, scope: ContentLockScope(snapshot: .enforced(list)))
        #expect(!titles(result).contains("XXX Movies"))
    }

    @Test func lockEverythingShowsNothingAndRevealsNoCount() {
        let result = compose(all, hidden: [key("Kino")], adult: adultKeys, scope: ContentLockScope(snapshot: .lockEverything))
        #expect(result.rows.isEmpty)
        #expect(result.hiddenCount == 0)
        #expect(result.staleLockedGroups.isEmpty)
    }
}
