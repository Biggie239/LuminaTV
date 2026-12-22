import Testing
import Foundation
import SwiftData
import IPTVModels
@testable import IPTVSync

/// **Löschwege, Reset und Testnähte der Kennungsliste** (B-905 Stufe 2, Plan §21.4, §21.12).
///
/// Jeder Weg ist so gebaut, dass er nur besteht, wenn genau dieser Weg die Listenzeilen erfasst
/// (Muster `EPGChannelIconLifecycleTests`). Alle Wege haben **kein Altpool-Prädikat**: Der Altpool
/// hat nie eine Liste, und eine Liste einer anderen Quelle bleibt unberührt.
@Suite struct EPGChannelListLifecycleTests {
    private typealias Fixture = EPGIconFixture
    private typealias Write = EPGChannelListWriteTests

    private func insertList(
        source: UUID, generation: UUID, in container: ModelContainer, count: Int = 0
    ) throws {
        let context = ModelContext(container)
        context.insert(CachedEPGChannelList(
            sourceID: source, generation: generation, formatVersion: 1, entryCount: count, entries: Data()
        ))
        try context.save()
    }

    private func generations(_ container: ModelContainer, source: UUID) throws -> Set<UUID> {
        Set(try Write.listRows(container, source: source).map(\.generation))
    }

    private func importOne(_ fx: Fixture) async throws {
        try await fx.importFeeds([Write.feed([Write.programme("a.de", from: "100000", to: "110000")])])
    }

    // MARK: - removeAbandonedProgrammeGenerations (beide Zweige)

    /// Ohne Marker ist keine Generation sichtbar: Jede Listenzeile der Quelle ist Rest, die einer
    /// anderen Quelle bleibt.
    @Test func removeAbandonedWithoutAMarkerClearsEveryListRowOfTheSource() async throws {
        let fx = try Fixture()
        let other = UUID()
        try insertList(source: fx.sourceID, generation: UUID(), in: fx.container)
        try insertList(source: fx.sourceID, generation: UUID(), in: fx.container)
        try insertList(source: other, generation: UUID(), in: fx.container)

        try await fx.cache.removeAbandonedProgrammeGenerations(sourceID: fx.sourceID, activeGeneration: nil)

        #expect(try Write.listRows(fx.container, source: fx.sourceID).isEmpty)
        #expect(try Write.listRows(fx.container, source: other).count == 1)
    }

    /// Mit Marker bleibt nur die Liste der aktiven Generation.
    @Test func removeAbandonedWithAMarkerKeepsOnlyTheActiveGenerationsList() async throws {
        let fx = try Fixture()
        let active = UUID()
        let other = UUID()
        try insertList(source: fx.sourceID, generation: active, in: fx.container)
        try insertList(source: fx.sourceID, generation: UUID(), in: fx.container)
        try insertList(source: other, generation: UUID(), in: fx.container)

        try await fx.cache.removeAbandonedProgrammeGenerations(sourceID: fx.sourceID, activeGeneration: active)

        #expect(try generations(fx.container, source: fx.sourceID) == [active])
        #expect(try Write.listRows(fx.container, source: other).count == 1)
    }

    /// Über den echten Import: Waisen zu Beginn des nächsten Laufs weg, auch wenn der Lauf scheitert
    /// (der Nachlauf kann sie dann nicht stellvertretend geräumt haben).
    @Test func theNextImportClearsOrphanedListsAtItsStartEvenWhenItFails() async throws {
        let fx = try Fixture()
        try await importOne(fx)
        let active = try #require(try fx.activeGeneration())
        let orphan = UUID()
        try insertList(source: fx.sourceID, generation: orphan, in: fx.container)

        let broken = Write.feed([Write.programme("neu.de", from: "100000", to: "110000")]) + "<programme"
        await #expect(throws: (any Error).self) { try await fx.importFeeds([broken]) }

        #expect(try generations(fx.container, source: fx.sourceID) == [active])
    }

    // MARK: - deleteProgrammes(exceptGeneration) samt deleteOwnProgrammes

    @Test func theAfterRunClearsOtherGenerationsListsWithAndWithoutTheLegacyPool() async throws {
        for policy in [LegacyPoolPolicy.keep, .reclaimIfUnneeded] {
            let fx = try Fixture()
            let active = UUID()
            let other = UUID()
            try insertList(source: fx.sourceID, generation: active, in: fx.container)
            try insertList(source: fx.sourceID, generation: UUID(), in: fx.container)
            try insertList(source: other, generation: UUID(), in: fx.container)

            await fx.cache.reclaimSpaceAfterSwap(sourceID: fx.sourceID, activeGeneration: active, legacyPool: policy)

            #expect(try generations(fx.container, source: fx.sourceID) == [active], "\(policy)")
            #expect(try Write.listRows(fx.container, source: other).count == 1, "\(policy)")
        }
    }

