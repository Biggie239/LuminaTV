import Foundation
import SwiftData
import Testing
import IPTVModels
@testable import IPTVSync

/// B-906: Lesepfad und Schreibwege ermitteln dieselbe Zielmenge — auch im Altbestand
/// ohne Gruppenaggregate — und halten die Grenze für synchronisierte Ausblendungen ein.
@Suite struct ContentOverviewTargetsTests {
    private let source = UUID()
    private func key(_ title: String?) -> HiddenGroupKey { OverviewFixture.key(source, title) }

    /// Altbestand: Kanäle ohne eine einzige `CachedChannelGroup`-Zeile.
    private func legacyContainer() throws -> ModelContainer {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        try seedSource(sourceID: source, in: container)
        let context = ModelContext(container)
        let titles: [String?] = ["Kino", "Doku", nil]
        for (index, title) in titles.enumerated() {
            context.insert(CachedChannel(
                streamID: "v\(index)", name: "Titel \(index)", groupTitle: title, kind: .vod, sourceID: source
            ))
        }
        try context.save()
        #expect(try context.fetchCount(FetchDescriptor<CachedChannelGroup>()) == 0)
        return container
    }

    private func hiddenTitles(_ repo: HiddenGroupRepository) async throws -> Set<String?> {
        Set(try await repo.hiddenKeys(sourceIDs: [source]).map(\.groupTitle))
    }

    // MARK: - Altbestand

    @Test func bulkHideHealsALegacyCatalogAndTargetsWhatTheReadPathShows() async throws {
        let container = try legacyContainer()
        let repo = HiddenGroupRepository.make(modelContainer: container)
        #expect(try await repo.setAllHidden(true, sourceID: source, kind: .vod, locks: { .off }) == 3)
        #expect(try await hiddenTitles(repo) == ["Kino", "Doku", nil])
        let listing = try await ChannelCacheRepository.make(modelContainer: container).contentOverview(
            sourceID: source, kind: .vod, locks: .off, offset: 0, limit: 100
        )
        #expect(listing.rows.map(\.key.groupTitle) == [nil, "Doku", "Kino"])
        #expect(listing.rows.allSatisfy { $0.isHidden })
    }

    @Test func bulkShowHealsALegacyCatalogAndUnhidesWhatTheReadPathShows() async throws {
        let container = try legacyContainer()
        let repo = HiddenGroupRepository.make(modelContainer: container)
        try await repo.hide(sourceID: source, kind: .vod, groupTitle: "Kino")
        try await repo.hide(sourceID: source, kind: .vod, groupTitle: "Doku")
        let enforced = ContentLockScope(snapshot: .enforced(OverviewFixture.list(locked: [key("Doku")])))
        // Unter greifender Sperre zählt nur, was die Liste zeigt (nach der Heilung: „Ohne Gruppe" und „Kino").
        #expect(try await repo.setAllHidden(false, sourceID: source, kind: .vod, locks: { enforced }) == 1)
        #expect(try await hiddenTitles(repo) == ["Doku"])
    }

    @Test func eyeWritesHealALegacyCatalogInBothDirections() async throws {
        let container = try legacyContainer()
        let repo = HiddenGroupRepository.make(modelContainer: container)
        let enforced = ContentLockScope(snapshot: .enforced(OverviewFixture.list(locked: [key("Doku")])))
        // Ohne Heilung wäre „Kino" unter greifender Sperre nicht in der Zielmenge und würde abgelehnt.
        #expect(try await repo.setHidden(true, key: key("Kino"), locks: { enforced }))
        #expect(try await hiddenTitles(repo) == ["Kino"])
        #expect(try await repo.setHidden(true, key: key("Doku"), locks: { enforced }) == false)
        #expect(try await repo.setHidden(false, key: key("Kino"), locks: { enforced }))
        #expect(try await hiddenTitles(repo).isEmpty)
    }

    // MARK: - Synchronisierte Ausblendung mit erkanntem Namen (P4)

