import Foundation
import IPTVModels
import Testing
@testable import IPTVSync

/// B-906 Plan 4.5: Der Speicher der Übersicht. Jeder Rücklauf des Lesers wird angehalten und erst
/// nach dem ersetzenden Ereignis freigegeben; geprüft wird, dass nichts Veraltetes sichtbar wird.
@MainActor
@Suite struct ContentOverviewStoreTests {
    private typealias Job = ContentOverviewStore.Job
    private let sourceA = UUID()
    private let sourceB = UUID()

    private typealias Rig = OverviewStoreRig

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

    // MARK: - Grundfall

    @Test func firstLoadPublishesRowsCountsAndPhase() async throws {
        let rig = Rig()
        let listing = OverviewFixture.listing(rows(sourceA, [nil, "Kino"], hidden: ["Kino"]), total: 5, hidden: 1)
        await loadSettled(rig, job(sourceA), listing)
        #expect(rig.store.phase == .loaded)
        #expect(titles(rig.store) == [nil, "Kino"])
        #expect(rig.store.totalCount == 5)
        #expect(rig.store.hiddenCount == 1)
        #expect(rig.store.hasMore)
        let calls = await rig.reader.calls
        #expect(calls.first?.offset == 0)
        #expect(calls.first?.limit == ContentOverviewListing.pageSize)
    }

    @Test func noSourceOrRunningImportLoadsNothing() async throws {
        let rig = Rig()
        await rig.store.load(job(nil))
        #expect(rig.store.phase == .idle)
        await rig.store.load(Job(sourceID: sourceA, kind: .vod, epoch: .off, importVisible: true))
        #expect(rig.store.phase == .idle)
        #expect(await rig.reader.calls.isEmpty)
    }

    // MARK: - Rennen

    @Test func replacedAreaDropsTheLateAnswerOfTheOldOne() async throws {
        let rig = Rig()
        let old = Task { await rig.store.load(job(sourceA, kind: .vod)) }
        await rig.reader.waitForCalls(1)
        let new = Task { await rig.store.load(job(sourceA, kind: .series)) }
        await rig.reader.waitForCalls(2)
        // Die neue Antwort kommt zuerst, die alte danach.
        await rig.reader.reply(1, OverviewFixture.listing(rows(sourceA, ["Serie"])))
        await new.value
        await rig.reader.reply(0, OverviewFixture.listing(rows(sourceA, ["Film"])))
        await old.value
        #expect(titles(rig.store) == ["Serie"])
        #expect(rig.store.job?.kind == .series)
    }

    @Test func replacedSourceNeverShowsTheOldSourcesRows() async throws {
        let rig = Rig()
        await loadSettled(rig, job(sourceA), OverviewFixture.listing(rows(sourceA, ["A1"])))
        let switching = Task { await rig.store.load(job(sourceB)) }
        await rig.reader.waitForCalls(2)
        // Sofort neutral: Zeilen der alten Quelle sind schon weg, bevor die neue antwortet.
        #expect(rig.store.rows.isEmpty)
        #expect(rig.store.phase == .loading)
        await rig.reader.reply(1, OverviewFixture.listing(rows(sourceB, ["B1"])))
        await switching.value
        #expect(titles(rig.store) == ["B1"])
    }

    @Test func lateAnswerOfAReplacedSourceIsDropped() async throws {
        let rig = Rig()
        let first = Task { await rig.store.load(job(sourceA)) }
        await rig.reader.waitForCalls(1)
        let second = Task { await rig.store.load(job(sourceB)) }
        await rig.reader.waitForCalls(2)
        await rig.reader.reply(0, OverviewFixture.listing(rows(sourceA, ["A1"])))
        await first.value
        #expect(rig.store.rows.isEmpty)
        #expect(rig.store.phase == .loading)
        await rig.reader.reply(1, OverviewFixture.listing(rows(sourceB, ["B1"])))
        await second.value
        #expect(titles(rig.store) == ["B1"])
    }

