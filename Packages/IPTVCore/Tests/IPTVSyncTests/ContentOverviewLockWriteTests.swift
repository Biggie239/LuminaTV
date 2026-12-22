import Foundation
import IPTVModels
import Testing
@testable import IPTVSync

/// B-906 Plan 4.4: Schloss schließen und öffnen aus der Übersicht — je eine Listenänderung,
/// `canOfferLocking` am Schreiben, „Liste voll" getrennt von „nicht gespeichert".
@MainActor
@Suite struct ContentOverviewLockWriteTests {
    typealias Rig = ParentalControlModelTests.Rig
    nonisolated static func pin(_ digits: String) -> ParentalPIN { ParentalPIN(digits)! }

    private let source = UUID()
    private func group(_ title: String?) -> HiddenGroupKey { OverviewFixture.key(source, title) }

    private func openRig(list: ContentLockList? = nil) async throws -> Rig {
        let rig = try Rig(existingPIN: "1234")
        if let list { rig.store.setLockListRead(.found(list)) }
        await rig.model.load()
        #expect(await rig.model.verify(Self.pin("1234")) == .verified)
        return rig
    }

    @Test func closingAPlainRowLocksItExplicitly() async throws {
        let rig = try await openRig()
        #expect(await rig.model.closeLock(group: group("Kino"), isRecognized: false))
        #expect(rig.model.lockList.lockedGroups == [group("Kino")])
        // Zweites Schließen ist ein Nichts, kein Fehler.
        #expect(await rig.model.closeLock(group: group("Kino"), isRecognized: false))
        #expect(rig.model.lockWriteFailure == nil)
    }

    @Test func closingAReleasedRecognizedRowTakesTheReleaseBackInsteadOfLocking() async throws {
        let rig = try await openRig(list: OverviewFixture.list(exempt: [group("XXX")]))
        #expect(await rig.model.closeLock(group: group("XXX"), isRecognized: true))
        #expect(rig.model.lockList.exemptGroups.isEmpty)
        #expect(rig.model.lockList.lockedGroups.isEmpty)
    }

    @Test func openingRemovesTheExplicitLockAndReleasesARecognizedCategoryInTheSameStep() async throws {
        let rig = try await openRig(list: OverviewFixture.list(locked: [group("XXX"), group("Privat")]))
        let revisionBefore = rig.model.revision
        #expect(await rig.model.openLock(group: group("XXX"), isRecognized: true))
        #expect(rig.model.lockList.lockedGroups == [group("Privat")])
        #expect(rig.model.lockList.exemptGroups == [group("XXX")])
        // Genau eine Listenänderung: genau eine Veröffentlichung.
        #expect(rig.model.revision == revisionBefore + 1)

        #expect(await rig.model.openLock(group: group("Privat"), isRecognized: false))
        #expect(rig.model.lockList.lockedGroups.isEmpty)
        #expect(rig.model.lockList.exemptGroups == [group("XXX")])
    }

    @Test func openingARecognizedRowThatIsNotExplicitlyLockedReleasesIt() async throws {
        let rig = try await openRig()
        #expect(await rig.model.openLock(group: group("XXX"), isRecognized: true))
        #expect(rig.model.lockList.exemptGroups == [group("XXX")])
    }

    @Test func recognitionSwitchedOffDoesNotAddAReleaseWhenOpening() async throws {
        let rig = try await openRig(list: OverviewFixture.list(recognized: false, locked: [group("Privat")]))
        #expect(await rig.model.openLock(group: group("Privat"), isRecognized: true))
        #expect(rig.model.lockList.exemptGroups.isEmpty)
    }

    @Test func emptyTitleFoldsLikeNil() async throws {
        let rig = try await openRig()
        #expect(await rig.model.closeLock(group: group(""), isRecognized: false))
        #expect(rig.model.lockList.lockedGroups == [group(nil)])
        #expect(await rig.model.openLock(group: group(""), isRecognized: false))
        #expect(rig.model.lockList.lockedGroups.isEmpty)
    }

    @Test func offerCheckHappensAtWriteTimeAndReportsNotSaved() async throws {
        let rig = try await openRig()
        rig.model.relock()
        #expect(await rig.model.closeLock(group: group("Kino"), isRecognized: false) == false)
        #expect(await rig.model.openLock(group: group("Kino"), isRecognized: false) == false)
        #expect(rig.model.lockWriteFailure == .notSaved)
        #expect(rig.model.lockList.lockedGroups.isEmpty)
    }

    @Test func fullListIsReportedSeparatelyFromNotSaved() async throws {
        let groups = Set((0..<ContentLockList.maxEntries).map { group("G\($0)") })
        let rig = try await openRig(list: OverviewFixture.list(locked: groups))
        #expect(rig.model.lockList.entryCount == ContentLockList.maxEntries)
        #expect(await rig.model.closeLock(group: group("Neu"), isRecognized: false) == false)
        #expect(rig.model.lockWriteFailure == .listFull)
        rig.model.dismissLockWriteFailure()
        // Öffnen einer erkannten Kategorie tauscht Sperre gegen Freigabe: bleibt im Deckel.
        #expect(await rig.model.openLock(group: group("G1"), isRecognized: true))
        #expect(rig.model.lockWriteFailure == nil)
        // Eine Freigabe zusätzlich über den Deckel hinaus wird als „voll" gemeldet.
        #expect(await rig.model.openLock(group: group("Neu"), isRecognized: true) == false)
        #expect(rig.model.lockWriteFailure == .listFull)
    }

    /// Schreibweg „Schloss" über den Speicher mit dem echten Modell: Sperrt die Sitzung vor der ersten
    /// Änderung wieder, bleibt die Liste in beide Richtungen unverändert. Zwischen Prüfung und Änderung
    /// des Modells liegt kein Suspendierungspunkt (beides auf dem Hauptakteur); Schreibbeginn ist die
    /// Prüfung `canOfferLocking` am Anfang von `closeLock`/`openLock`.
    @Test func storeLockActionsAfterReLockLeaveTheListUnchangedInBothDirections() async throws {
        let rig = try await openRig(list: OverviewFixture.list(locked: [group("Privat")]))
        let reader = HeldReader()
        let store = ContentOverviewStore(reader: reader, writer: HeldWriter(), locking: rig.model)
        let privat = OverviewFixture.row(source, "Privat", lock: .locked)
        let kino = OverviewFixture.row(source, "Kino")
        await reader.autoReply(OverviewFixture.listing([privat, kino]))
        await store.load(ContentOverviewStore.Job(sourceID: source, kind: .vod, epoch: rig.model.lockEpoch))
        #expect(store.rows.count == 2)
        let before = rig.model.lockList
        rig.model.relock()
        await store.closeLock(kino)
        await store.openLock(privat)
        #expect(rig.model.lockList == before)
        // Direkter Aufruf am Modell (ohne Speicher) wird ebenfalls abgelehnt.
        #expect(await rig.model.closeLock(group: group("Kino"), isRecognized: false) == false)
        #expect(await rig.model.openLock(group: group("Privat"), isRecognized: false) == false)
        #expect(rig.model.lockList == before)
    }
}
