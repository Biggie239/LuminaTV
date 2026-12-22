import Testing
import Foundation
import SwiftData
import IPTVModels
@testable import IPTVSync

/// B-822 PR 4: Die Anbieter-Beschreibungen folgen der Quellenlöschung.
@Suite struct ProviderDetailCleanupTests {
    /// Startet MIT Zeilen beider Quellen und prüft danach — ein Test mit leerer Tabelle wäre
    /// auch grün, wenn niemand räumt.
    @Test func removeAllClearsProviderDetailsForSourceOnly() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repo = ChannelCacheRepository.make(modelContainer: container)
        let sourceA = UUID()
        let sourceB = UUID()
        try seedSource(sourceID: sourceA, kind: .xtream, in: container)
        try seedSource(sourceID: sourceB, kind: .xtream, in: container)

        let context = ModelContext(container)
        context.insert(CachedProviderDetail(sourceID: sourceA, streamID: "1", plot: "A1"))
        context.insert(CachedProviderDetail(sourceID: sourceA, streamID: "2", plot: "A2"))
        context.insert(CachedProviderDetail(sourceID: sourceB, streamID: "1", plot: "B1"))
        try context.save()

        try await repo.removeAll(sourceID: sourceA)

        let after = ModelContext(container)
        #expect(try after.fetchCount(FetchDescriptor<CachedProviderDetail>(
            predicate: #Predicate { $0.sourceID == sourceA }
        )) == 0)
        #expect(try after.fetchCount(FetchDescriptor<CachedProviderDetail>(
            predicate: #Predicate { $0.sourceID == sourceB }
        )) == 1)
    }

    private func detail(_ plot: String) -> ProviderDetailDTO {
        ProviderDetailDTO(
            title: nil, posterURL: nil, plot: plot, rating: nil, genre: nil, year: nil,
            durationSeconds: nil, providerTMDBID: nil
        )
    }

    /// B-889: `storeProviderDetail` schreibt Querbild und Prüfmarke; ein zweiter Schreibgang ohne Bild
    /// löscht die Adresse, lässt die Marke aber stehen.
    @Test func storeProviderDetailWritesTheBackdropAndMarksItChecked() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repo = ChannelCacheRepository.make(modelContainer: container)
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, kind: .xtream, in: container)
        let url = "https://image.tmdb.org/t/p/w1280/a.jpg"

        try await repo.storeProviderDetail(
            ProviderDetailDTO(
                title: nil, posterURL: nil, plot: "x", rating: nil, genre: nil, year: nil,
                durationSeconds: nil, providerTMDBID: nil, backdropURL: url
            ),
            sourceID: sourceID, streamID: "1"
        )
        let first = try #require(try ModelContext(container).fetch(FetchDescriptor<CachedProviderDetail>()).first)
        #expect(first.backdropURL == url)
        #expect(first.backdropChecked)

        try await repo.storeProviderDetail(detail("y"), sourceID: sourceID, streamID: "1")
        let rows = try ModelContext(container).fetch(FetchDescriptor<CachedProviderDetail>())
        #expect(rows.count == 1)
        #expect(rows.first?.backdropURL == nil)
        #expect(rows.first?.backdropChecked == true)
    }

    private func count(_ container: ModelContainer, _ sourceID: UUID) throws -> Int {
        try ModelContext(container).fetchCount(FetchDescriptor<CachedProviderDetail>(
            predicate: #Predicate { $0.sourceID == sourceID }
        ))
    }

    /// Reihenfolge 1: Geschrieben VOR der Löschung — die Löschung nimmt die Zeile mit; eine andere
    /// Quelle bleibt erhalten.
    @Test func writeBeforeRemovalIsRemovedAndOtherSourceSurvives() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repo = ChannelCacheRepository.make(modelContainer: container)
        let gone = UUID()
        let kept = UUID()
        try seedSource(sourceID: gone, kind: .xtream, in: container)
        try seedSource(sourceID: kept, kind: .xtream, in: container)

        try await repo.storeProviderDetail(detail("x"), sourceID: gone, streamID: "1")
        try await repo.storeProviderDetail(detail("y"), sourceID: kept, streamID: "1")
        #expect(try count(container, gone) == 1)

        try await repo.removeAll(sourceID: gone)

        #expect(try count(container, gone) == 0)
        #expect(try count(container, kept) == 1)
    }

    /// Reihenfolge 2: Geschrieben NACH der Löschung — wird abgewiesen, nichts entsteht.
    @Test func writeAfterSourceRemovalIsRejected() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repo = ChannelCacheRepository.make(modelContainer: container)
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, kind: .xtream, in: container)
        let context = ModelContext(container)
        try context.delete(model: Source.self, where: #Predicate { $0.id == sourceID })
        try context.save()
        try await repo.removeAll(sourceID: sourceID)

        await #expect(performing: {
            try await repo.storeProviderDetail(detail("spät"), sourceID: sourceID, streamID: "1")
        }, throws: { error in
            if case ImportError.sourceRemoved = error { return true }
            return false
        })
        #expect(try count(container, sourceID) == 0)
    }

    /// Der Schreibweg wartet am Quellen-Tor, statt der Löschsequenz dazwischenzufahren.
    @Test func writeWaitsForTheSourceGate() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repo = ChannelCacheRepository.make(modelContainer: container)
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, kind: .xtream, in: container)

        let mayFinish = TestSignal()
        let entered = TestSignal()
        let holder = Task {
            try await SourceWriteGate.withExclusiveAccess(sourceID: sourceID) {
                await entered.open()
                await mayFinish.wait()
            }
        }
        await entered.wait()
        let writing = Task { try await repo.storeProviderDetail(detail("w"), sourceID: sourceID, streamID: "1") }
        await waitUntil("der Schreibweg stellt sich in die Schlange") {
            await SourceWriteGate.shared.state(sourceID: sourceID).waiting == 1
        }
        #expect(try count(container, sourceID) == 0)

        await mayFinish.open()
        try await holder.value
        try await writing.value
        #expect(try count(container, sourceID) == 1)
    }
}