    @Test func relockingWhileLoadingMakesRowsNeutralAtOnceAndDropsTheOpenAnswer() async throws {
        let list = OverviewFixture.list(locked: [OverviewFixture.key(sourceA, "Privat")])
        let open = OverviewFixture.unlocked(list)
        let rig = Rig(epoch: open)
        let locked = [OverviewFixture.row(sourceA, "Privat", lock: .locked), OverviewFixture.row(sourceA, "Kino")]
        await loadSettled(rig, job(sourceA, epoch: open), OverviewFixture.listing(locked))
        #expect(titles(rig.store) == ["Privat", "Kino"])

        // Ein Auffrischen unter der offenen Epoche ist unterwegs …
        let refresh = Task { await rig.store.load(job(sourceA, epoch: open, token: 1)) }
        await rig.reader.waitForCalls(2)
        // … da sperrt die Sitzung wieder. Im selben Durchlauf: nichts mehr sichtbar, keine Aktion wirkt.
        rig.locking.lockEpoch = OverviewFixture.enforced(list)
        #expect(rig.store.rows.isEmpty)
        #expect(rig.store.totalCount == 0)
        #expect(!rig.store.isCurrent)
        await rig.store.setAllHidden(true)
        await rig.store.closeLock(locked[1])
        #expect(await rig.writer.bulks.isEmpty)
        #expect(rig.locking.closed.isEmpty)

        // Die verspätete Antwort der offenen Sitzung bringt die gesperrte Zeile nicht zurück.
        await rig.reader.reply(1, OverviewFixture.listing(locked))
        await refresh.value
        #expect(rig.store.rows.isEmpty)

        // Erst ein Lesen unter der greifenden Epoche zeigt wieder etwas — ohne die gesperrte Zeile.
        let reload = Task { await rig.store.load(job(sourceA, epoch: OverviewFixture.enforced(list))) }
        await rig.reader.waitForCalls(3)
        await rig.reader.reply(2, OverviewFixture.listing([OverviewFixture.row(sourceA, "Kino")]))
        await reload.value
        #expect(titles(rig.store) == ["Kino"])
    }

    @Test func catalogChangeMakesAMarkedRowDisappearBeforeTheHeldReloadAnswers() async throws {
        let list = OverviewFixture.list()
        let epoch0 = OverviewFixture.enforced(list, catalog: 0)
        let rig = Rig(epoch: epoch0)
        await loadSettled(
            rig, job(sourceA, epoch: epoch0),
            OverviewFixture.listing([OverviewFixture.row(sourceA, "Kino"), OverviewFixture.row(sourceA, "Neu")])
        )
        #expect(titles(rig.store) == ["Kino", "Neu"])

        // Ein Import kennzeichnet „Neu" als erwachsen: Epoche steigt, das Neuladen ist angehalten.
        let epoch1 = OverviewFixture.enforced(list, catalog: 1)
        rig.locking.lockEpoch = epoch1
        #expect(rig.store.rows.isEmpty)
        let reload = Task { await rig.store.load(job(sourceA, epoch: epoch1)) }
        await rig.reader.waitForCalls(2)
        #expect(rig.store.rows.isEmpty)
        // Erst die Antwort des Neuladens unter der neuen Epoche macht wieder Zeilen sichtbar.
        await rig.reader.reply(1, OverviewFixture.listing([OverviewFixture.row(sourceA, "Kino")]))
        await reload.value
        #expect(titles(rig.store) == ["Kino"])
        #expect(!titles(rig.store).contains("Neu"))
    }

    @Test func catalogChangeWithoutEnforcingLockKeepsRowsVisible() async throws {
        let rig = Rig(epoch: .off)
        await loadSettled(rig, job(sourceA), OverviewFixture.listing(rows(sourceA, ["Kino"])))
        #expect(rig.store.isCurrent)
        #expect(titles(rig.store) == ["Kino"])
    }

    @Test func cancellationWritesNothingAndAllowsARetryOfTheSameJob() async throws {
        let rig = Rig()
        let task = Task { await rig.store.load(job(sourceA)) }
        await rig.reader.waitForCalls(1)
        task.cancel()
        await rig.reader.reply(0, OverviewFixture.listing(rows(sourceA, ["Kino"])))
        await task.value
        #expect(rig.store.rows.isEmpty)
        #expect(rig.store.phase == .idle)

        let retry = Task { await rig.store.load(job(sourceA)) }
        await rig.reader.waitForCalls(2)
        await rig.reader.reply(1, OverviewFixture.listing(rows(sourceA, ["Kino"])))
        await retry.value
        #expect(titles(rig.store) == ["Kino"])
    }

    @Test func cancellationErrorFromTheReaderLeavesNoLoadingPhase() async throws {
        let rig = Rig()
        let task = Task { await rig.store.load(job(sourceA)) }
        await rig.reader.waitForCalls(1)
        await rig.reader.fail(0, CancellationError())
        await task.value
        #expect(rig.store.phase == .idle)
    }

    @Test func failureFailsTheFirstLoadOnlyForTheCurrentGeneration() async throws {
        let rig = Rig()
        let old = Task { await rig.store.load(job(sourceA)) }
        await rig.reader.waitForCalls(1)
        let new = Task { await rig.store.load(job(sourceB)) }
        await rig.reader.waitForCalls(2)
        // Der Fehler des ersetzten Auftrags setzt keinen Zustand.
        await rig.reader.fail(0, OverviewWriteError())
        await old.value
        #expect(rig.store.phase == .loading)
        #expect(rig.store.readFailed == false)
        await rig.reader.fail(1, OverviewWriteError())
        await new.value
        #expect(rig.store.phase == .failed)
        #expect(rig.store.rows.isEmpty)
    }

