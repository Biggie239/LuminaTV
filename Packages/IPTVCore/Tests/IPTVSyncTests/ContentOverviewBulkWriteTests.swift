import Foundation
import SwiftData
import Testing
import IPTVModels
@testable import IPTVSync

/// B-906: `HiddenGroupRepository.setAllHidden` und `setHidden` — idempotent, Gesperrtes unberührt,
/// Quelle fehlt, Reset-Tor, viele Kategorien, gemischter Ausgangszustand, Zielmenge nach dem Warten.
@Suite struct ContentOverviewBulkWriteTests {
    private let source = UUID()

    private func key(_ title: String?) -> HiddenGroupKey { OverviewFixture.key(source, title) }

    private func setUp(
        groups: [(String?, Int)] = [("Kino", 5), ("Privat", 7), ("XXX Movies", 9), (nil, 3)]
    ) throws -> (ModelContainer, HiddenGroupRepository) {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        try OverviewFixture.seed(container, source: source, groups: groups)
        return (container, HiddenGroupRepository.make(modelContainer: container))
    }

    private func bulk(
        _ repo: HiddenGroupRepository, hide: Bool, scope: ContentLockScope = .off
    ) async throws -> Int {
        try await repo.setAllHidden(hide, sourceID: source, kind: .vod) { scope }
    }

    private func hiddenTitles(_ repo: HiddenGroupRepository) async throws -> Set<String?> {
        Set(try await repo.hiddenKeys(sourceIDs: [source]).map(\.groupTitle))
    }

    private var enforcedScope: ContentLockScope {
        ContentLockScope(snapshot: .enforced(OverviewFixture.list(locked: [key("Privat")])))
    }

    @Test func hideAllIsIdempotentAndShowAllClears() async throws {
        let (_, repo) = try setUp()
        #expect(try await bulk(repo, hide: true) == 4)
        #expect(try await hiddenTitles(repo) == ["Kino", "Privat", "XXX Movies", nil])
        #expect(try await bulk(repo, hide: true) == 0)
        #expect(try await bulk(repo, hide: false) == 4)
        #expect(try await bulk(repo, hide: false) == 0)
        #expect(try await hiddenTitles(repo).isEmpty)
    }

    /// Plan 7, Wiederherstellung: „Alle anzeigen" nach „Alle ausblenden" ist nicht verlustfrei.
    @Test func mixedStartingStateIsFullyShownAgainAndStaleHidesAreSwept() async throws {
        let (_, repo) = try setUp()
        try await repo.hide(sourceID: source, kind: .vod, groupTitle: "Kino")
        try await repo.hide(sourceID: source, kind: .vod, groupTitle: "Gibt es nicht mehr")
        #expect(try await bulk(repo, hide: true) == 3)
        #expect(try await bulk(repo, hide: false) == 5)
        #expect(try await hiddenTitles(repo).isEmpty)
    }

    @Test func duplicatesAndEmptyTitleRowsAreRemovedAndNotDoubled() async throws {
        let (_, repo) = try setUp()
        try await repo.insertForTest(sourceID: source, kind: .vod, groupTitle: "")
        try await repo.insertForTest(sourceID: source, kind: .vod, groupTitle: "Kino")
        try await repo.insertForTest(sourceID: source, kind: .vod, groupTitle: "Kino")
        // „Ohne Gruppe" (als "") und „Kino" stehen schon; es fehlen „Privat" und „XXX Movies".
        #expect(try await bulk(repo, hide: true) == 2)
        #expect(try await bulk(repo, hide: false) == 5)
        #expect(try await hiddenTitles(repo).isEmpty)
    }

    @Test func otherKindAndOtherSourceStayUntouched() async throws {
        let (container, repo) = try setUp()
        let other = UUID()
        try seedSource(sourceID: other, in: container)
        try await repo.hide(sourceID: other, kind: .vod, groupTitle: "Kino")
        try await repo.hide(sourceID: source, kind: .series, groupTitle: "Serie")
        _ = try await bulk(repo, hide: true)
        _ = try await bulk(repo, hide: false)
        #expect(try await repo.hiddenKeys(sourceIDs: [other]).count == 1)
        #expect(try await repo.hiddenKeys(sourceIDs: [source]).map(\.kind) == [.series])
    }

    @Test func enforcedLeavesLockedAndRecognizedUntouchedInBothDirections() async throws {
        let (_, repo) = try setUp()
        // Vorher ausgeblendet UND gesperrt, dazu eine veraltete Ausblendung.
        try await repo.hide(sourceID: source, kind: .vod, groupTitle: "Privat")
        try await repo.hide(sourceID: source, kind: .vod, groupTitle: "Alt")

        #expect(try await bulk(repo, hide: true, scope: enforcedScope) == 2)
        #expect(try await hiddenTitles(repo) == ["Privat", "Alt", "Kino", nil])

        // „Alle anzeigen" vor der PIN: Privat (gesperrt) und die veraltete Zeile bleiben; erkannt blieb nie berührt.
        #expect(try await bulk(repo, hide: false, scope: enforcedScope) == 2)
        #expect(try await hiddenTitles(repo) == ["Privat", "Alt"])
    }

