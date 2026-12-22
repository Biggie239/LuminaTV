import Foundation
import SwiftData
import Testing
import IPTVModels
@testable import IPTVSync

/// B-906: Bestätigt leerer Katalog räumt veraltete Ausblendungen — nur ohne
/// greifende Sperre und nur, solange die Bestätigung an der Löschfreigabe noch gilt.
@Suite struct ContentOverviewEmptyCatalogTests {
    private let source = UUID()
    private func key(_ title: String?) -> HiddenGroupKey { OverviewFixture.key(source, title) }

    // MARK: - Bestätigt leerer Katalog räumt veraltete Ausblendungen

    /// Eine vorhandene Quelle ohne Kanäle der Art `.vod`, mit verwaister iCloud-Ausblendung — dazu eine
    /// andere Quelle und eine andere Art derselben Quelle, die unberührt bleiben müssen.
    private func emptyCatalogWithOrphans() async throws -> (HiddenGroupRepository, UUID) {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        try seedSource(sourceID: source, in: container)
        let other = UUID()
        try seedSource(sourceID: other, in: container)
        let repo = HiddenGroupRepository.make(modelContainer: container)
        try await repo.hide(sourceID: source, kind: .vod, groupTitle: "Waise")
        try await repo.hide(sourceID: source, kind: .series, groupTitle: "Andere Art")
        try await repo.hide(sourceID: other, kind: .vod, groupTitle: "Andere Quelle")
        return (repo, other)
    }

    private func untouched(_ repo: HiddenGroupRepository, other: UUID) async throws -> Bool {
        let series = try await repo.hiddenKeys(sourceIDs: [source]).filter { $0.kind == .series }.map(\.groupTitle)
        let otherSource = try await repo.hiddenKeys(sourceIDs: [other]).map(\.groupTitle)
        return series == ["Andere Art"] && otherSource == ["Andere Quelle"]
    }

    @Test(arguments: [
        ContentLockScope.off,
        ContentLockScope(snapshot: .unlocked, marking: ContentLockList(lockedGroups: [])!)
    ])
    func showAllCleansOrphanedHidesOfAConfirmedlyEmptyCatalogWithoutAnActiveLock(scope: ContentLockScope) async throws {
        let (repo, other) = try await emptyCatalogWithOrphans()
        #expect(try await repo.setAllHidden(false, sourceID: source, kind: .vod, locks: { scope }) == 1)
        #expect(try await repo.hiddenKeys(sourceIDs: [source]).filter { $0.kind == .vod }.isEmpty)
        // Zweiter Lauf ändert nichts; andere Art und andere Quelle bleiben.
        #expect(try await repo.setAllHidden(false, sourceID: source, kind: .vod, locks: { scope }) == 0)
        #expect(try await untouched(repo, other: other))
    }

    @Test func orphanedHidesAreKeptUnderAnActiveLockAndWhileTheCountIsProvisional() async throws {
        let (repo, other) = try await emptyCatalogWithOrphans()
        let enforced = ContentLockScope(snapshot: .enforced(OverviewFixture.list()))
        let everything = ContentLockScope(snapshot: .lockEverything)
        #expect(try await repo.setAllHidden(false, sourceID: source, kind: .vod, locks: { enforced }) == 0)
        #expect(try await repo.setAllHidden(false, sourceID: source, kind: .vod, locks: { everything }) == 0)
        // Hide-Richtung schreibt im leeren Katalog nie.
        #expect(try await repo.setAllHidden(true, sourceID: source, kind: .vod, locks: { .off }) == 0)

        // Überlappender Import: leer ist nicht bestätigt (der Import kann füllen) → nichts räumen.
        ImportActivityRegistry.shared.begin(sourceID: source)
        defer { ImportActivityRegistry.shared.end(sourceID: source) }
        #expect(try await repo.setAllHidden(false, sourceID: source, kind: .vod, locks: { .off }) == 0)

        let vod = try await repo.hiddenKeys(sourceIDs: [source]).filter { $0.kind == .vod }.map(\.groupTitle)
        #expect(vod == ["Waise"])
        #expect(try await untouched(repo, other: other))
    }

    @Test func eyeCanUnhideAnOrphanInAConfirmedlyEmptyCatalogOnlyWithoutAnActiveLock() async throws {
        let (repo, _) = try await emptyCatalogWithOrphans()
        let enforced = ContentLockScope(snapshot: .enforced(OverviewFixture.list()))
        #expect(try await repo.setHidden(false, key: key("Waise"), locks: { enforced }) == false)
        #expect(try await repo.setHidden(true, key: key("Neu"), locks: { .off }) == false)
        #expect(try await repo.setHidden(false, key: key("Waise"), locks: { .off }))
    }

    // MARK: - Ein später gestarteter Import entwertet den bestätigten Leerstand

    /// Löschwege auf „bestätigt leer": (1) Sammel-Einblenden, (2) Einzel-Einblenden. Ausblenden löscht nie;
    /// kein anderer Aufrufer löscht Ausblendungen der Übersicht. Beide Löschwege laufen durch dieselbe
    /// Freigabe in `resolveTargets`. Der Import beginnt (bzw. beginnt und endet) in der `locks`-Closure —
    /// also nach der Bestätigung und nach dem Nutzerdaten-Tor, aber vor dem Löschen.
    fileprivate enum Deleter: CaseIterable { case bulk, single }
    fileprivate enum ImportTiming: CaseIterable { case startsAndStaysRunning, startsAndEnds, none }

    @Test(arguments: Deleter.allCases, ImportTiming.allCases)
    fileprivate func anImportBetweenConfirmationAndWriteKeepsTheHidesElseTheyAreCleaned(
        deleter: Deleter, timing: ImportTiming
    ) async throws {
        let (repo, other) = try await emptyCatalogWithOrphans()
        let sourceID = source
        let locks: @Sendable () async -> ContentLockScope = {
            switch timing {
            case .startsAndStaysRunning: ImportActivityRegistry.shared.begin(sourceID: sourceID)
            case .startsAndEnds:
                ImportActivityRegistry.shared.begin(sourceID: sourceID)
                ImportActivityRegistry.shared.end(sourceID: sourceID)
            case .none: break
            }
            return .off
        }
        defer { if timing == .startsAndStaysRunning { ImportActivityRegistry.shared.end(sourceID: sourceID) } }

        let changed: Int
        switch deleter {
        case .bulk:
            changed = try await repo.setAllHidden(false, sourceID: source, kind: .vod, locks: locks)
        case .single:
            changed = try await repo.setHidden(false, key: key("Waise"), locks: locks) ? 1 : 0
        }
        let vod = try await repo.hiddenKeys(sourceIDs: [source]).filter { $0.kind == .vod }.map(\.groupTitle)
        if timing == .none {
            #expect(changed == 1)
            #expect(vod.isEmpty)
            // Zweiter Lauf ändert 0.
            let again = try await repo.setAllHidden(false, sourceID: source, kind: .vod, locks: { .off })
            #expect(again == 0)
        } else {
            #expect(changed == 0)
            #expect(vod == ["Waise"])
        }
        #expect(try await untouched(repo, other: other))
    }
}