    @Test func failedRefreshKeepsTheOldRowsAndFlagsIt() async throws {
        let rig = Rig()
        await loadSettled(rig, job(sourceA), OverviewFixture.listing(rows(sourceA, ["Kino"])))
        let refresh = Task { await rig.store.load(job(sourceA, token: 1)) }
        await rig.reader.waitForCalls(2)
        await rig.reader.fail(1, OverviewWriteError())
        await refresh.value
        #expect(titles(rig.store) == ["Kino"])
        #expect(rig.store.phase == .loaded)
        #expect(rig.store.readFailed)
    }

    @Test func failedFirstLoadCanBeRetriedWithTheSameJob() async throws {
        let rig = Rig()
        let first = Task { await rig.store.load(job(sourceA)) }
        await rig.reader.waitForCalls(1)
        await rig.reader.fail(0, OverviewWriteError())
        await first.value
        #expect(rig.store.phase == .failed)
        let retry = Task { await rig.store.load(job(sourceA)) }
        await rig.reader.waitForCalls(2)
        await rig.reader.reply(1, OverviewFixture.listing(rows(sourceA, ["Kino"])))
        await retry.value
        #expect(rig.store.phase == .loaded)
    }

    @Test func resetDropsEverythingAndLateAnswersStayOut() async throws {
        let rig = Rig()
        let task = Task { await rig.store.load(job(sourceA)) }
        await rig.reader.waitForCalls(1)
        rig.store.reset()
        await rig.reader.reply(0, OverviewFixture.listing(rows(sourceA, ["Kino"])))
        await task.value
        #expect(rig.store.rows.isEmpty)
        #expect(rig.store.phase == .idle)
        #expect(rig.store.job == nil)
    }

    // MARK: - Nachladen

    @Test func loadMoreAppendsOnlyAtTheMatchingOffset() async throws {
        let rig = Rig()
        await loadSettled(rig, job(sourceA), OverviewFixture.listing(rows(sourceA, ["A", "B"]), total: 4))
        let more = Task { await rig.store.loadMore() }
        await rig.reader.waitForCalls(2)
        #expect(await rig.reader.calls[1].offset == 2)
        #expect(rig.store.isLoadingMore)
        await rig.reader.reply(1, OverviewFixture.listing(rows(sourceA, ["C", "D"]), total: 4, offset: 2))
        await more.value
        #expect(titles(rig.store) == ["A", "B", "C", "D"])
        #expect(!rig.store.hasMore)
        #expect(!rig.store.isLoadingMore)
    }

    @Test func loadMoreAfterAJobChangeIsDropped() async throws {
        let rig = Rig()
        await loadSettled(rig, job(sourceA), OverviewFixture.listing(rows(sourceA, ["A", "B"]), total: 4))
        let more = Task { await rig.store.loadMore() }
        await rig.reader.waitForCalls(2)
        let switching = Task { await rig.store.load(job(sourceB)) }
        await rig.reader.waitForCalls(3)
        await rig.reader.reply(1, OverviewFixture.listing(rows(sourceA, ["C", "D"]), total: 4, offset: 2))
        await more.value
        #expect(rig.store.rows.isEmpty)
        await rig.reader.reply(2, OverviewFixture.listing(rows(sourceB, ["X"])))
        await switching.value
        #expect(titles(rig.store) == ["X"])
        #expect(!rig.store.isLoadingMore)
    }

    @Test func loadMoreWithAChangedTotalReloadsInsteadOfMixing() async throws {
        let rig = Rig()
        await loadSettled(rig, job(sourceA), OverviewFixture.listing(rows(sourceA, ["A", "B"]), total: 4))
        let more = Task { await rig.store.loadMore() }
        await rig.reader.waitForCalls(2)
        await rig.reader.reply(1, OverviewFixture.listing(rows(sourceA, ["C"]), total: 3, offset: 2))
        await rig.reader.waitForCalls(3)
        await rig.reader.reply(2, OverviewFixture.listing(rows(sourceA, ["A", "C", "D"]), total: 3))
        await more.value
        #expect(titles(rig.store) == ["A", "C", "D"])
    }

    @Test func loadMoreFailureKeepsTheLoadedRows() async throws {
        let rig = Rig()
        await loadSettled(rig, job(sourceA), OverviewFixture.listing(rows(sourceA, ["A"]), total: 2))
        let more = Task { await rig.store.loadMore() }
        await rig.reader.waitForCalls(2)
        await rig.reader.fail(1, OverviewWriteError())
        await more.value
        #expect(titles(rig.store) == ["A"])
        #expect(rig.store.readFailed)
        #expect(!rig.store.isLoadingMore)
    }
}