    /// Über den echten Import: Die Liste der Vorgängerin fällt im Nachlauf, die neue bleibt.
    @Test func aSuccessfulSwapLeavesExactlyTheNewListThroughTheAfterRun() async throws {
        let fx = try Fixture()
        try await importOne(fx)
        let first = try #require(try fx.activeGeneration())
        try await importOne(fx)
        let second = try #require(try fx.activeGeneration())
        #expect(first != second)
        #expect(try generations(fx.container, source: fx.sourceID) == [second])
    }

    // MARK: - deleteProgrammes(onlyGeneration)

    /// Scheitert ein Umschwenk nach dem Speichern der Liste, räumt der Löschweg der Staging-Generation
    /// sie — nicht der Rest des Laufs.
    @Test func aFailedSwapClearsTheStagingGenerationsSavedList() async throws {
        let fx = try Fixture()
        try await importOne(fx)
        let active = try #require(try fx.activeGeneration())
        let source = fx.sourceID
        await #expect(throws: EPGIconTestError.self) {
            try await fx.cache.swapForTest(sourceID: source) { context, generation in
                context.insert(CachedEPGChannelList(
                    sourceID: source, generation: generation, formatVersion: 1, entryCount: 0, entries: Data()
                ))
                try context.save()
                // Gespeichert und sichtbar für einen zweiten Kontext, bevor der Fehler kommt.
                throw EPGIconTestError.injected
            }
        }
        #expect(try generations(fx.container, source: fx.sourceID) == [active])
    }

    // MARK: - deleteExistingProgrammes

    @Test func deleteExistingProgrammesClearsTheSourcesListsAndOnlyThose() async throws {
        let fx = try Fixture()
        let other = UUID()
        try insertList(source: fx.sourceID, generation: UUID(), in: fx.container)
        try insertList(source: other, generation: UUID(), in: fx.container)

        try await fx.cache.clearExistingProgrammesForTest(sourceID: fx.sourceID)

        #expect(try Write.listRows(fx.container, source: fx.sourceID).isEmpty)
        #expect(try Write.listRows(fx.container, source: other).count == 1)
    }

    // MARK: - removeAllLocked und holdsRows

    @Test func removingTheSourceClearsItsListsAndKeepsForeignOnes() async throws {
        let fx = try Fixture()
        let other = UUID()
        try await importOne(fx)
        try insertList(source: fx.sourceID, generation: UUID(), in: fx.container)
        try insertList(source: other, generation: UUID(), in: fx.container)

        try await fx.cache.removeAll(sourceID: fx.sourceID)

        #expect(try Write.listRows(fx.container, source: fx.sourceID).isEmpty)
        #expect(try Write.listRows(fx.container, source: other).count == 1)
    }

    /// `holdsRows` zählt die Listentabelle mit: Hält die Quelle NUR eine Listenzeile, meldet die
    /// Löschung „es waren Zeilen da"; ohne jede Zeile `false`.
    @Test func holdsRowsCountsTheListTable() async throws {
        let source = UUID()
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let cache = ChannelCacheRepository.make(modelContainer: container)
        #expect(try await cache.removeAll(sourceID: source) == false)

        try insertList(source: source, generation: UUID(), in: container)
        let context = ModelContext(container)
        #expect(try context.fetchCount(FetchDescriptor<CachedProgramme>()) == 0)
        #expect(try context.fetchCount(FetchDescriptor<CachedSourceMeta>()) == 0)

        #expect(try await cache.removeAll(sourceID: source) == true)
        #expect(try Write.listRows(container, source: source).isEmpty)
    }

    // MARK: - App-Reset

    @Test func theAppResetDeletesARealList() async throws {
        let fx = try Fixture()
        try await importOne(fx)
        #expect(try Write.listRows(fx.container, source: fx.sourceID).count == 1)

        let all = ModelContext(fx.container)
        try AppResetLocalCoverage.deleteAll(in: all)
        try all.save()
        #expect(try ModelContext(fx.container).fetchCount(FetchDescriptor<CachedEPGChannelList>()) == 0)

        try await importOne(fx)
        #expect(try ModelContext(fx.container).fetchCount(FetchDescriptor<CachedEPGChannelList>()) == 1)
        let catalog = ModelContext(fx.container)
        try AppResetLocalCoverage.deleteCatalog(in: catalog)
        try catalog.save()
        #expect(try ModelContext(fx.container).fetchCount(FetchDescriptor<CachedEPGChannelList>()) == 0)

        let id = ObjectIdentifier(CachedEPGChannelList.self)
        #expect(AppResetLocalCoverage.catalogTypes.contains(id))
        #expect(!AppResetLocalCoverage.downloadTypes.contains(id))
        #expect(ResetWriteCoverage.classifiedTypes.contains(id))
    }

    // MARK: - Testnähte (§21.12)

    /// „Gültige leere Liste, danach spätes Einfügen": Die Naht fügt an der Einfügefunktion des Imports
    /// vorbei ein; sie entwertet die Marke der Generation atomar. Eine andere Generation bleibt
    /// unberührt.
    @Test func theDirectInsertSeamInvalidatesTheMarkOfItsGeneration() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let source = UUID()
        try seedSource(sourceID: source, in: container)
        let marked = UUID()
        let unrelated = UUID()
        let context = ModelContext(container)
        let meta = CachedSourceMeta(sourceID: source, lastRefreshedAt: .now, activeProgrammeGeneration: marked)
        meta.programmeChannelListGeneration = marked
        context.insert(meta)
        try context.save()
        try insertList(source: source, generation: marked, in: container)
        let store = ProgrammeStore(modelContainer: container)
        let start = Date(timeIntervalSince1970: 4_000_000_000)

        try await store.insertForTest(CachedProgramme(
            channelTvgID: "x.de", title: "Anderer Bestand", start: start, stop: start.addingTimeInterval(60),
            sourceID: source, generation: unrelated
        ))
        #expect(try ModelContext(container).fetch(FetchDescriptor<CachedSourceMeta>()).first?.programmeChannelListGeneration == marked)

        try await store.insertForTest(CachedProgramme(
            channelTvgID: "spaet.de", title: "Spät", start: start, stop: start.addingTimeInterval(60),
            sourceID: source, generation: marked
        ))
        #expect(try ModelContext(container).fetch(FetchDescriptor<CachedSourceMeta>()).first?.programmeChannelListGeneration == nil)
        // Eine Sendung ohne Quelle oder Generation (Altpool) fasst keine Marke an.
        try await store.insertForTest(CachedProgramme(
            channelTvgID: "alt.de", title: "Alt", start: start, stop: start.addingTimeInterval(60)
        ))
    }

    /// Ein freier Umschwenk (Testnaht mit eigenem Schreibblock) hat keine vom Sammler erzeugte
    /// Liste und hinterlässt deshalb die Marke `nil`; auch eine zuvor gültige Marke wird nicht
    /// stehen gelassen: Phase ③ fragt den Store und findet keine Listenzeile der Staging-Generation.
    @Test func aFreeSwapWithoutACollectedListLeavesTheMarkNil() async throws {
        let fx = try Fixture()
        let source = fx.sourceID
        try await fx.cache.withProgrammeSwapForTest(sourceID: source) { _ in }
        let generation = try #require(try fx.activeGeneration())
        #expect(try Write.listRows(fx.container, source: source).isEmpty)
        let meta = try ModelContext(fx.container).fetch(FetchDescriptor<CachedSourceMeta>())
        #expect(meta.allSatisfy { $0.programmeChannelListGeneration != generation })
        #expect(meta.allSatisfy { $0.programmeChannelListGeneration == nil })
    }

    // MARK: - Fehlerfälle der Testnähte

    /// Der freie Umschwenk erreicht die Listenfreigabe strukturell nie: Auch wenn der Block selbst eine
    /// Sendung und genau eine (leere) Listenzeile für seine Staging-Generation anlegt, bleibt die Marke
    /// `nil` — eine vorher gültige Marke wird geleert.
    @Test func aFreeSwapNeverReleasesAListEvenIfItsBlockWritesOne() async throws {
        let fx = try Fixture()
        try await importOne(fx)
        #expect(try ChannelListStoreEdits.mark(of: fx.sourceID, in: fx.container) != nil)
        let (source, container) = (fx.sourceID, fx.container)
        let start = Date(timeIntervalSince1970: 4_000_000_000)

        try await fx.cache.withProgrammeSwapForTest(sourceID: source) { generation in
            let context = ModelContext(container)
            context.insert(CachedProgramme(
                channelTvgID: "frei.de", title: "Frei", start: start, stop: start.addingTimeInterval(60),
                sourceID: source, generation: generation
            ))
            context.insert(CachedEPGChannelList(
                sourceID: source, generation: generation, formatVersion: 1, entryCount: 0, entries: Data()
            ))
            try context.save()
        }

        let generation = try #require(try fx.activeGeneration())
        #expect(try generations(fx.container, source: source) == [generation], "genau eine Listenzeile der Staging-Generation")
        #expect(try ChannelListStoreEdits.mark(of: source, in: fx.container) == nil)
        #expect(try !ChannelListStoreEdits.hasValidList(source, in: fx.container))
    }

    /// Dasselbe für den Logo-Testhelfer `swapForTest`: Ein **erfolgreicher** Block,
    /// der im Schreibkontext eine Sendung und genau eine leere Listenzeile seiner Staging-Generation
    /// anlegt, hinterlässt die Marke `nil`.
    @Test func theIconSwapHelperNeverReleasesAListEvenIfItsBlockWritesOne() async throws {
        let fx = try Fixture()
        try await importOne(fx)
        #expect(try ChannelListStoreEdits.mark(of: fx.sourceID, in: fx.container) != nil)
        let source = fx.sourceID
        let start = Date(timeIntervalSince1970: 4_000_000_000)

        try await fx.cache.swapForTest(sourceID: source) { context, generation in
            context.insert(CachedProgramme(
                channelTvgID: "frei.de", title: "Frei", start: start, stop: start.addingTimeInterval(60),
                sourceID: source, generation: generation
            ))
            context.insert(CachedEPGChannelList(
                sourceID: source, generation: generation, formatVersion: 1, entryCount: 0, entries: Data()
            ))
        }

        let generation = try #require(try fx.activeGeneration())
        #expect(try generations(fx.container, source: source) == [generation], "genau eine Listenzeile der Staging-Generation")
        #expect(try ChannelListStoreEdits.mark(of: source, in: fx.container) == nil)
        #expect(try !ChannelListStoreEdits.hasValidList(source, in: fx.container))
    }

    struct InjectedMetaFetchFailure: Error {}

    /// `insertForTest` lädt die Meta-Zeilen vor der ersten Mutation: Scheitert der Abruf, liegt nichts im
    /// Kontext. Ein späterer erfolgreicher Vorgang im selben Kontext schreibt die Sendung deshalb nicht
    /// neben der weiterhin gültigen Marke fest (Prüfung aus einem zweiten Kontext).
    @Test func aFailedMetaFetchInTheDirectInsertLeavesNothingBehind() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let source = UUID()
        try seedSource(sourceID: source, in: container)
        let marked = UUID()
        let context = ModelContext(container)
        let meta = CachedSourceMeta(sourceID: source, lastRefreshedAt: .now, activeProgrammeGeneration: marked)
        meta.programmeChannelListGeneration = marked
        context.insert(meta)
        try context.save()
        try insertList(source: source, generation: marked, in: container)
        let store = ProgrammeStore(modelContainer: container)
        let start = Date(timeIntervalSince1970: 4_000_000_000)

        await #expect(throws: InjectedMetaFetchFailure.self) {
            let failing: @Sendable () throws -> Void = { throw InjectedMetaFetchFailure() }
            try await ProgrammeStore.$insertForTestMetaFetchHook.withValue(failing) {
                try await store.insertForTest(CachedProgramme(
                    channelTvgID: "spaet.de", title: "Spät", start: start, stop: start.addingTimeInterval(60),
                    sourceID: source, generation: marked
                ))
            }
        }
        #expect(await !store.hasUnsavedChangesForTest(), "nichts liegt im Kontext")
        // Ein anderer, erfolgreicher Vorgang im selben Kontext (Altpool-Zeile, ohne Meta-Abruf).
        try await store.insertForTest(CachedProgramme(
            channelTvgID: "alt.de", title: "Alt", start: start, stop: start.addingTimeInterval(60)
        ))

        let check = ModelContext(container)
        let late = try check.fetch(FetchDescriptor<CachedProgramme>(predicate: #Predicate { $0.channelTvgID == "spaet.de" }))
        let markValid = try check.fetch(FetchDescriptor<CachedSourceMeta>()).first?.programmeChannelListGeneration == marked
        #expect(!(late.isEmpty == false && markValid), "keine Sendung neben gültiger Marke")
        #expect(late.isEmpty && markValid, "der gescheiterte Aufruf hat nichts verändert")
    }
}