    private func catalogWithAdultNamedHidden() async throws -> (ModelContainer, HiddenGroupRepository) {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        try OverviewFixture.seed(container, source: source, groups: [("Kino", 5), ("Nur Erwachsene XXX", 5)])
        return (container, HiddenGroupRepository.make(modelContainer: container))
    }

    private var enforcedDefault: ContentLockScope {
        ContentLockScope(snapshot: .enforced(OverviewFixture.list()))
    }

    /// Ein anderes Gerät hat „XXX Orphan" ausgeblendet; auf diesem Gerät gibt es dazu keine Katalogzeile.
    @Test func orphanedSyncedHideWithARecognizedNameStaysHiddenUntouchedAndInvisibleWhenEnforced() async throws {
        let (container, repo) = try await catalogWithAdultNamedHidden()
        try await repo.insertForTest(sourceID: source, kind: .vod, groupTitle: "XXX Orphan")
        let enforced = enforcedDefault

        // Lesepfad: keine Zeile, keine Zahl, kein Hinweis auf die verwaiste Ausblendung.
        let listing = try await ChannelCacheRepository.make(modelContainer: container).contentOverview(
            sourceID: source, kind: .vod, locks: enforced, offset: 0, limit: 100
        )
        #expect(listing.rows.map(\.key.groupTitle) == ["Kino"])
        #expect(listing.totalCount == 1)
        #expect(listing.hiddenCount == 0)
        #expect(listing.staleLockedGroups.isEmpty)

        // Sammel in beide Richtungen: die verwaiste Zeile bleibt, nur „Kino" ändert sich.
        #expect(try await repo.setAllHidden(true, sourceID: source, kind: .vod, locks: { enforced }) == 1)
        #expect(try await hiddenTitles(repo) == ["XXX Orphan", "Kino"])
        #expect(try await repo.setAllHidden(false, sourceID: source, kind: .vod, locks: { enforced }) == 1)
        #expect(try await hiddenTitles(repo) == ["XXX Orphan"])

        // Einzelauge: das Ziel ist nicht in der Zielmenge und wird in beide Richtungen abgelehnt.
        #expect(try await repo.setHidden(false, key: key("XXX Orphan"), locks: { enforced }) == false)
        #expect(try await repo.setHidden(true, key: key("XXX Orphan"), locks: { enforced }) == false)
        #expect(try await hiddenTitles(repo) == ["XXX Orphan"])
    }

    /// Eine bereits ausgeblendete erkannte Kategorie MIT Katalogzeile: „Alle anzeigen" vor der PIN
    /// lässt sie ausgeblendet (Löschpfad), und der Tab-Hinweis bleibt unverändert.
    @Test func hiddenRecognizedCategoryWithACatalogRowSurvivesShowAllBeforeThePIN() async throws {
        let (container, repo) = try await catalogWithAdultNamedHidden()
        try await repo.hide(sourceID: source, kind: .vod, groupTitle: "Nur Erwachsene XXX")
        try await repo.hide(sourceID: source, kind: .vod, groupTitle: "Kino")
        let enforced = enforcedDefault
        let cache = ChannelCacheRepository.make(modelContainer: container)
        let hintBefore = try await cache.groupListing(sourceIDs: [source], kind: .vod, locks: enforced).hasLockedContent

        #expect(try await repo.setAllHidden(false, sourceID: source, kind: .vod, locks: { enforced }) == 1)
        #expect(try await hiddenTitles(repo) == ["Nur Erwachsene XXX"])
        let hintAfter = try await cache.groupListing(sourceIDs: [source], kind: .vod, locks: enforced).hasLockedContent
        #expect(hintAfter == hintBefore)
        // Das Einzelauge kann sie vor der PIN ebenfalls weder einblenden noch ändern.
        #expect(try await repo.setHidden(false, key: key("Nur Erwachsene XXX"), locks: { enforced }) == false)
        #expect(try await hiddenTitles(repo) == ["Nur Erwachsene XXX"])
    }

