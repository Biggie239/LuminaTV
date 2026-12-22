import Foundation
import SwiftData
import Testing
import IPTVModels
@testable import IPTVSync

/// B-906 PR D: Senderzahl vor der PIN, Bindung der Sammelbestätigung und sitzungsgebundene
/// Meldungen des Speichers.
@MainActor
@Suite struct ContentOverviewReviewRoundTests { // swiftlint:disable:this type_body_length
    private typealias Job = ContentOverviewStore.Job
    private let sourceA = UUID()
    private let sourceB = UUID()

    // MARK: - Keine Zahl vor der PIN (Nutzerentscheid 2026-11-28)

    private func liveContainer() throws -> ModelContainer {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        try seedSource(sourceID: sourceA, in: container)
        let context = ModelContext(container)
        context.insert(CachedChannelGroup(sourceID: sourceA, kind: .live, groupTitle: "Sport", channelCount: 3))
        context.insert(CachedChannelGroup(sourceID: sourceA, kind: .live, groupTitle: "Zwei", channelCount: 2))
        for (id, group) in [("1", "Sport"), ("2", "Sport"), ("3", "Sport"), ("4", "Zwei"), ("5", "Zwei")] {
            context.insert(CachedChannel(streamID: id, name: "Sender \(id)", groupTitle: group, kind: .live, sourceID: sourceA))
        }
        try context.save()
        return container
    }

    private func read(_ container: ModelContainer, _ scope: ContentLockScope) async throws -> ContentOverviewListing {
        try await ChannelCacheRepository.make(modelContainer: container).contentOverview(
            sourceID: sourceA, kind: .live, locks: scope, offset: 0, limit: 100
        )
    }

