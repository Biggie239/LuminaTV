import Testing
import Foundation
import Synchronization
import SwiftData
import IPTVModels
@testable import IPTVSync

/// B-908 A1 (Plan §20.11): Quellenlöschung und Reset löschen auf Store-Ebene, jeder Schritt wirkt
/// sofort. Ein Leser auf einem zweiten Kontext darf dazwischen nie eine Zeile **frei** sehen, deren
/// Kategorie nur über die Gruppenzeilen (Anbieterkennzeichen) gesperrt ist.
///
/// **Die Schutzbedingung je Zwischenzustand:** (1) keine sichtbare, vom Filter erlaubte Zeile einer
/// nur per Kennzeichen erkannten Kategorie (Kanalzeile wie Serien-Verzeichniszeile), und (2) das
/// reine Gruppentor (`filter.allows(groupTitle:)`) darf die Kategorie nur dann freigeben, wenn keine
/// Zeile der Quelle mehr sichtbar ist.
@Suite struct RemovalOrderLockTests {
    private static let group = "Serien Spezial"   // bewusst kein Erwachsenen-Name: nur das Kennzeichen erkennt sie

    private struct Store {
        let container: ModelContainer
        let directory: URL
        func remove() { try? FileManager.default.removeItem(at: directory) }
    }

    private func makeFileStore() throws -> Store {
        let directory = URL.temporaryDirectory.appending(path: "removal-order-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let container = try ModelContainer(
            for: ModelContainerFactory.fullSchema,
            configurations: ModelContainerFactory.makeSyncedConfiguration(
                syncEnabled: false, url: directory.appending(path: "synced.store")
            ),
            ModelContainerFactory.makeLocalConfiguration(url: directory.appending(path: "local.store"))
        )
        return Store(container: container, directory: directory)
    }

    /// `generation == nil` ist der ungestempelte Altbestand (kein Marker).
    private func seed(_ store: Store, source: UUID, generation: UUID?) throws {
        try seedSource(sourceID: source, in: store.container)
        let context = ModelContext(store.container)
        let meta = CachedSourceMeta(sourceID: source, lastRefreshedAt: Date())
        if let generation { for kind in ChannelKind.allCases { meta.setActiveChannelGeneration(generation, for: kind) } }
        meta.seriesDirectoryTitleKeyVersion = TitleIdentity.ruleVersion
        context.insert(meta)
        context.insert(CachedChannel(
            streamID: "s1", name: "Serie S01E01", groupTitle: Self.group, kind: .series, sourceID: source,
            generation: generation
        ))
        context.insert(CachedSeries(
            sourceID: source, groupTitle: Self.group, seriesKey: "k", displayTitle: "Serie",
            generation: generation, titleKey: "n:serie|2020"
        ))
        // Nur das Anbieterkennzeichen erkennt die Kategorie (Mehrheit).
        context.insert(CachedChannelGroup(
            sourceID: source, kind: .series, groupTitle: Self.group, channelCount: 5,
            generation: generation, adultChannelCount: 5
        ))
        try context.save()
    }

    private struct Observation: Equatable {
        /// Sichtbare Zeilen, die der Filter freigibt (sollte immer 0 sein).
        var freeRows: Int
        /// Sichtbare Zeilen überhaupt.
        var visibleRows: Int
        /// Das reine Gruppentor gibt die Kategorie frei.
        var groupGateOpen: Bool
        var exposed: Bool { freeRows > 0 || (groupGateOpen && visibleRows > 0) }
    }

    private static let locks: ContentLockSnapshot = .enforced(
        ContentLockList(locksRecognizedAdult: true, lockedGroups: [])!
    )

    private static func observe(_ container: ModelContainer, source: UUID) throws -> Observation {
        let context = ModelContext(container)
        let read = LockedRead(sourceID: source, kind: .series, locks: Self.locks)
        let (channelRows, free, gateOpen) = try read.run(in: context) { generation, filter in
            let scope = ChannelFetch.Scope(sourceID: source, kind: .series, activeGeneration: generation)
            let rows = try context.fetch(ChannelFetch.allByStreamID(streamID: "s1", scope: scope))
            return (rows.count, rows.filter { filter.allows(groupTitle: $0.groupTitle) }.count,
                    filter.allows(groupTitle: Self.group))
        }
        let scope = TitleVersionLookup.Scope(sourceID: source, kind: .series, titleKey: "n:serie|2020")
        let directoryAll = try TitleVersionLookup.seriesDirectoryVersions(
            in: context, scope: scope, hiddenKeys: [], locks: .off
        ).count
        let directoryFree = try TitleVersionLookup.seriesDirectoryVersions(
            in: context, scope: scope, hiddenKeys: [], locks: Self.locks
        ).count
        return Observation(
            freeRows: free + directoryFree, visibleRows: channelRows + directoryAll, groupGateOpen: gateOpen
        )
    }

