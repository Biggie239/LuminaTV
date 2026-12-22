import Foundation
import SwiftData
import Testing
import IPTVModels
@testable import IPTVSync

@Suite struct SyncedPagedDeletionTests {
    @Test func deleteAllRemovesEveryPageAndLeavesTheStoreUsable() throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let context = ModelContext(container)
        let sourceID = UUID()
        for index in 0..<5 {
            context.insert(HiddenGroup(
                sourceID: sourceID, kind: .live, groupTitle: "Gruppe \(index)"
            ))
        }
        try context.save()

        try SyncedPagedDeletion.deleteAll(
            HiddenGroup.self, in: context, pageSize: 2, save: { try context.save() }
        )

        #expect(try context.fetchCount(FetchDescriptor<HiddenGroup>()) == 0)

        context.insert(HiddenGroup(sourceID: sourceID, kind: .live, groupTitle: "Danach"))
        try context.save()
        #expect(try context.fetchCount(FetchDescriptor<HiddenGroup>()) == 1)
    }

    @Test func aSaveThatNeverPersistsIsReportedInsteadOfSpinning() throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let context = ModelContext(container)
        let sourceID = UUID()
        for index in 0..<3 {
            context.insert(FavoriteChannel(channelStreamID: "ch-\(index)", sourceID: sourceID))
        }
        try context.save()

        #expect(throws: SyncedPagedDeletionError.keinFortschritt(verbleibend: 2)) {
            try SyncedPagedDeletion.deleteAll(
                FavoriteChannel.self, in: context, pageSize: 2, save: {}
            )
        }
        // Der alte Kontext hält die ungespeicherten Löschungen. Persistiert — und das ist die
        // Zusage — ist nichts: ein frischer Kontext sieht alle drei Zeilen noch.
        var persisted = FetchDescriptor<FavoriteChannel>()
        persisted.includePendingChanges = false
        #expect(try ModelContext(container).fetchCount(persisted) == 3)
    }

    @Test func predicateVariantOnlyDeletesMatchingRows() throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let context = ModelContext(container)
        let keep = UUID()
        let drop = UUID()
        context.insert(WatchProgress(streamID: "keep", sourceID: keep))
        context.insert(WatchProgress(streamID: "drop", sourceID: drop))
        try context.save()

        try SyncedPagedDeletion.delete(
            WatchProgress.self,
            in: context,
            matching: #Predicate { $0.sourceID == drop },
            pageSize: 8,
            save: { try context.save() }
        )

        let remaining = try context.fetch(FetchDescriptor<WatchProgress>())
        #expect(remaining.map(\.streamID) == ["keep"])
    }

    /// CloudKit kann gelöschte Zeilen mit neuen Kennungen nachliefern. Jede Seite
    /// macht dann Fortschritt, der Bestand wird aber nie leer — ohne Obergrenze
    /// hielte die Schleife den Reset-Riegel für immer.
    @Test func aReplenishingStoreHitsThePageBudgetInsteadOfSpinning() throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let context = ModelContext(container)
        let sourceID = UUID()
        context.insert(FavoriteChannel(channelStreamID: "seed", sourceID: sourceID))
        try context.save()

        var replacements = 0
        #expect(throws: SyncedPagedDeletionError.seitenlimit(verbleibend: 1)) {
            try SyncedPagedDeletion.deleteAll(
                FavoriteChannel.self,
                in: context,
                pageSize: 1,
                maxPages: 3,
                save: {
                    try context.save()
                    context.insert(
                        FavoriteChannel(
                            channelStreamID: "nach-\(replacements)",
                            sourceID: sourceID
                        )
                    )
                    try context.save()
                    replacements += 1
                }
            )
        }
        #expect(replacements == 3)
    }
}
