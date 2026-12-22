import Foundation
import IPTVModels
import Testing
@testable import IPTVSync

/// B-906 Plan 4.5: Sammel-Lauf, Auge und Schloss des Speichers. Gleiche Technik wie
/// `ContentOverviewStoreTests`: Antworten werden angehalten und erst nach dem ersetzenden Ereignis
/// freigegeben.
@MainActor
@Suite struct ContentOverviewStoreActionTests {
    private typealias Job = ContentOverviewStore.Job
    private typealias Rig = OverviewStoreRig
    private let sourceA = UUID()
    private let sourceB = UUID()

    private func job(_ source: UUID?, kind: ChannelKind = .vod, epoch: ContentLockEpoch = .off, token: Int = 0) -> Job {
        Job(sourceID: source, kind: kind, epoch: epoch, hiddenToken: token)
    }

    private func titles(_ store: ContentOverviewStore) -> [String?] { store.rows.map(\.key.groupTitle) }

    private func rows(_ source: UUID, _ names: [String?], hidden: Set<String> = []) -> [ContentOverviewRow] {
        names.map { OverviewFixture.row(source, $0, hidden: $0.map(hidden.contains) ?? false) }
    }

    /// Lädt einen Stand mit sofortiger Antwort und schaltet den Leser danach wieder auf „anhalten".
    private func loadSettled(_ rig: Rig, _ job: Job, _ listing: ContentOverviewListing) async {
        await rig.reader.autoReply(listing)
        await rig.store.load(job)
        await rig.reader.autoReply(nil)
    }

    // MARK: - Sammel-Lauf

    @Test func bulkRunDuringLoadingEndsWithTheRefreshAfterTheConfirmedWrite() async throws {
        let rig = Rig()
        await loadSettled(rig, job(sourceA), OverviewFixture.listing(rows(sourceA, ["Kino"])))
        let hold = Latch()
        await rig.writer.hold(hold)

        // Ein Auffrischen (alter Stand: nicht ausgeblendet) ist angehalten …
        let reload = Task { await rig.store.load(job(sourceA, token: 1)) }
        await rig.reader.waitForCalls(2)
        // … der Sammel-Lauf startet und erhöht die Generation.
        let bulk = Task { await rig.store.setAllHidden(true) }
        await rig.writer.waitForBulks(1)
        #expect(rig.store.isRunningBulk)
        await rig.reader.reply(1, OverviewFixture.listing(rows(sourceA, ["Kino"])))
        await reload.value
        // Der Lauf selbst verwirft die laufende Lesung nicht; erst das bestätigte Schreiben frischt auf.
        #expect(rig.store.hiddenCount == 0)

        await hold.open()
        await rig.reader.waitForCalls(3)
        await rig.reader.reply(2, OverviewFixture.listing(rows(sourceA, ["Kino"], hidden: ["Kino"]), hidden: 1))
        await bulk.value
        #expect(!rig.store.isRunningBulk)
        #expect(rig.store.rows.map(\.isHidden) == [true])
        #expect(rig.store.hiddenCount == 1)
        #expect(await rig.writer.bulks == [true])
    }

    @Test func bulkFailureIsReportedAndLoadsNothingAgain() async throws {
        let rig = Rig()
        await loadSettled(rig, job(sourceA), OverviewFixture.listing(rows(sourceA, ["Kino"])))
        await rig.writer.setFailing(true)
        await rig.store.setAllHidden(true)
        #expect(rig.store.actionFailure == .bulkNotSaved)
        // Ein Fehler hat nichts geschrieben: kein Nachladen.
        #expect(await rig.reader.calls.count == 1)
    }

    // MARK: - Rückläufe gehören zu genau einer Anzeige-Instanz

    /// Startet eine angehaltene, scheiternde Aktion in A und lässt die Anzeige währenddessen wechseln.
    private func failingEyeDuring(
        _ rig: Rig, replace: () async -> Void
    ) async -> ContentOverviewRow {
        let kino = OverviewFixture.row(sourceA, "Kino")
        await loadSettled(rig, job(sourceA), OverviewFixture.listing([kino]))
        let hold = Latch()
        await rig.writer.hold(hold)
        await rig.writer.setFailing(true)
        let action = Task { await rig.store.setHidden(true, for: kino) }
        await rig.writer.waitForSingles(1)
        await replace()
        await hold.open()
        await action.value
        return kino
    }