    /// Nach der PIN (offene Sitzung) gilt dieselbe Zeile als änderbar.
    @Test func theSameRowsBecomeChangeableInAnOpenSession() async throws {
        let (_, repo) = try await catalogWithAdultNamedHidden()
        try await repo.hide(sourceID: source, kind: .vod, groupTitle: "Nur Erwachsene XXX")
        let open = ContentLockScope(snapshot: .unlocked, marking: OverviewFixture.list())
        #expect(try await repo.setHidden(false, key: key("Nur Erwachsene XXX"), locks: { open }))
        #expect(try await hiddenTitles(repo).isEmpty)
    }

    // MARK: - Bereitschaftsregel bei überlappendem Import

    /// Altbestand ohne Aggregate, während ein Import läuft: Die Heilung liefert nur eine flüchtige
    /// Zählung. Das Lesemodell zeigt sie als vorläufig; kein Schreibweg bekommt daraus eine Freigabe.
    @Test func provisionalRowsFromAnOverlappingImportNeverGiveAWriteApproval() async throws {
        let container = try legacyContainer()
        let repo = HiddenGroupRepository.make(modelContainer: container)
        let cache = ChannelCacheRepository.make(modelContainer: container)
        let enforced = ContentLockScope(snapshot: .enforced(OverviewFixture.list()))
        ImportActivityRegistry.shared.begin(sourceID: source)
        var importEnded = false
        defer { if !importEnded { ImportActivityRegistry.shared.end(sourceID: source) } }

        let provisional = try await cache.contentOverview(sourceID: source, kind: .vod, locks: .off, offset: 0, limit: 100)
        #expect(provisional.isProvisional)
        #expect(provisional.rows.map(\.key.groupTitle) == [nil, "Doku", "Kino"])
        #expect(try ModelContext(container).fetchCount(FetchDescriptor<CachedChannelGroup>()) == 0)

        // Alle vier Schreibwege: keine Freigabe aus flüchtigen Daten, nichts wird geschrieben.
        #expect(try await repo.setAllHidden(true, sourceID: source, kind: .vod, locks: { .off }) == 0)
        #expect(try await repo.setAllHidden(true, sourceID: source, kind: .vod, locks: { enforced }) == 0)
        #expect(try await repo.setHidden(true, key: key("Kino"), locks: { .off }) == false)
        #expect(try await repo.setHidden(true, key: key("Kino"), locks: { enforced }) == false)
        #expect(try await hiddenTitles(repo).isEmpty)

        // Nach dem Import-Ende: Heilung persistiert, beide Pfade stimmen überein und schreiben.
        ImportActivityRegistry.shared.end(sourceID: source)
        importEnded = true
        let ready = try await cache.contentOverview(sourceID: source, kind: .vod, locks: .off, offset: 0, limit: 100)
        #expect(!ready.isProvisional)
        #expect(ready.rows.map(\.key.groupTitle) == provisional.rows.map(\.key.groupTitle))
        #expect(try await repo.setAllHidden(true, sourceID: source, kind: .vod, locks: { .off }) == 3)
    }

    // MARK: - Laufzeit des Sammel-Einblendens

    @Test func showAllUnderEnforcedLockWithManyHiddenRowsStaysFast() async throws {
        let groups = (0..<5_000).map { (Optional("Kat \($0)"), 1) }
        let container = try ModelContainerFactory.makeInMemoryContainer()
        try OverviewFixture.seed(container, source: source, groups: groups)
        let repo = HiddenGroupRepository.make(modelContainer: container)
        #expect(try await repo.setAllHidden(true, sourceID: source, kind: .vod, locks: { .off }) == 5_000)
        // Dazu eine verwaiste Ausblendung, die unter greifender Sperre stehen bleiben muss.
        try await repo.hide(sourceID: source, kind: .vod, groupTitle: "Verwaist")

        let enforced = ContentLockScope(snapshot: .enforced(OverviewFixture.list(locked: [key("Kat 7")])))
        let clock = ContinuousClock()
        var removed = 0
        let elapsed = try await clock.measure {
            removed = try await repo.setAllHidden(false, sourceID: source, kind: .vod, locks: { enforced })
        }
        #expect(removed == 4_999)
        #expect(try await hiddenTitles(repo) == ["Kat 7", "Verwaist"])
        // Gemessen wird nur grob mitprotokolliert; die Schranke fängt eine quadratische Schleife ab.
        print("B-906 Sammel-Einblenden unter Sperre, 5.000 Zeilen: \(elapsed)")
        #expect(elapsed < .seconds(30))
    }

