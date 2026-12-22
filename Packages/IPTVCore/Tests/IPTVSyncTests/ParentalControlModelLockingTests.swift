import Foundation
import IPTVModels
import Testing
@testable import IPTVSync

/// B-876 PR 8: Sperren und Entsperren aus den Kontextmenüs, der Deckel, der Suchverlauf.
@MainActor
@Suite struct ParentalControlModelLockingTests {
    typealias Rig = ParentalControlModelTests.Rig
    nonisolated static func pin(_ digits: String) -> ParentalPIN { ParentalPIN(digits)! }

    private let source = UUID()

    private func openRig(list: ContentLockList? = nil) async throws -> Rig {
        let rig = try Rig(existingPIN: "1234")
        if let list { rig.store.setLockListRead(.found(list)) }
        await rig.model.load()
        #expect(await rig.model.verify(Self.pin("1234")) == .verified)
        return rig
    }

    private func group(_ title: String?, _ kind: ChannelKind = .vod) -> HiddenGroupKey {
        HiddenGroupKey(sourceID: source, kind: kind, groupTitle: title)
    }

    private func live(_ id: String) -> LockedChannelKey {
        LockedChannelKey(sourceID: source, kind: .live, streamID: id)
    }

    // MARK: - Wann angeboten wird

    @Test func lockingIsOfferedOnlyInAnOpenSession() async throws {
        let off = try Rig(offered: false, existingPIN: "1234")
        await off.model.load()
        #expect(!off.model.canOfferLocking)

        let noPIN = try Rig()
        await noPIN.model.load()
        #expect(!noPIN.model.canOfferLocking)
        #expect(await noPIN.model.closeLock(group: group("Privat"), isRecognized: false) == false)
        #expect(noPIN.model.lockList.lockedGroups.isEmpty)

        let locked = try Rig(existingPIN: "1234")
        await locked.model.load()
        #expect(!locked.model.canOfferLocking)
        #expect(await locked.model.lock(channel: live("1")) == false)
        #expect(locked.model.lockList.lockedChannels.isEmpty)

        let open = try await openRig()
        #expect(open.model.canOfferLocking)
        open.model.relock()
        #expect(!open.model.canOfferLocking)
    }

    @Test func unreadableOrNewerListIsNeverOverwritten() async throws {
        for read in [ParentalLockListRead.unknownVersion(9), .unreadable] {
            let rig = try Rig(existingPIN: "1234")
            rig.store.setLockListRead(read)
            await rig.model.load()
            #expect(await rig.model.verify(Self.pin("1234")) == .verified)
            #expect(!rig.model.canOfferLocking)
            #expect(await rig.model.closeLock(group: group("Privat"), isRecognized: false) == false)
            #expect(rig.model.lockWriteFailure == .notSaved)
        }
    }

    // MARK: - Schreiben

    @Test func lockAndUnlockGroupPersistAndFoldEmptyTitles() async throws {
        let rig = try await openRig()
        #expect(await rig.model.closeLock(group: group("Privat"), isRecognized: false))
        #expect(await rig.model.closeLock(group: group("", .live), isRecognized: false))
        #expect(rig.model.isLocked(group: group("Privat")))
        // Ein leerer Titel ist derselbe Eimer wie `nil`.
        #expect(rig.model.isLocked(group: group(nil, .live)))
        #expect(rig.model.isLocked(group: group("", .live)))
        guard case .found(let stored) = rig.store.loadLockList() else {
            Issue.record("Liste fehlt")
            return
        }
        #expect(stored == rig.model.lockList)
        #expect(stored.lockedGroups.count == 2)

        #expect(await rig.model.openLock(group: group(nil, .live), isRecognized: false))
        #expect(!rig.model.isLocked(group: group("", .live)))
        #expect(rig.model.lockWriteFailure == nil)
    }

    @Test func lockingTwiceWritesNothingAndReportsNothing() async throws {
        let rig = try await openRig()
        #expect(await rig.model.lock(channel: live("7")))
        rig.store.failNextWrite(with: .keychain(status: -25_308))
        #expect(await rig.model.lock(channel: live("7")))
        #expect(rig.model.lockWriteFailure == nil)
    }

