import Foundation
import IPTVModels
import Testing
@testable import IPTVSync

/// B-922: PIN-Einrichtung mit vorgeschaltetem Listenschreiben. Verspätetes Laden,
/// Widerruf während des Listenschreibens und Teilfehler zwischen Liste und PIN — alle Fälle halten den
/// Speicher mit einem steuerbaren Double an, ohne Zeitschlaf.
@MainActor
@Suite struct ParentalControlModelSetupRaceTests {
    typealias Rig = ParentalControlModelRaceTests.Rig
    nonisolated static func pin(_ digits: String) -> ParentalPIN { ParentalPIN(digits)! }
    static let failure = ParentalControlStoreError.keychain(status: -25_308)

    // MARK: - Verspätetes Laden

    /// Ein Laden, das „keine PIN" gelesen hat, bevor die Einrichtung ihre PIN gespeichert hat, und
    /// erst danach zurückkommt, darf die Sitzung nicht auf `.noPIN` (Wirkung `.off`) zurücksetzen.
    @Test func aLoadThatReadNoPINBeforeTheSetupCommitDoesNotUndoIt() async throws {
        let rig = try Rig()
        await rig.model.load()
        #expect(await rig.model.beginNewPIN(Self.pin("4711"), purpose: .setUp) == .ready)
        rig.store.afterPINReadGate.arm()
        let lateLoad = Task { await rig.model.load() }
        // Das Laden hat den PIN-Datensatz (noch `.notFound`) gelesen und hängt danach.
        await rig.store.afterPINReadGate.waitUntilEntered()
        #expect(await rig.model.confirmNewPIN(Self.pin("4711")) == .saved)
        rig.store.afterPINReadGate.release()
        await lateLoad.value
        #expect(rig.storedPINIsValid("4711"))
        #expect(rig.model.hasPIN)
        #expect(rig.model.session == .unlocked)
        #expect(rig.model.lockSnapshot == .unlocked)
        #expect(rig.model.snapshotBox.snapshot == .unlocked)
        #expect(rig.model.topShelfLocks == .enforced(try #require(ContentLockList())))
        rig.model.appEnteredBackground()
        #expect(rig.model.gate(for: .sourceManagement) == .locked)
        #expect(rig.model.snapshotBox.snapshot == .enforced(try #require(ContentLockList())))
    }

    // MARK: - Wiederholtes Lesen mit der Generation seiner eigenen Runde

    /// Das Laden beginnt vor dem Hintergrundwechsel; nach der Rückkehr entsperrt eine richtige PIN,
    /// bevor das erste (überholte) Leseergebnis zurückkommt. Der zweite Leseversuch darf die gültig
    /// entsperrte Sitzung nicht mit der alten Generation wieder sperren.
    @Test func aRetriedLoadKeepsASessionThatWasUnlockedAfterTheBackground() async throws {
        let rig = try Rig(existingPIN: "1234")
        await rig.model.load()
        rig.store.afterPINReadGate.arm()
        let lateLoad = Task { await rig.model.load() }
        await rig.store.afterPINReadGate.waitUntilEntered()
        rig.model.appEnteredBackground()
        #expect(await rig.model.verify(Self.pin("1234")) == .verified)
        rig.store.afterPINReadGate.release()
        await lateLoad.value
        #expect(rig.model.session == .unlocked)
        #expect(rig.model.snapshotBox.snapshot == .unlocked)
        rig.model.appEnteredBackground()
        #expect(rig.model.session == .locked)
        #expect(rig.model.gate(for: .sourceManagement) == .locked)
    }

    /// Ein Laden, das die PIN noch gelesen hat, bevor sie entfernt wurde, stellt sie nicht wieder her.
    @Test func aLoadThatReadThePINBeforeItWasRemovedDoesNotRestoreIt() async throws {
        let rig = try Rig(existingPIN: "1234")
        await rig.model.load()
        rig.store.afterPINReadGate.arm()
        let lateLoad = Task { await rig.model.load() }
        await rig.store.afterPINReadGate.waitUntilEntered()
        #expect(await rig.model.removePIN(current: Self.pin("1234")) == .verified)
        rig.store.afterPINReadGate.release()
        await lateLoad.value
        #expect(rig.store.base.loadPINRecord() == .notFound)
        #expect(rig.model.session == .noPIN)
        #expect(rig.model.lockSnapshot == .off)
    }

    // MARK: - Widerruf während des Listenschreibens

