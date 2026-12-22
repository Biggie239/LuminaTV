import Foundation
import IPTVModels
import Testing
@testable import IPTVSync

/// B-906 Plan 4.5: Ergebnislose Aktionen, abgebrochene Schreib-Tasks und
/// flüchtige Zeilen im Speicher.
@MainActor
@Suite struct ContentOverviewStoreResultTests {
    private typealias Job = ContentOverviewStore.Job
    private typealias Rig = OverviewStoreRig
    private let sourceA = UUID()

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

    // MARK: - Ergebnislose Aktionen und abgebrochene Schreib-Tasks

    fileprivate enum Resultless: CaseIterable { case changedNothing, failed, cancelled }

    @Test(arguments: Resultless.allCases)
    fileprivate func aResultlessBulkRunKeepsARunningLoadForTheSameDisplay(outcome: Resultless) async throws {
        let rig = Rig()
        await loadSettled(rig, job(sourceA), OverviewFixture.listing(rows(sourceA, ["Kino"])))
        let reload = Task { await rig.store.load(job(sourceA, token: 1)) }
        await rig.reader.waitForCalls(2)
        switch outcome {
        case .changedNothing: await rig.writer.setChanged(false)
        case .failed: await rig.writer.setFailing(true)
        case .cancelled: await rig.writer.setFailure(CancellationError())
        }
        await rig.store.setAllHidden(true)
        #expect(await rig.reader.calls.count == 2)
        // Die gültige Leseantwort wird übernommen.
        await rig.reader.reply(1, OverviewFixture.listing(rows(sourceA, ["Kino", "Neu"])))
        await reload.value
        #expect(titles(rig.store) == ["Kino", "Neu"])
    }

    fileprivate enum Way: CaseIterable { case eye, bulk, lock }

    @Test(arguments: Way.allCases)
    fileprivate func aConfirmedWriteStillRefreshesWhenTheWritingTaskWasCancelled(way: Way) async throws {
        let rig = Rig(epoch: OverviewFixture.unlocked(OverviewFixture.list()))
        let kino = OverviewFixture.row(sourceA, "Kino")
        await loadSettled(rig, job(sourceA, epoch: rig.locking.lockEpoch), OverviewFixture.listing([kino]))
        let hold = Latch()
        await rig.writer.hold(hold)
        let action = Task {
            switch way {
            case .eye: await rig.store.setHidden(true, for: kino)
            case .bulk: await rig.store.setAllHidden(true)
            case .lock: await rig.store.closeLock(kino)
            }
        }
        action.cancel()
        await hold.open()
        // Das Nachladen läuft trotz des abgebrochenen Aufrufers und wird übernommen.
        await rig.reader.waitForCalls(2)
        await rig.reader.reply(1, OverviewFixture.listing([OverviewFixture.row(sourceA, "Kino", hidden: true)], hidden: 1))
        await action.value
        #expect(rig.store.rows.map(\.isHidden) == [true])
    }

    // MARK: - Flüchtige Zeilen geben keine Schreibfreigabe

    @Test func provisionalRowsAreShownButOfferNoWriteApproval() async throws {
        let rig = Rig(epoch: OverviewFixture.unlocked(OverviewFixture.list()))
        let kino = OverviewFixture.row(sourceA, "Kino")
        let provisional = ContentOverviewListing(
            rows: [kino], offset: 0, totalCount: 1, hiddenCount: 0, isProvisional: true
        )
        await loadSettled(rig, job(sourceA, epoch: rig.locking.lockEpoch), provisional)
        #expect(titles(rig.store) == ["Kino"])
        #expect(rig.store.isProvisional)
        #expect(!rig.store.allowsWriting)
        for hide in [true, false] {
            await rig.store.setHidden(hide, for: kino)
            await rig.store.setAllHidden(hide)
        }
        await rig.store.closeLock(kino)
        await rig.store.openLock(kino)
        #expect(rig.locking.opened.isEmpty)
        #expect(await rig.writer.singles.isEmpty)
        #expect(await rig.writer.bulks.isEmpty)
        #expect(rig.locking.closed.isEmpty)
    }

    // MARK: - Nachladen prüft den Kontext im eigenen Task

    fileprivate enum Writer: CaseIterable { case eye, bulk, lockClose, lockOpen }
    fileprivate enum Change: CaseIterable { case source, kind }