    @Test func singleLocksAreForLiveChannelsOnly() async throws {
        let rig = try await openRig()
        for kind in [ChannelKind.vod, .series] {
            let key = LockedChannelKey(sourceID: source, kind: kind, streamID: "5")
            #expect(await rig.model.lock(channel: key) == false)
        }
        #expect(rig.model.lockList.lockedChannels.isEmpty)
        #expect(rig.model.lockWriteFailure == .notSaved)
        #expect(await rig.model.lock(channel: live("5")))
        #expect(rig.model.isLocked(channel: live("5")))
        #expect(await rig.model.unlockReportingFailure(channel: live("5")))
        #expect(!rig.model.isLocked(channel: live("5")))
    }

    @Test func categoriesOfEveryKindStayLockable() async throws {
        let rig = try await openRig()
        for kind in ChannelKind.allCases {
            #expect(await rig.model.closeLock(group: group("Gruppe", kind), isRecognized: false))
        }
        #expect(rig.model.lockList.lockedGroups.count == ChannelKind.allCases.count)
    }

    // MARK: - Scheitern als Text

    @Test func storeFailureIsReportedAndKeepsShownState() async throws {
        let rig = try await openRig()
        rig.store.failNextWrite(with: .keychain(status: -25_308))
        #expect(await rig.model.closeLock(group: group("Privat"), isRecognized: false) == false)
        #expect(rig.model.lockWriteFailure == .notSaved)
        #expect(rig.model.lockList.lockedGroups.isEmpty)
        rig.model.dismissLockWriteFailure()
        #expect(rig.model.lockWriteFailure == nil)
    }

    @Test func fullListReportsTheCapWithoutWriting() async throws {
        let full = Set((0..<ContentLockList.maxEntries).map {
            HiddenGroupKey(sourceID: UUID(), kind: .live, groupTitle: "G\($0)")
        })
        let rig = try await openRig(list: ContentLockList(lockedGroups: full))
        #expect(await rig.model.closeLock(group: group("Eine zu viel"), isRecognized: false) == false)
        #expect(rig.model.lockWriteFailure == .listFull)
        #expect(await rig.model.lock(channel: live("1")) == false)
        #expect(rig.model.lockList.entryCount == ContentLockList.maxEntries)
        // Ein vorhandener Eintrag lässt sich weiter entsperren, auch bei voller Liste.
        let existing = try #require(full.first)
        #expect(await rig.model.openLock(group: existing, isRecognized: false))
        #expect(await rig.model.closeLock(group: group("Jetzt passt es"), isRecognized: false))
    }

    @Test func unlockFromMenuNeedsAnOpenSession() async throws {
        let locked = group("Privat")
        let rig = try Rig(existingPIN: "1234")
        rig.store.setLockListRead(.found(ContentLockList(lockedGroups: [locked])!))
        await rig.model.load()
        #expect(await rig.model.openLock(group: locked, isRecognized: false) == false)
        #expect(rig.model.lockWriteFailure == .notSaved)
        #expect(rig.model.lockList.lockedGroups == [locked])
    }

    // MARK: - Kontextmenü wie die Übersicht (B-906 PR C, Plan 4.4/E5)

    @Test func menuLockStateMeansTheSameAsTheOverview() async throws {
        let xxx = group("XXX")
        let plain = group("Kino")
        let rig = try await openRig(list: OverviewFixture.list(locked: [plain], exempt: []))
        // Ausdrücklich gesperrt: zu. Erkannt und nicht freigegeben: zu. Sonst offen.
        #expect(rig.model.isLockClosed(group: plain, isRecognized: false))
        #expect(rig.model.isLockClosed(group: xxx, isRecognized: true))
        #expect(!rig.model.isLockClosed(group: group("Sport"), isRecognized: false))
        // Freigegeben: offen. Erkennung aus: offen.
        let released = try await openRig(list: OverviewFixture.list(exempt: [xxx]))
        #expect(!released.model.isLockClosed(group: xxx, isRecognized: true))
        let off = try await openRig(list: OverviewFixture.list(recognized: false))
        #expect(!off.model.isLockClosed(group: xxx, isRecognized: true))
        // Leerer Titel ist derselbe Eimer wie `nil`.
        let empty = try await openRig(list: OverviewFixture.list(locked: [group(nil, .live)]))
        #expect(empty.model.isLockClosed(group: group("", .live), isRecognized: false))
    }

