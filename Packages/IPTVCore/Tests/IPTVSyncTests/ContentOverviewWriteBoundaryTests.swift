import Foundation
import SwiftData
import Testing
import IPTVModels
@testable import IPTVSync

/// B-906: Jeder Schreibweg der Übersicht holt seine Freigabe am **verbindlichen
/// Schreibbeginn** (nach dem Warten auf `SourceWriteGate.syncedUserData`), nicht beim Antippen.
///
/// Die Schreibwege des Repositorys: Einzelauge ausblenden, Einzelauge einblenden, Sammel ausblenden,
/// Sammel einblenden. Jeder läuft gegen zwei Auslöser, die zwischen Antippen und erstem Schreiben
/// eintreten: (1) die Sitzung sperrt wieder, (2) ein Katalogwechsel kennzeichnet die Kategorie neu als
/// erwachsen. Verlangt wird je Fall: Ausblendungen unverändert und derselbe Tab-Hinweis wie ohne
/// den Auftrag (`groupListing.hasLockedContent`).
@Suite struct ContentOverviewWriteBoundaryTests {
    private let source = UUID()
    private func key(_ title: String?) -> HiddenGroupKey { OverviewFixture.key(source, title) }

    fileprivate enum Way: CaseIterable, CustomStringConvertible {
        case eyeHide, eyeShow, bulkHide, bulkShow
        var description: String {
            switch self {
            case .eyeHide: "Auge ausblenden"
            case .eyeShow: "Auge einblenden"
            case .bulkHide: "Sammel ausblenden"
            case .bulkShow: "Sammel einblenden"
            }
        }
        var hides: Bool { self == .eyeHide || self == .bulkHide }
    }

    fileprivate enum Trigger: CaseIterable { case relock, catalogRecognizesTheCategory }

    private func setUp() throws -> (ModelContainer, HiddenGroupRepository) {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        try OverviewFixture.seed(container, source: source, groups: [("Kino", 10), ("Spezial", 10)])
        return (container, HiddenGroupRepository.make(modelContainer: container))
    }

    private func hiddenTitles(_ repo: HiddenGroupRepository) async throws -> Set<String?> {
        Set(try await repo.hiddenKeys(sourceIDs: [source]).map(\.groupTitle))
    }

    /// Hält das Nutzerdaten-Tor, startet `perform`, lässt `change` zwischen Antippen und erstem
    /// Schreiben laufen und gibt dann frei.
    private func runPaused(
        change: () async throws -> Void, perform: @escaping @Sendable () async throws -> Void
    ) async throws {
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
        let run = Task { try await perform() }
        for _ in 0..<50 { await Task.yield() }
        do { try await change() } catch {
            await held.open()
            throw error
        }
        await held.open()
        try await holder.value
        try await run.value
    }

    private func perform(
        _ way: Way, repo: HiddenGroupRepository, key target: HiddenGroupKey, box: ScopeBox
    ) -> @Sendable () async throws -> Void {
        let sourceID = source
        return {
            switch way {
            case .eyeHide, .eyeShow:
                _ = try await repo.setHidden(way.hides, key: target, locks: { box.read() })
            case .bulkHide, .bulkShow:
                _ = try await repo.setAllHidden(way.hides, sourceID: sourceID, kind: .vod, locks: { box.read() })
            }
        }
    }

    /// Ausgangslage vor dem Antippen und Erwartung nach dem Schreiben je Fall. „Ziel" ist die Kategorie,
    /// die beim Antippen änderbar aussah und am Schreibbeginn nicht mehr ist.
    private struct Case {
        let target: String
        let hiddenBefore: Set<String?>
        let hiddenAfter: Set<String?>
        let tabHintAfter: Bool
    }

    private func scenario(_ way: Way, _ trigger: Trigger) -> Case {
        switch (trigger, way) {
        case (.relock, .eyeHide): Case(target: "Kino", hiddenBefore: [], hiddenAfter: [], tabHintAfter: true)
        case (.relock, .eyeShow): Case(target: "Kino", hiddenBefore: ["Kino"], hiddenAfter: ["Kino"], tabHintAfter: false)
        case (.relock, .bulkHide): Case(target: "Kino", hiddenBefore: [], hiddenAfter: ["Spezial"], tabHintAfter: true)
        case (.relock, .bulkShow):
            Case(target: "Kino", hiddenBefore: ["Kino", "Spezial"], hiddenAfter: ["Kino"], tabHintAfter: false)
        case (.catalogRecognizesTheCategory, .eyeHide):
            Case(target: "Spezial", hiddenBefore: [], hiddenAfter: [], tabHintAfter: true)
        case (.catalogRecognizesTheCategory, .eyeShow):
            Case(target: "Spezial", hiddenBefore: ["Spezial"], hiddenAfter: ["Spezial"], tabHintAfter: false)
        case (.catalogRecognizesTheCategory, .bulkHide):
            Case(target: "Spezial", hiddenBefore: [], hiddenAfter: ["Kino"], tabHintAfter: true)
        case (.catalogRecognizesTheCategory, .bulkShow):
            Case(target: "Spezial", hiddenBefore: ["Kino", "Spezial"], hiddenAfter: ["Spezial"], tabHintAfter: false)
        }
    }

    @Test(arguments: Way.allCases, Trigger.allCases)
    fileprivate func waitingWritesLeaveLockedStateAndTabHintUnchanged(way: Way, trigger: Trigger) async throws {
        let (container, repo) = try setUp()
        let expected = scenario(way, trigger)
        let lockingKino = OverviewFixture.list(locked: [key("Kino")])
        // Am Schreibbeginn gilt: Sitzung gesperrt (Kino gesperrt) bzw. Erkennung greift (Spezial erwachsen).
        let enforced = ContentLockScope(snapshot: .enforced(trigger == .relock ? lockingKino : OverviewFixture.list()))
        // Beim Antippen war es noch offen bzw. noch nicht erkannt.
        let atTap = trigger == .relock ? ContentLockScope(snapshot: .unlocked, marking: lockingKino) : enforced
        let box = ScopeBox(atTap)
        for title in expected.hiddenBefore { try await repo.hide(sourceID: source, kind: .vod, groupTitle: title) }
        let target = key(expected.target)

        try await runPaused(
            change: {
                switch trigger {
                case .relock:
                    box.set(enforced)
                case .catalogRecognizesTheCategory:
                    let context = ModelContext(container)
                    for row in try context.fetch(FetchDescriptor<CachedChannelGroup>()) where row.groupTitle == "Spezial" {
                        row.adultChannelCount = row.channelCount
                    }
                    try context.save()
                }
            },
            perform: perform(way, repo: repo, key: target, box: box)
        )

        #expect(try await hiddenTitles(repo) == expected.hiddenAfter)
        let tabHint = try await ChannelCacheRepository.make(modelContainer: container)
            .groupListing(sourceIDs: [source], kind: .vod, locks: enforced).hasLockedContent
        #expect(tabHint == expected.tabHintAfter)
    }
}