    @Test func aFailureForAIsNotShownAfterAToBToA() async throws {
        let rig = Rig()
        _ = await failingEyeDuring(rig) {
            await rig.reader.autoReply(OverviewFixture.listing(rows(sourceB, ["B1"])))
            await rig.store.load(job(sourceB))
            await rig.reader.autoReply(OverviewFixture.listing(rows(sourceA, ["Kino"])))
            await rig.store.load(job(sourceA))
        }
        #expect(rig.store.actionFailure == nil)
        #expect(titles(rig.store) == ["Kino"])
    }

    @Test func aFailureForAIsNotShownAfterResetAndAgainA() async throws {
        let rig = Rig()
        _ = await failingEyeDuring(rig) {
            rig.store.reset()
            await rig.reader.autoReply(OverviewFixture.listing(rows(sourceA, ["Kino"])))
            await rig.store.load(job(sourceA))
        }
        #expect(rig.store.actionFailure == nil)
    }

    @Test func aFailureStillShowsInTheSameDisplayAndIgnoresEpochOnlyReloads() async throws {
        let rig = Rig()
        _ = await failingEyeDuring(rig) {
            await rig.reader.autoReply(OverviewFixture.listing(rows(sourceA, ["Kino"])))
            await rig.store.load(job(sourceA, token: 1))
        }
        #expect(rig.store.actionFailure == .hiddenNotSaved)
    }

    @Test func aFailedOrCancelledWriteForAReplacedJobKeepsTheRunningLoadOfB() async throws {
        for failure in [OverviewWriteError() as any Error, CancellationError()] {
            let rig = Rig()
            let kino = OverviewFixture.row(sourceA, "Kino")
            await loadSettled(rig, job(sourceA), OverviewFixture.listing([kino]))
            let hold = Latch()
            await rig.writer.hold(hold)
            await rig.writer.setFailure(failure)
            let action = Task { await rig.store.setHidden(true, for: kino) }
            await rig.writer.waitForSingles(1)
            // B lädt (angehalten); danach scheitert bzw. bricht das alte Schreiben ab.
            let loading = Task { await rig.store.load(job(sourceB)) }
            await rig.reader.waitForCalls(2)
            await hold.open()
            await action.value
            // Kein Nachladen, keine Generation erhöht: die Antwort für B wird noch übernommen.
            #expect(await rig.reader.calls.count == 2)
            await rig.reader.reply(1, OverviewFixture.listing(rows(sourceB, ["B1"])))
            await loading.value
            #expect(titles(rig.store) == ["B1"])
            #expect(rig.store.actionFailure == nil)
        }
    }

    @Test func aSuccessfulWriteReloadsOnlyWhenItConcernsTheCurrentSourceAndKind() async throws {
        let rig = Rig()
        let kino = OverviewFixture.row(sourceA, "Kino")
        await loadSettled(rig, job(sourceA), OverviewFixture.listing([kino]))
        let hold = Latch()
        await rig.writer.hold(hold)
        let action = Task { await rig.store.setHidden(true, for: kino) }
        await rig.writer.waitForSingles(1)
        await rig.reader.autoReply(OverviewFixture.listing(rows(sourceB, ["B1"])))
        await rig.store.load(job(sourceB))
        let before = await rig.reader.calls.count
        await hold.open()
        await action.value
        // Geschrieben wurde in A, angezeigt wird B: kein Nachladen, B bleibt stehen.
        #expect(await rig.reader.calls.count == before)
        #expect(titles(rig.store) == ["B1"])

        // Zurück zu A (neue Anzeige-Instanz): ein weiteres Schreiben dort lädt nach.
        await rig.writer.hold(nil)
        await rig.reader.autoReply(OverviewFixture.listing([kino]))
        await rig.store.load(job(sourceA))
        let loadedA = await rig.reader.calls.count
        await rig.store.setHidden(true, for: kino)
        #expect(await rig.reader.calls.count == loadedA + 1)
    }

    // MARK: - Auge und Schloss