    // MARK: - Bereitschaft verrät nichts Gesperrtes

    private func legacySource(titles: [String?], in container: ModelContainer) throws -> UUID {
        let id = UUID()
        try seedSource(sourceID: id, in: container)
        let context = ModelContext(container)
        for (index, title) in titles.enumerated() {
            context.insert(CachedChannel(
                streamID: "s\(index)", name: "Titel \(index)", groupTitle: title, kind: .vod, sourceID: id
            ))
        }
        try context.save()
        return id
    }

    /// Vor der PIN, bei überlappendem Import und fehlenden Aggregaten: eine leere Quelle, eine Quelle mit
    /// nur ausdrücklich gesperrten und eine mit nur als erwachsen erkannten Kategorien sind von außen
    /// nicht zu unterscheiden. Eine sichtbare flüchtige Kategorie bleibt dagegen ohne Schreibangebot.
    @Test func readinessBeforeThePINDoesNotRevealLockedCategoriesDuringAnOverlappingImport() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let empty = try legacySource(titles: [], in: container)
        let locked = try legacySource(titles: ["Privat"], in: container)
        let recognized = try legacySource(titles: ["Nur Erwachsene XXX"], in: container)
        let visible = try legacySource(titles: ["Kino"], in: container)
        let all = [empty, locked, recognized, visible]
        for id in all { ImportActivityRegistry.shared.begin(sourceID: id) }
        defer { for id in all { ImportActivityRegistry.shared.end(sourceID: id) } }

        let cache = ChannelCacheRepository.make(modelContainer: container)
        func overview(_ id: UUID) async throws -> ContentOverviewListing {
            let list = OverviewFixture.list(locked: [OverviewFixture.key(id, "Privat")])
            return try await cache.contentOverview(
                sourceID: id, kind: .vod, locks: ContentLockScope(snapshot: .enforced(list)), offset: 0, limit: 100
            )
        }
        let reference = try await overview(empty)
        #expect(reference == .empty)
        #expect(try await overview(locked) == reference)
        #expect(try await overview(recognized) == reference)

        let shown = try await overview(visible)
        #expect(shown.rows.map(\.key.groupTitle) == ["Kino"])
        #expect(shown.isProvisional)
    }

    /// Beide Einblenderichtungen (und Ausblenden) gegen den flüchtigen Stand: nichts ändert sich.
    @Test func noWriteDirectionChangesAnythingWhileTheCountIsProvisional() async throws {
        let container = try legacyContainer()
        let repo = HiddenGroupRepository.make(modelContainer: container)
        try await repo.hide(sourceID: source, kind: .vod, groupTitle: "Kino")
        try await repo.hide(sourceID: source, kind: .vod, groupTitle: "Alt")
        ImportActivityRegistry.shared.begin(sourceID: source)
        defer { ImportActivityRegistry.shared.end(sourceID: source) }
        let scopes: [ContentLockScope] = [
            .off,
            ContentLockScope(snapshot: .unlocked, marking: OverviewFixture.list()),
            ContentLockScope(snapshot: .enforced(OverviewFixture.list(locked: [key("Doku")])))
        ]
        for scope in scopes {
            #expect(try await repo.setAllHidden(false, sourceID: source, kind: .vod, locks: { scope }) == 0)
            #expect(try await repo.setAllHidden(true, sourceID: source, kind: .vod, locks: { scope }) == 0)
            for hide in [true, false] {
                #expect(try await repo.setHidden(hide, key: key("Kino"), locks: { scope }) == false)
                #expect(try await repo.setHidden(hide, key: key("Alt"), locks: { scope }) == false)
            }
        }
        #expect(try await hiddenTitles(repo) == ["Kino", "Alt"])
    }
}