    @Test func releasedRecognizedRowCountsAsShownWhenEnforced() async throws {
        let (_, repo) = try setUp()
        let list = OverviewFixture.list(locked: [key("Privat")], exempt: [key("XXX Movies")])
        let scope = ContentLockScope(snapshot: .enforced(list))
        #expect(try await bulk(repo, hide: true, scope: scope) == 3)
        #expect(try await hiddenTitles(repo) == ["Kino", "XXX Movies", nil])
    }

    @Test func openSessionTouchesEverythingIncludingLockedRows() async throws {
        let (_, repo) = try setUp()
        let list = OverviewFixture.list(locked: [key("Privat")])
        let scope = ContentLockScope(snapshot: .unlocked, marking: list)
        #expect(try await bulk(repo, hide: true, scope: scope) == 4)
        #expect(try await bulk(repo, hide: false, scope: scope) == 4)
    }

    /// Plan 9a Punkt 9: Bei „alles gesperrt" schreibt der Sammel-Lauf nichts; die Tab-Zeile bleibt.
    @Test func lockEverythingWritesNothingAndLeavesTheTabRowAlone() async throws {
        let (container, repo) = try setUp()
        let everything = ContentLockScope(snapshot: .lockEverything)
        #expect(try await bulk(repo, hide: true, scope: everything) == 0)
        try await repo.hide(sourceID: source, kind: .vod, groupTitle: "Kino")
        #expect(try await bulk(repo, hide: false, scope: everything) == 0)
        #expect(try await hiddenTitles(repo) == ["Kino"])
        let tabs = try await ChannelCacheRepository.make(modelContainer: container)
            .groupListing(sourceIDs: [source], kind: .vod, locks: everything)
        #expect(tabs.hasLockedContent)
    }

    @Test func missingSourceThrowsAndWritesNothing() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repo = HiddenGroupRepository.make(modelContainer: container)
        await #expect(throws: ImportError.self) { _ = try await bulk(repo, hide: true) }
        let rows = try ModelContext(container).fetchCount(FetchDescriptor<HiddenGroup>())
        #expect(rows == 0)
    }

    @Test func engagedResetGateRefusesAndLeavesNoRowBehind() async throws {
        let (container, repo) = try setUp()
        let gate = ActivityQuiesce()
        gate.engage()
        await ActivityQuiesce.$current.withValue(gate) {
            await #expect(throws: ActivityQuiesced.self) { _ = try await bulk(repo, hide: true) }
        }
        #expect(try ModelContext(container).fetchCount(FetchDescriptor<HiddenGroup>()) == 0)
        // Nach der Ablehnung ist der Kontext sauber: ein späterer Lauf schreibt genau die Zielmenge.
        #expect(try await bulk(repo, hide: true) == 4)
    }

    @Test func fiveThousandCategoriesAreWrittenAndClearedInOneRun() async throws {
        let groups = (0..<5_000).map { (Optional("Kat \($0)"), 1) }
        let (container, repo) = try setUp(groups: groups)
        #expect(try await bulk(repo, hide: true) == 5_000)
        #expect(try ModelContext(container).fetchCount(FetchDescriptor<HiddenGroup>()) == 5_000)
        #expect(try await bulk(repo, hide: true) == 0)
        #expect(try await bulk(repo, hide: false) == 5_000)
        #expect(try ModelContext(container).fetchCount(FetchDescriptor<HiddenGroup>()) == 0)
    }

    /// Plan 9a Punkt 4: Zielmenge und Sperrstand entstehen erst NACH dem Warten auf die Schreibsperre.
    @Test func lockStateIsReadOnlyAfterTheWriteGateWasWon() async throws {
        let (_, repo) = try setUp()
        let box = ScopeBox(.off)
        let sourceID = source
        let held = Latch()
        let entered = Latch()
        let holder = Task {
            try await SourceWriteGate.withExclusiveAccess(sourceID: sourceID, on: .syncedUserData) {
                await entered.open()
                await held.wait()
            }
        }
        await entered.wait()
        let run = Task { try await repo.setAllHidden(true, sourceID: sourceID, kind: .vod) { box.read() } }
        // Die Sperre hält den Lauf fest; der Sperrstand ändert sich währenddessen.
        for _ in 0..<50 { await Task.yield() }
        #expect(box.reads == 0)
        box.set(enforcedScope)
        await held.open()
        try await holder.value
        _ = try await run.value
        #expect(box.reads == 1)
        // „Privat" war beim Antippen offen, beim Schreiben aber gesperrt: bleibt unberührt.
        #expect(try await hiddenTitles(repo) == ["Kino", nil])
    }

    @Test func singleHiddenWriteFoldsTheEmptyTitleAndRemovesAllDuplicates() async throws {
        let (_, repo) = try setUp()
        try await repo.setHidden(true, key: key(nil), locks: { .off })
        try await repo.setHidden(true, key: key(""), locks: { .off })
        try await repo.insertForTest(sourceID: source, kind: .vod, groupTitle: "")
        #expect(try await repo.hiddenKeys(sourceIDs: [source]).count == 2)
        try await repo.setHidden(false, key: key(nil), locks: { .off })
        #expect(try await hiddenTitles(repo).isEmpty)
    }

    @Test func singleHiddenWriteForAMissingSourceThrows() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repo = HiddenGroupRepository.make(modelContainer: container)
        await #expect(throws: ImportError.self) { _ = try await repo.setHidden(true, key: key("Kino"), locks: { .off }) }
    }
}