    /// Ein bestätigtes Schreiben für A; **genau zwischen Einreihen und Ausführen** des unabhängigen
    /// Nachlade-Tasks kommt ein `load` für B (anderer Quelle oder andere Art) an die Reihe. Die Testnaht
    /// reiht dieses `load` zu Beginn von `refreshAfterWrite` ein — also nach dem Schreiben, aber vor dem
    /// Task. Eine Prüfung **vor** dem Einreihen sähe noch A und ließe B verdrängen.
    @Test(arguments: Writer.allCases, Change.allCases)
    fileprivate func aConfirmedWriteForAIsNotReloadedOverALoadForB(writer: Writer, change: Change) async throws {
        let rig = Rig(epoch: OverviewFixture.unlocked(OverviewFixture.list()))
        let kino = OverviewFixture.row(sourceA, "Kino")
        let epoch = rig.locking.lockEpoch
        await loadSettled(rig, job(sourceA, epoch: epoch), OverviewFixture.listing([kino]))
        let target = change == .source ? job(UUID(), epoch: epoch) : job(sourceA, kind: .series, epoch: epoch)
        let store = rig.store
        store.testHookBeforeRefreshAfterWrite = { _ = Task { await store.load(target) } }
        let action = Task {
            switch writer {
            case .eye: await rig.store.setHidden(true, for: kino)
            case .bulk: await rig.store.setAllHidden(true)
            case .lockClose: await rig.store.closeLock(kino)
            case .lockOpen: await rig.store.openLock(OverviewFixture.row(sourceA, "Kino", lock: .locked))
            }
        }
        // Keine zusätzliche Lesung für A: nur die erste Lesung und die von B.
        await rig.reader.waitForCalls(2)
        for _ in 0..<200 { await Task.yield() }
        let callCount = await rig.reader.calls.count
        #expect(callCount == 2)
        let call = await rig.reader.calls[1]
        #expect(call.sourceID == target.sourceID && call.kind == target.kind)
        await rig.reader.reply(1, OverviewFixture.listing(rows(target.sourceID ?? sourceA, ["B1"])))
        // Ein fälschlich eingereihtes Nachladen für A würde hier hängen: beenden, damit der Test fehlschlägt statt zu hängen.
        if callCount > 2 { await rig.reader.reply(2, OverviewFixture.listing([])) }
        await action.value
        for _ in 0..<200 where rig.store.phase != .loaded { await Task.yield() }
        #expect(rig.store.phase == .loaded)
        #expect(titles(rig.store) == ["B1"])
        #expect(!rig.store.readFailed)
    }

    // MARK: - Schreibfreigabe gehört zum ganzen angezeigten Stand

    private func page(_ names: [String], offset: Int, total: Int = 4, provisional: Bool) -> ContentOverviewListing {
        ContentOverviewListing(
            rows: rows(sourceA, names.map { Optional($0) }), offset: offset, totalCount: total, hiddenCount: 0,
            isProvisional: provisional
        )
    }

    /// Alle vier Aktionen (Auge beide Richtungen, Sammel beide Richtungen, beide Schlösser) tun nichts.
    private func expectEveryActionBlocked(_ rig: Rig, _ row: ContentOverviewRow) async {
        for hide in [true, false] {
            await rig.store.setHidden(hide, for: row)
            await rig.store.setAllHidden(hide)
        }
        await rig.store.closeLock(row)
        await rig.store.openLock(row)
        #expect(await rig.writer.singles.isEmpty)
        #expect(await rig.writer.bulks.isEmpty)
        #expect(rig.locking.closed.isEmpty)
        #expect(rig.locking.opened.isEmpty)
    }

    @Test func storedToProvisionalRevokesWritingAtOnceAndAFailedReadKeepsItBlockedUntilAStoredFirstPage() async throws {
        let rig = Rig(epoch: OverviewFixture.unlocked(OverviewFixture.list()))
        let epoch = rig.locking.lockEpoch
        await loadSettled(rig, job(sourceA, epoch: epoch), page(["A", "B"], offset: 0, provisional: false))
        #expect(rig.store.allowsWriting)
        let row = rig.store.rows[0]

        let more = Task { await rig.store.loadMore() }
        await rig.reader.waitForCalls(2)
        // Gleicher Versatz, gleiche Gesamtzahl, aber flüchtig: nicht verbinden, Freigabe sofort entziehen.
        await rig.reader.reply(1, page(["C", "D"], offset: 2, provisional: true))
        await rig.reader.waitForCalls(3)
        #expect(titles(rig.store) == ["A", "B"])
        #expect(!rig.store.allowsWriting)
        await expectEveryActionBlocked(rig, row)

        // Die neue Erstlesung scheitert: die Daten bleiben sichtbar, Schreiben bleibt aus.
        await rig.reader.fail(2, OverviewWriteError())
        await more.value
        #expect(titles(rig.store) == ["A", "B"])
        #expect(rig.store.readFailed)
        #expect(!rig.store.allowsWriting)
        await expectEveryActionBlocked(rig, row)

        // Erst eine passende, gespeicherte Erstseite gibt wieder frei.
        let reload = Task { await rig.store.load(job(sourceA, epoch: epoch, token: 1)) }
        await rig.reader.waitForCalls(4)
        #expect(!rig.store.allowsWriting)
        await rig.reader.reply(3, page(["A", "B", "C", "D"], offset: 0, provisional: false))
        await reload.value
        #expect(rig.store.allowsWriting)
    }

    @Test func provisionalToStoredNextPageIsNotMergedAndOnlyTheStoredFirstPageReleases() async throws {
        let rig = Rig(epoch: OverviewFixture.unlocked(OverviewFixture.list()))
        await loadSettled(
            rig, job(sourceA, epoch: rig.locking.lockEpoch), page(["A", "B"], offset: 0, provisional: true)
        )
        #expect(!rig.store.allowsWriting)
        let more = Task { await rig.store.loadMore() }
        await rig.reader.waitForCalls(2)
        await rig.reader.reply(1, page(["C", "D"], offset: 2, provisional: false))
        await rig.reader.waitForCalls(3)
        #expect(titles(rig.store) == ["A", "B"])
        #expect(!rig.store.allowsWriting)
        await rig.reader.reply(2, page(["A", "B", "C", "D"], offset: 0, provisional: false))
        await more.value
        #expect(titles(rig.store) == ["A", "B", "C", "D"])
        #expect(rig.store.allowsWriting)
    }
}