    @Test func eyeWritesTheFullKeyAndRefreshesTheCurrentJob() async throws {
        let rig = Rig()
        let kino = OverviewFixture.row(sourceA, "Kino")
        await loadSettled(rig, job(sourceA), OverviewFixture.listing([kino]))
        await rig.reader.autoReply(OverviewFixture.listing([OverviewFixture.row(sourceA, "Kino", hidden: true)], hidden: 1))
        await rig.store.setHidden(true, for: kino)
        let singles = await rig.writer.singles
        #expect(singles.count == 1)
        #expect(singles.first?.0 == true)
        #expect(singles.first?.1 == kino.key)
        #expect(rig.store.rows.map(\.isHidden) == [true])
    }

    @Test func eyeIgnoresARowThatIsNotShown() async throws {
        let rig = Rig()
        await loadSettled(rig, job(sourceA), OverviewFixture.listing(rows(sourceA, ["Kino"])))
        await rig.store.setHidden(true, for: OverviewFixture.row(sourceA, "Fremd"))
        #expect(await rig.writer.singles.isEmpty)
    }

    @Test func eyeFailureIsReported() async throws {
        let rig = Rig()
        let kino = OverviewFixture.row(sourceA, "Kino")
        await loadSettled(rig, job(sourceA), OverviewFixture.listing([kino]))
        await rig.writer.setFailing(true)
        await rig.reader.autoReply(OverviewFixture.listing([kino]))
        await rig.store.setHidden(true, for: kino)
        #expect(rig.store.actionFailure == .hiddenNotSaved)
    }

    @Test func lockActionsPassTheRecognizedFlagAndMapFailures() async throws {
        let list = OverviewFixture.list()
        let rig = Rig(epoch: OverviewFixture.unlocked(list))
        let released = OverviewFixture.row(sourceA, "XXX", lock: .recognizedReleased, recognized: true)
        let locked = OverviewFixture.row(sourceA, "Privat", lock: .locked)
        await loadSettled(rig, job(sourceA, epoch: rig.locking.lockEpoch), OverviewFixture.listing([released, locked]))
        await rig.reader.autoReply(OverviewFixture.listing([released, locked]))

        await rig.store.closeLock(released)
        #expect(rig.locking.closed.map(\.1) == [true])
        await rig.store.openLock(locked)
        #expect(rig.locking.opened.map(\.1) == [false])
        #expect(rig.store.actionFailure == nil)

        rig.locking.openResult = false
        rig.locking.lockWriteFailure = .listFull
        await rig.store.openLock(locked)
        #expect(rig.store.actionFailure == .lockListFull)
        rig.store.dismissActionFailure()
        rig.locking.lockWriteFailure = .notSaved
        await rig.store.openLock(locked)
        #expect(rig.store.actionFailure == .lockNotSaved)
    }

    @Test func lockActionsAreOffWhenLockingIsNotOffered() async throws {
        let rig = Rig(epoch: OverviewFixture.unlocked(OverviewFixture.list()))
        let row = OverviewFixture.row(sourceA, "Kino")
        await loadSettled(rig, job(sourceA, epoch: rig.locking.lockEpoch), OverviewFixture.listing([row]))
        rig.locking.canOfferLocking = false
        await rig.store.closeLock(row)
        #expect(rig.locking.closed.isEmpty)
    }

    @Test func reLockDuringALockWriteLeavesNothingVisibleAndLoadsNothingForAFailedWrite() async throws {
        let list = OverviewFixture.list(locked: [OverviewFixture.key(sourceA, "Privat")])
        let open = OverviewFixture.unlocked(list)
        let rig = Rig(epoch: open)
        let privat = OverviewFixture.row(sourceA, "Privat", lock: .locked)
        await loadSettled(rig, job(sourceA, epoch: open), OverviewFixture.listing([privat]))
        // Das Schreiben scheitert, weil die Sitzung währenddessen wieder sperrt.
        rig.locking.openResult = false
        rig.locking.onWrite = { [locking = rig.locking] in locking.lockEpoch = OverviewFixture.enforced(list) }
        await rig.store.openLock(privat)
        #expect(rig.store.rows.isEmpty)
        #expect(rig.store.actionFailure == .lockNotSaved)
        // Ein gescheitertes Schreiben lädt nicht nach; die Oberfläche lädt über die neue Epoche.
        #expect(await rig.reader.calls.count == 1)
    }
}