    @Test(arguments: [false, true])
    func aRevocationDuringTheListWriteSkipsThePINCommit(useCancel: Bool) async throws {
        let rig = try Rig()
        rig.store.base.setLockListRead(.found(try #require(ContentLockList(locksRecognizedAdult: false))))
        await rig.model.load()
        #expect(await rig.model.beginNewPIN(Self.pin("4711"), purpose: .setUp) == .ready)
        rig.store.listSaveGate.arm()
        let pending = Task { await rig.model.confirmNewPIN(Self.pin("4711")) }
        await rig.store.listSaveGate.waitUntilEntered()
        if useCancel { rig.model.cancelPendingAuthorizations() } else { rig.model.appEnteredBackground() }
        rig.store.listSaveGate.release()
        #expect(await pending.value == .notAllowed)
        // Kein PIN-Commit, Sitzung und Wirkung ohne PIN unverändert.
        #expect(rig.store.base.loadPINRecord() == .notFound)
        #expect(rig.model.session == .noPIN)
        #expect(rig.model.lockSnapshot == .off)
        // Die verschärfte Liste darf stehen bleiben (sicher), …
        #expect(rig.store.base.loadLockList() == .found(try #require(ContentLockList())))
        // … und ein neuer Versuch richtet die PIN ein.
        #expect(await rig.model.setUpPIN(Self.pin("4711"), confirmation: Self.pin("4711")) == .saved)
        #expect(rig.storedPINIsValid("4711"))
        #expect(rig.model.session == .unlocked)
    }

    // MARK: - Drei Ausgangslagen der Liste beim Einrichten

    @Test func setupWithoutAStoredListActuallyStoresBothLocks() async throws {
        let rig = try Rig()
        await rig.model.load()
        #expect(rig.store.base.loadLockList() == .notFound)
        #expect(await rig.model.setUpPIN(Self.pin("4711"), confirmation: Self.pin("4711")) == .saved)
        #expect(rig.store.base.loadLockList() == .found(try #require(ContentLockList())))
        #expect(rig.store.lockListSaveCount == 1)
        #expect(rig.storedPINIsValid("4711"))
    }

    @Test func setupWithAStoredListThatAlreadyLocksBothWritesNoList() async throws {
        let rig = try Rig()
        let channel = LockedChannelKey(sourceID: UUID(), kind: .live, streamID: "7")
        let stored = try #require(ContentLockList(lockedChannels: [channel]))
        rig.store.base.setLockListRead(.found(stored))
        await rig.model.load()
        #expect(await rig.model.setUpPIN(Self.pin("4711"), confirmation: Self.pin("4711")) == .saved)
        #expect(rig.store.lockListSaveCount == 0)
        #expect(rig.store.base.loadLockList() == .found(stored))
        #expect(rig.storedPINIsValid("4711"))
    }

    @Test(arguments: [ParentalLockListRead.unknownVersion(9), .unreadable])
    func setupWithAnUnusableListFailsBeforeAnyWrite(read: ParentalLockListRead) async throws {
        let rig = try Rig()
        rig.store.base.setLockListRead(read)
        await rig.model.load()
        #expect(await rig.model.setUpPIN(Self.pin("4711"), confirmation: Self.pin("4711")) == .lockListUnavailable)
        // Nichts geschrieben: Liste unverändert, keine PIN, keine Sitzung.
        #expect(rig.store.lockListSaveCount == 0)
        #expect(rig.store.base.loadLockList() == read)
        #expect(rig.store.base.loadPINRecord() == .notFound)
        #expect(rig.model.session == .noPIN)
        #expect(!rig.model.isSessionOpen)
        #expect(!rig.model.hasPendingCandidate)
    }

    // MARK: - Vorübergehend unlesbare Liste

    /// Der Schlüsselbund war beim Laden kurz nicht lesbar und antwortet inzwischen wieder: Die
    /// Einrichtung liest die Liste frisch und gelingt; die beiden Sperren werden gespeichert.
    @Test(arguments: [false, true])
    func setupRereadsAListThatWasOnlyTemporarilyUnreadable(listExists: Bool) async throws {
        let rig = try Rig()
        let channel = LockedChannelKey(sourceID: UUID(), kind: .live, streamID: "9")
        let earlier = try #require(ContentLockList(
            locksRecognizedAdult: false, locksSettings: false, lockedChannels: [channel]
        ))
        rig.store.base.setLockListRead(.unreadable)
        await rig.model.load()
        #expect(rig.model.lockListHealth == .unreadable)
        rig.store.base.setLockListRead(listExists ? .found(earlier) : .notFound)
        #expect(await rig.model.setUpPIN(Self.pin("4711"), confirmation: Self.pin("4711")) == .saved)
        let expected = try #require(ContentLockList(lockedChannels: listExists ? [channel] : []))
        #expect(rig.store.base.loadLockList() == .found(expected))
        #expect(rig.model.lockListHealth == .ok)
        #expect(rig.model.lockList == expected)
        #expect(rig.storedPINIsValid("4711"))
        #expect(rig.model.session == .unlocked)
    }