    @Test func beforeThePINTheRowsCarryNoCountAtAll() async throws {
        let container = try liveContainer()
        let locked = LockedChannelKey(sourceID: sourceA, kind: .live, streamID: "2")
        let list = try #require(ContentLockList(lockedChannels: [locked]))
        let before = try await read(container, ContentLockScope(snapshot: .enforced(list)))
        #expect(before.rows.map(\.key.groupTitle) == ["Sport", "Zwei"])
        #expect(before.rows.allSatisfy { $0.channelCount == nil })
        // Das Ergebnis hängt nicht von der Sperrliste ab: Mit leerer und mit dichter Liste ist es gleich —
        // es gibt keinen Lesepfad, der geschützte Sender berührt.
        let empty = try await read(container, ContentLockScope(snapshot: .enforced(try #require(ContentLockList()))))
        #expect(before == empty)
    }

    @Test func afterThePINAndWithoutParentalControlTheFullCountStays() async throws {
        let container = try liveContainer()
        let locked = LockedChannelKey(sourceID: sourceA, kind: .live, streamID: "2")
        let list = try #require(ContentLockList(lockedChannels: [locked]))
        let open = try await read(container, ContentLockScope(snapshot: .unlocked, marking: list))
        #expect(open.rows.map(\.channelCount) == [3, 2])
        let off = try await read(container, .off)
        #expect(off.rows.map(\.channelCount) == [3, 2])
    }

    @Test func theConfirmationCountsAreBasedOnVisibleRowsOnly() async throws {
        let container = try liveContainer()
        let list = try #require(ContentLockList(lockedGroups: [OverviewFixture.key(sourceA, "Sport", .live)]))
        let before = try await read(container, ContentLockScope(snapshot: .enforced(list)))
        // Die gesperrte Kategorie fehlt: Gesamtzahl und Rückfrage kennen nur „Zwei“.
        #expect(before.totalCount == 1)
        #expect(before.rows.map(\.key.groupTitle) == ["Zwei"])
    }

    // MARK: - Sammelbestätigung trägt den Schlüsselsatz (Nutzerentscheid 2026-11-28)

    private func job(_ source: UUID, _ kind: ChannelKind = .vod, epoch: ContentLockEpoch = .off) -> Job {
        Job(sourceID: source, kind: kind, epoch: epoch)
    }

    private func row(_ source: UUID, _ title: String, hidden: Bool = false) -> ContentOverviewRow {
        ContentOverviewRow(
            key: OverviewFixture.key(source, title), channelCount: 3, isHidden: hidden, lockState: .none
        )
    }

    private func listing(_ rows: [ContentOverviewRow]) -> ContentOverviewListing {
        ContentOverviewListing(rows: rows, offset: 0, totalCount: rows.count, hiddenCount: rows.filter(\.isHidden).count)
    }

    private func loaded(_ rig: OverviewStoreRig, _ job: Job, _ rows: [ContentOverviewRow]) async {
        await rig.reader.autoReply(listing(rows))
        await rig.store.load(job)
    }

    @Test func theConfirmationCarriesExactlyTheKeysOfTheRowsItNames() async throws {
        let rig = OverviewStoreRig()
        await loaded(rig, job(sourceA), [row(sourceA, "Kino"), row(sourceA, "Sport", hidden: true), row(sourceA, "Serien")])
        let hide = try #require(await rig.store.bulkConfirmation(hides: true))
        #expect(hide.keys == [OverviewFixture.key(sourceA, "Kino"), OverviewFixture.key(sourceA, "Serien")])
        #expect(hide.count == 2 && hide.hides)
        let show = try #require(await rig.store.bulkConfirmation(hides: false))
        #expect(show.keys == [OverviewFixture.key(sourceA, "Sport")])
        // Nichts zu tun: keine Bestätigung.
        await loaded(rig, job(sourceA, .live), [row(sourceA, "Alles", hidden: true)])
        #expect(await rig.store.bulkConfirmation(hides: true) == nil)
    }

    @Test func theConfirmedKeysTravelToTheWriteAndNothingElse() async throws {
        let rig = OverviewStoreRig()
        await loaded(rig, job(sourceA), [row(sourceA, "Kino"), row(sourceA, "Sport")])
        let confirmation = try #require(await rig.store.bulkConfirmation(hides: true))
        await rig.store.setAllHidden(confirmed: confirmation)
        #expect(await rig.writer.bulkWrites == [true])
        #expect(await rig.writer.bulkKeys == [confirmation.keys])
    }

    @Test func aConfirmationAfterAKindSwitchWritesNothing() async throws {
        let rig = OverviewStoreRig()
        await loaded(rig, job(sourceA), [row(sourceA, "Kino")])
        let confirmation = try #require(await rig.store.bulkConfirmation(hides: true))
        await loaded(rig, job(sourceA, .live), [row(sourceA, "Sport")])
        await rig.store.setAllHidden(confirmed: confirmation)
        #expect(await rig.writer.bulks.isEmpty)
        // Auch der Rückweg macht die alte Bestätigung nicht neu zur Bestätigung eines anderen Bereichs.
        await loaded(rig, job(sourceA), [row(sourceA, "Kino")])
        await rig.store.setAllHidden(confirmed: confirmation)
        #expect(await rig.writer.bulkWrites == [true])
    }

    @Test func aConfirmationAfterASourceSwitchWritesNothing() async throws {
        let rig = OverviewStoreRig()
        await loaded(rig, job(sourceA), [row(sourceA, "Kino")])
        let confirmation = try #require(await rig.store.bulkConfirmation(hides: true))
        await loaded(rig, job(sourceB), [row(sourceB, "Kino")])
        await rig.store.setAllHidden(confirmed: confirmation)
        #expect(await rig.writer.bulks.isEmpty)
    }

    @Test func noConfirmationWhileAnImportIsVisible() async throws {
        let rig = OverviewStoreRig()
        await loaded(rig, job(sourceA), [row(sourceA, "Kino")])
        await rig.store.load(Job(sourceID: sourceA, kind: .vod, epoch: .off, importVisible: true))
        #expect(await rig.store.bulkConfirmation(hides: true) == nil)
    }

    /// Echter Speicher und echtes Repository: mehr Kategorien als ein Fenster, die Zahl im Dialog ist die Zahl der
    /// geschriebenen Schlüssel.
    @Test func theDialogCountIsTheNumberOfKeysWrittenAcrossWindows() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let groups = (1...1_200).map { (Optional("Kat \(String(format: "%04d", $0))"), 1) }
        try OverviewFixture.seed(container, source: sourceA, groups: groups)
        let store = ContentOverviewStore(
            reader: ChannelCacheRepository.make(modelContainer: container),
            writer: HiddenGroupRepository.make(modelContainer: container), locking: FakeOverviewLocking(.off)
        )
        await store.load(job(sourceA))
        let confirmation = try #require(await store.bulkConfirmation(hides: true))
        #expect(confirmation.count == 1_200)
        await store.setAllHidden(confirmed: confirmation)
        let hidden = try await HiddenGroupRepository.make(modelContainer: container).hiddenKeys(sourceIDs: [sourceA])
        #expect(hidden.count == confirmation.count)
        #expect(Set(hidden) == confirmation.keys)
    }

    // MARK: - Verspätete Dialoglesung

    /// Hält die Lesung des Dialogs an, wechselt die Lese-Epoche, lässt die Anzeige neu laden und gibt die späte
    /// Antwort frei (mit gesperrter Kategorie „Privat“). Liefert, was `bulkConfirmation` danach ergibt.
    private func lateRead(
        hides: Bool, from: ContentLockEpoch, to: ContentLockEpoch, shown: [ContentOverviewRow], late: [ContentOverviewRow]
    ) async throws -> ContentOverviewStore.BulkConfirmation? {
        let rig = OverviewStoreRig(epoch: from)
        await loaded(rig, job(sourceA, epoch: from), late)
        await rig.reader.autoReply(nil)
        let read = Task { await rig.store.bulkConfirmation(hides: hides) }
        await rig.reader.waitForCalls(2)
        rig.locking.lockEpoch = to
        await rig.reader.autoReply(listing(shown))
        await rig.store.load(job(sourceA, epoch: to))
        await rig.reader.reply(1, listing(late))
        return await read.value
    }

    @Test func relockWhileTheDialogReadIsHeldYieldsNoDialogForHideAll() async throws {
        let list = OverviewFixture.list(locked: [OverviewFixture.key(sourceA, "Privat")])
        let result = try await lateRead(
            hides: true, from: OverviewFixture.unlocked(list), to: OverviewFixture.enforced(list),
            shown: [row(sourceA, "Kino")], late: [row(sourceA, "Kino"), row(sourceA, "Privat")]
        )
        #expect(result == nil)
    }

    @Test func relockWhileTheDialogReadIsHeldYieldsNoDialogForShowAll() async throws {
        let list = OverviewFixture.list(locked: [OverviewFixture.key(sourceA, "Privat")])
        let result = try await lateRead(
            hides: false, from: OverviewFixture.unlocked(list), to: OverviewFixture.enforced(list),
            shown: [row(sourceA, "Kino", hidden: true)],
            late: [row(sourceA, "Kino", hidden: true), row(sourceA, "Privat", hidden: true)]
        )
        #expect(result == nil)
    }

    @Test func aCatalogChangeWithNewRecognitionWhileTheReadIsHeldIsDiscarded() async throws {
        let list = OverviewFixture.list()
        let result = try await lateRead(
            hides: true, from: OverviewFixture.enforced(list, catalog: 0), to: OverviewFixture.enforced(list, catalog: 1),
            shown: [row(sourceA, "Kino")], late: [row(sourceA, "Kino"), row(sourceA, "Neu erkannt")]
        )
        #expect(result == nil)
    }

    @Test func aChangedLockListInAnOpenSessionWhileTheReadIsHeldIsDiscarded() async throws {
        let before = OverviewFixture.list()
        let after = OverviewFixture.list(locked: [OverviewFixture.key(sourceA, "Privat")])
        let result = try await lateRead(
            hides: true, from: OverviewFixture.unlocked(before), to: OverviewFixture.unlocked(after),
            shown: [row(sourceA, "Kino"), row(sourceA, "Privat")], late: [row(sourceA, "Kino"), row(sourceA, "Privat")]
        )
        #expect(result == nil)
    }

    @Test func anUnchangedEpochKeepsTheDialogAndCarriesItsReadEpoch() async throws {
        let list = OverviewFixture.list()
        let epoch = OverviewFixture.unlocked(list)
        let result = try await lateRead(
            hides: true, from: epoch, to: epoch,
            shown: [row(sourceA, "Kino"), row(sourceA, "Privat")], late: [row(sourceA, "Kino"), row(sourceA, "Privat")]
        )
        let confirmation = try #require(result)
        #expect(confirmation.readEpoch == epoch)
        #expect(confirmation.count == 2)
    }

    // MARK: - Schnittmenge im Repository

    private func repo(
        groups: [(String?, Int)] = [("Kino", 5), ("Privat", 7), ("Sport", 9)]
    ) throws -> (ModelContainer, HiddenGroupRepository) {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        try OverviewFixture.seed(container, source: sourceA, groups: groups)
        return (container, HiddenGroupRepository.make(modelContainer: container))
    }

    private func key(_ title: String?) -> HiddenGroupKey { OverviewFixture.key(sourceA, title) }

    private func hiddenTitles(_ repo: HiddenGroupRepository) async throws -> Set<String?> {
        Set(try await repo.hiddenKeys(sourceIDs: [sourceA]).map(\.groupTitle))
    }

    @Test func aHideAddedAfterTheConfirmationStaysWhenShowingAll() async throws {
        let (_, repo) = try repo()
        try await repo.hide(sourceID: sourceA, kind: .vod, groupTitle: "Kino")
        let confirmed: Set<HiddenGroupKey> = [key("Kino")]
        // Nach der Bestätigung blendet jemand (anderes Gerät) „Privat“ aus.
        try await repo.hide(sourceID: sourceA, kind: .vod, groupTitle: "Privat")
        let changed = try await repo.setAllHidden(false, sourceID: sourceA, kind: .vod, confirmedKeys: confirmed, locks: { .off })
        #expect(changed == 1)
        #expect(try await hiddenTitles(repo) == ["Privat"])
    }

    @Test func aCategoryAddedAfterTheConfirmationIsNotHiddenWhenHidingAll() async throws {
        let (container, repo) = try repo()
        let confirmed: Set<HiddenGroupKey> = [key("Kino"), key("Privat"), key("Sport")]
        let context = ModelContext(container)
        context.insert(CachedChannelGroup(sourceID: sourceA, kind: .vod, groupTitle: "Neu", channelCount: 2))
        try context.save()
        let changed = try await repo.setAllHidden(true, sourceID: sourceA, kind: .vod, confirmedKeys: confirmed, locks: { .off })
        #expect(changed == 3)
        #expect(try await hiddenTitles(repo) == ["Kino", "Privat", "Sport"])
    }

    @Test func relockingBetweenConfirmationAndWriteLeavesLockedKeysUntouched() async throws {
        let (_, repo) = try repo()
        // Bestätigt in offener Sitzung: alle drei Schlüssel. Bis zum Schreiben ist wieder gesperrt („Privat“ gesperrt).
        let confirmed: Set<HiddenGroupKey> = [key("Kino"), key("Privat"), key("Sport")]
        let enforced = ContentLockScope(snapshot: .enforced(OverviewFixture.list(locked: [key("Privat")])))
        let changed = try await repo.setAllHidden(true, sourceID: sourceA, kind: .vod, confirmedKeys: confirmed, locks: { enforced })
        #expect(changed == 2)
        #expect(try await hiddenTitles(repo) == ["Kino", "Sport"])
        // Auch „Alle anzeigen“ fasst es nicht an.
        try await repo.hide(sourceID: sourceA, kind: .vod, groupTitle: "Privat")
        #expect(try await repo.setAllHidden(false, sourceID: sourceA, kind: .vod, confirmedKeys: confirmed, locks: { enforced }) == 2)
        #expect(try await hiddenTitles(repo) == ["Privat"])
    }

    @Test func aConfirmationNeverWritesOutsideItsKeys() async throws {
        let (_, repo) = try repo()
        let changed = try await repo.setAllHidden(true, sourceID: sourceA, kind: .vod, confirmedKeys: [key("Kino")], locks: { .off })
        #expect(changed == 1)
        #expect(try await hiddenTitles(repo) == ["Kino"])
        // Leere Schlüsselmenge schreibt nichts.
        #expect(try await repo.setAllHidden(true, sourceID: sourceA, kind: .vod, confirmedKeys: [], locks: { .off }) == 0)
        // Ein Schlüssel einer anderen Quelle trifft nichts.
        let foreign = OverviewFixture.key(UUID(), "Privat")
        #expect(try await repo.setAllHidden(true, sourceID: sourceA, kind: .vod, confirmedKeys: [foreign], locks: { .off }) == 0)
    }

    @Test func theCleanupOfOrphanedHidesStaysForUnconfirmedCallsAndIsLimitedToTheKeysOtherwise() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        try seedSource(sourceID: sourceA, in: container)
        let repo = HiddenGroupRepository.make(modelContainer: container)
        try await repo.hide(sourceID: sourceA, kind: .vod, groupTitle: "Alt1")
        try await repo.hide(sourceID: sourceA, kind: .vod, groupTitle: "Alt2")
        // Mit Schlüsseln räumt der bestätigt leere Katalog nur, was die Bestätigung nannte.
        #expect(try await repo.setAllHidden(false, sourceID: sourceA, kind: .vod, confirmedKeys: [key("Alt1")], locks: { .off }) == 1)
        #expect(try await hiddenTitles(repo) == ["Alt2"])
        // Ohne Schlüssel bleibt das bisherige Aufräumen unverändert.
        #expect(try await repo.setAllHidden(false, sourceID: sourceA, kind: .vod, locks: { .off }) == 1)
        #expect(try await hiddenTitles(repo).isEmpty)
    }

    // MARK: - Sitzungsgebundene Meldungen

    @Test func aLockFailureVanishesWithTheSessionAndDoesNotComeBack() async throws {
        let list = try #require(ContentLockList())
        let rig = OverviewStoreRig(epoch: OverviewFixture.unlocked(list))
        await loaded(rig, job(sourceA, epoch: OverviewFixture.unlocked(list)), [row(sourceA, "Kino")])
        let row = try #require(rig.store.rows.first)
        rig.locking.closeResult = false
        rig.locking.lockWriteFailure = .listFull
        await rig.store.closeLock(row)
        #expect(rig.store.actionFailure == .lockListFull)

        // Wieder gesperrt: Die Meldung verrät den Füllstand nicht mehr — im selben Durchlauf.
        rig.locking.sessionEpoch += 1
        #expect(rig.store.actionFailure == nil)
        // Eine neue Sitzung (PIN erneut) holt sie nicht zurück.
        rig.locking.sessionEpoch += 1
        #expect(rig.store.actionFailure == nil)
    }

    @Test func aLateLockErrorFromAReplacedSessionIsDropped() async throws {
        let list = try #require(ContentLockList())
        let rig = OverviewStoreRig(epoch: OverviewFixture.unlocked(list))
        await loaded(rig, job(sourceA, epoch: OverviewFixture.unlocked(list)), [row(sourceA, "Kino")])
        let row = try #require(rig.store.rows.first)
        rig.locking.closeResult = false
        rig.locking.lockWriteFailure = .notSaved
        // Mitten im Schreiben wird wieder gesperrt (Sitzungszähler steigt); der Fehler kehrt danach zurück.
        let locking = rig.locking
        locking.onWrite = { locking.sessionEpoch += 1 }
        await rig.store.closeLock(row)
        #expect(rig.store.actionFailure == nil)
        // Auch nach erneuter PIN (weiterer Zähler) taucht er nicht auf.
        locking.sessionEpoch += 1
        #expect(rig.store.actionFailure == nil)
    }

    @Test func aHiddenFailureIsNotTiedToTheSession() async throws {
        let rig = OverviewStoreRig()
        await loaded(rig, job(sourceA), [row(sourceA, "Kino")])
        let row = try #require(rig.store.rows.first)
        await rig.writer.setFailing(true)
        await rig.store.setHidden(true, for: row)
        #expect(rig.store.actionFailure == .hiddenNotSaved)
        rig.locking.sessionEpoch += 1
        #expect(rig.store.actionFailure == .hiddenNotSaved)
    }

    @Test func resetClearsAStoredFailure() async throws {
        let rig = OverviewStoreRig()
        await loaded(rig, job(sourceA), [row(sourceA, "Kino")])
        let row = try #require(rig.store.rows.first)
        await rig.writer.setFailing(true)
        await rig.store.setHidden(true, for: row)
        #expect(rig.store.actionFailure != nil)
        rig.store.reset()
        #expect(rig.store.actionFailure == nil)
    }
}