    @Test func menuOpeningARecognizedCategoryReleasesItInOneStepAndClosingTakesItBack() async throws {
        let xxx = group("XXX")
        let rig = try await openRig()
        let revision = rig.model.revision
        #expect(rig.model.isLockClosed(group: xxx, isRecognized: true))
        #expect(await rig.model.openLock(group: xxx, isRecognized: true))
        #expect(rig.model.lockList.exemptGroups == [xxx])
        #expect(rig.model.lockList.lockedGroups.isEmpty)
        #expect(rig.model.revision == revision + 1)
        #expect(!rig.model.isLockClosed(group: xxx, isRecognized: true))
        #expect(await rig.model.closeLock(group: xxx, isRecognized: true))
        #expect(rig.model.lockList.exemptGroups.isEmpty)
        #expect(rig.model.lockList.lockedGroups.isEmpty)
        #expect(rig.model.isLockClosed(group: xxx, isRecognized: true))
    }

    @Test func menuLockWritesNeedAnOpenSessionAtTheWriteSite() async throws {
        let xxx = group("XXX")
        let rig = try await openRig(list: OverviewFixture.list(locked: [xxx]))
        // Das Menü stand offen; die Sitzung wird gesperrt, bevor der Tipp ankommt.
        rig.model.relock()
        #expect(await rig.model.openLock(group: xxx, isRecognized: true) == false)
        #expect(await rig.model.closeLock(group: group("Kino"), isRecognized: false) == false)
        #expect(rig.model.lockWriteFailure == .notSaved)
        #expect(rig.model.lockList.lockedGroups == [xxx])
        #expect(rig.model.lockList.exemptGroups.isEmpty)
    }

    // MARK: - Suchverlauf

    @Test func searchHistoryIsRecordedExceptInAnOpenSession() async throws {
        let off = try Rig(offered: false, existingPIN: "1234")
        await off.model.load()
        #expect(off.model.recordsSearchHistory)

        let noPIN = try Rig()
        await noPIN.model.load()
        #expect(noPIN.model.recordsSearchHistory)

        let locked = try Rig(existingPIN: "1234")
        await locked.model.load()
        #expect(locked.model.recordsSearchHistory)

        let open = try await openRig()
        #expect(!open.model.recordsSearchHistory)
        open.model.relock()
        #expect(open.model.recordsSearchHistory)
    }

    // MARK: - Sortierung der Verwaltungsliste

    @Test func sortedListsAreStable() {
        let a = UUID()
        let list = ContentLockList(
            lockedGroups: [
                HiddenGroupKey(sourceID: a, kind: .vod, groupTitle: "B"),
                HiddenGroupKey(sourceID: a, kind: .live, groupTitle: "Z"),
                HiddenGroupKey(sourceID: a, kind: .live, groupTitle: nil)
            ],
            lockedChannels: [
                LockedChannelKey(sourceID: a, kind: .live, streamID: "2"),
                LockedChannelKey(sourceID: a, kind: .live, streamID: "1")
            ]
        )!
        #expect(list.sortedLockedChannels.map(\.streamID) == ["1", "2"])
    }

    // MARK: - Verwaltungsflächen

    @Test func managementShowsNothingAfterReLockEvenWithSettingsLockOff() async throws {
        let rig = try Rig(existingPIN: "1234")
        await rig.model.load()
        #expect(await rig.model.verify(Self.pin("1234")) == .verified)
        // „Einstellungen sperren" aus: Das Einstellungen-Tor bleibt auch bei gesperrter Sitzung offen.
        #expect(await rig.model.setLocksSettings(false))
        #expect(rig.model.gate(for: .sourceManagement) == .open)
        #expect(rig.model.mayShowManagement(pageConfirmed: true))
        // Hintergrund: Die Unterseite mit veraltetem Bestätigungszustand zeigt sofort nichts mehr.
        rig.model.appEnteredBackground()
        #expect(rig.model.gate(for: .sourceManagement) == .open)
        #expect(!rig.model.mayShowManagement(pageConfirmed: true))
        // Wieder offene Sitzung (App-PIN), aber ohne frische Seitenbestätigung: weiter nichts.
        #expect(await rig.model.verify(Self.pin("1234")) == .verified)
        #expect(!rig.model.mayShowManagement(pageConfirmed: false))
        #expect(rig.model.mayShowManagement(pageConfirmed: true))
    }

    @Test func managementAccessTable() async throws {
        let noPIN = try Rig()
        await noPIN.model.load()
        #expect(noPIN.model.mayShowManagement(pageConfirmed: false))
        let unreadable = try Rig()
        unreadable.store.setPINRead(.unreadable)
        await unreadable.model.load()
        #expect(!unreadable.model.mayShowManagement(pageConfirmed: true))
        let locked = try Rig(existingPIN: "1234")
        await locked.model.load()
        #expect(!locked.model.mayShowManagement(pageConfirmed: true))
    }
}