    // MARK: - Freigabe nach dem frischen Listenlesen, abgebrochenes Laden

    /// Während die Einrichtung die Liste frisch liest, meldet ein paralleles Laden einen unlesbaren
    /// PIN-Datensatz (`.unavailable`, Generation unverändert). Danach darf keine PIN gespeichert und
    /// keine Sitzung geöffnet werden — auch wenn die frisch gelesene Liste schon beide Sperren trägt.
    @Test func aParallelLoadReportingAnUnreadablePINStopsTheSetupAfterTheListReread() async throws {
        let rig = try Rig()
        rig.store.base.setLockListRead(.unreadable)
        await rig.model.load()
        #expect(await rig.model.beginNewPIN(Self.pin("4711"), purpose: .setUp) == .ready)
        rig.store.listLoadGate.arm()
        let pending = Task { await rig.model.confirmNewPIN(Self.pin("4711")) }
        await rig.store.listLoadGate.waitUntilEntered()
        rig.store.base.setPINRead(.unreadable)
        rig.store.base.setLockListRead(.found(try #require(ContentLockList())))
        await rig.model.load()
        #expect(rig.model.session == .unavailable)
        rig.store.listLoadGate.release()
        #expect(await pending.value == .notAllowed)
        #expect(rig.store.base.loadPINRecord() == .unreadable)
        #expect(rig.store.lockListSaveCount == 0)
        #expect(rig.model.session == .unavailable)
        #expect(!rig.model.isSessionOpen)
        #expect(rig.model.lockSnapshot == .lockEverything)
    }

    /// Ein abgebrochenes Laden veröffentlicht nichts mehr.
    @Test func aCancelledLoadPublishesNothing() async throws {
        let rig = try Rig()
        await rig.model.load()
        let revision = rig.model.revision
        rig.store.base.setPINRead(.found(try ParentalControlModelTests.record(for: "1234")))
        rig.store.afterPINReadGate.arm()
        let cancelled = Task { await rig.model.load() }
        await rig.store.afterPINReadGate.waitUntilEntered()
        cancelled.cancel()
        rig.store.afterPINReadGate.release()
        await cancelled.value
        #expect(rig.model.revision == revision)
        #expect(rig.model.session == .noPIN)
        // Ein neues Laden übernimmt den Stand.
        await rig.model.load()
        #expect(rig.model.session == .locked)
    }

    // MARK: - Liste gespeichert, PIN scheitert

    @Test func aFailedPINWriteAfterTheListWriteLeavesNoPINAndTheTightenedList() async throws {
        let rig = try Rig()
        let locked = HiddenGroupKey(sourceID: UUID(), kind: .live, groupTitle: "Eigene")
        rig.store.base.setLockListRead(.found(try #require(ContentLockList(
            locksRecognizedAdult: false, locksSettings: false, lockedGroups: [locked]
        ))))
        await rig.model.load()
        rig.store.failPINSaves(with: Self.failure)
        #expect(await rig.model.setUpPIN(Self.pin("4711"), confirmation: Self.pin("4711")) == .storeFailure)
        let tightened = try #require(ContentLockList(lockedGroups: [locked]))
        #expect(rig.store.base.loadPINRecord() == .notFound)
        #expect(rig.model.session == .noPIN)
        #expect(rig.model.lockSnapshot == .off)
        #expect(rig.model.snapshotBox.snapshot == .off)
        #expect(rig.store.base.loadLockList() == .found(tightened))
        #expect(rig.model.lockList == tightened)
        // Ein neuer Versuch gelingt; die Liste ist schon richtig und wird nicht erneut geschrieben.
        rig.store.failPINSaves(with: nil)
        let savesBefore = rig.store.lockListSaveCount
        #expect(await rig.model.setUpPIN(Self.pin("4711"), confirmation: Self.pin("4711")) == .saved)
        #expect(rig.store.lockListSaveCount == savesBefore)
        #expect(rig.storedPINIsValid("4711"))
        #expect(rig.model.session == .unlocked)
        #expect(rig.store.base.loadLockList() == .found(tightened))
    }
}