    /// Kontrolle: Der Test erkennt die Gefahr. Mit intakten Markern und gelöschten Gruppenzeilen
    /// (die alte Reihenfolge) steht die nur per Kennzeichen gesperrte Serie frei da.
    @Test func kontrolleGruppenZuerstGeloeschtLaesstDieSerieFrei() throws {
        let store = try makeFileStore()
        defer { store.remove() }
        let source = UUID()
        try seed(store, source: source, generation: UUID())
        #expect(try Self.observe(store.container, source: source).exposed == false, "vorher gesperrt")
        try ModelContext(store.container).delete(model: CachedChannelGroup.self)
        #expect(try Self.observe(store.container, source: source).exposed, "alte Reihenfolge: Lücke")
    }

    @Test(arguments: [true, false])
    func quellenLoeschungLaesstZwischenDenSchrittenNichtsFreiFuerGestempeltUndAltbestand(stamped: Bool) async throws {
        let store = try makeFileStore()
        defer { store.remove() }
        let source = UUID()
        try seed(store, source: source, generation: stamped ? UUID() : nil)
        #expect(try Self.observe(store.container, source: source).exposed == false)
        let container = store.container
        let seen = Mutex<[Observation]>([])
        let repo = ChannelCacheRepository.make(modelContainer: container)
        await repo.setRemovalObserverForTest { _ in
            let observation = try? RemovalOrderLockTests.observe(container, source: source)
            seen.withLock { if let observation { $0.append(observation) } }
        }
        try await repo.removeAll(sourceID: source)

        let observations = seen.withLock { $0 }
        #expect(observations.count == 3, "nach Marker, Zeilen und Gruppen")
        #expect(observations.allSatisfy { !$0.exposed }, "nie eine freie Zeile zwischen den Schritten")
        let after = try Self.observe(container, source: source)
        #expect(after.visibleRows == 0)
        #expect(try ModelContext(container).fetchCount(FetchDescriptor<CachedSourceMeta>()) == 0)
    }

    /// Die Meta-Zeile ist der Quellen-Index der Waisen-Räumung und bleibt bis zum Schluss stehen:
    /// Bricht die Löschung nach dem Markerschritt ab, ist die Quelle weiter auffindbar.
    @Test func markerSchrittLaesstDieMetaZeileFuerDieWaisenRaeumungStehen() throws {
        let store = try makeFileStore()
        defer { store.remove() }
        let source = UUID()
        let generation = UUID()
        try seed(store, source: source, generation: generation)
        let context = ModelContext(store.container)
        let metas = try context.fetch(FetchDescriptor<CachedSourceMeta>())
        for meta in metas { for kind in ChannelKind.allCases { meta.setActiveChannelGeneration(nil, for: kind) } }
        try context.save()
        #expect(try ModelContext(store.container).fetchCount(FetchDescriptor<CachedSourceMeta>()) == 1)
        #expect(try Self.observe(store.container, source: source).visibleRows == 0)
    }

    @Test func resetLoeschtMarkerUndZeilenVorDenGruppen() throws {
        let types = AppResetLocalCoverage.catalogOperations().map(\.typeID)
        let meta = try #require(types.firstIndex(of: ObjectIdentifier(CachedSourceMeta.self)))
        let channel = try #require(types.firstIndex(of: ObjectIdentifier(CachedChannel.self)))
        let series = try #require(types.firstIndex(of: ObjectIdentifier(CachedSeries.self)))
        let groups = try #require(types.firstIndex(of: ObjectIdentifier(CachedChannelGroup.self)))
        #expect(meta < channel && meta < series)
        #expect(channel < groups && series < groups)
    }

    @Test(arguments: [true, false])
    func resetLaesstZwischenDenOperationenNichtsFreiFuerGestempeltUndAltbestand(stamped: Bool) throws {
        let store = try makeFileStore()
        defer { store.remove() }
        let source = UUID()
        try seed(store, source: source, generation: stamped ? UUID() : nil)
        let context = ModelContext(store.container)
        for operation in AppResetLocalCoverage.catalogOperations() {
            try operation.delete(context, 0, 0) {}
            #expect(try !Self.observe(store.container, source: source).exposed)
        }
        #expect(try Self.observe(store.container, source: source).visibleRows == 0)
    }
}
