import Foundation
import SwiftData
import Testing
import IPTVModels
@testable import IPTVSync

/// TDD-Tests für `CatalogSearcher` (Suche-Tab, Design-Doc 2026-07-08): Titel/Gruppe-Treffer,
/// Gruppierung nach Art, Sichtbarkeits-Filter VOR dem Deckel (PR-#28-Lektion), Min-Länge-Regel.
@MainActor
struct CatalogSearcherTests {
    private func makeContainer() throws -> ModelContainer {
        try ModelContainerFactory.makeInMemoryContainer()
    }

    @MainActor
    /// `seriesKey` entscheidet seit B-585, ob eine M3U-`.series`-Zeile vom Verzeichnis vertreten
    /// wird — Default `nil` hält die Bestands-Tests unverändert.
    private func insertChannel(
        _ container: ModelContainer, name: String, kind: ChannelKind,
        sourceID: UUID, group: String? = nil, seriesKey: String? = nil
    ) throws {
        let context = container.mainContext
        context.insert(CachedChannel(
            streamID: UUID().uuidString, name: name, groupTitle: group,
            kind: kind, sourceID: sourceID, seriesKey: seriesKey
        ))
        try context.save()
    }

    @Test func findetTrefferImTitel() async throws {
        let container = try makeContainer()
        let sourceID = UUID()
        try insertChannel(container, name: "Tagesschau 24", kind: .live, sourceID: sourceID)

        let searcher = CatalogSearcher.make(modelContainer: container)
        let results = try await searcher.search(query: "tagesschau", visibleSourceIDs: [sourceID])

        #expect(results.live.count == 1)
        #expect(results.live.first?.name == "Tagesschau 24")
    }

    @Test func findetTrefferInDerGruppe() async throws {
        let container = try makeContainer()
        let sourceID = UUID()
        try insertChannel(container, name: "Der Pate", kind: .vod, sourceID: sourceID, group: "Sky Cinema")

        let searcher = CatalogSearcher.make(modelContainer: container)
        let results = try await searcher.search(query: "sky", visibleSourceIDs: [sourceID])

        #expect(results.movies.count == 1)
        #expect(results.movies.first?.name == "Der Pate")
    }

    @Test func gruppiertNachArt() async throws {
        let container = try makeContainer()
        let sourceID = UUID()
        try insertChannel(container, name: "Zebra", kind: .live, sourceID: sourceID)
        try insertChannel(container, name: "Zebra", kind: .vod, sourceID: sourceID)
        try insertChannel(container, name: "Zebra", kind: .series, sourceID: sourceID)

        let searcher = CatalogSearcher.make(modelContainer: container)
        let results = try await searcher.search(query: "zebra", visibleSourceIDs: [sourceID])

        #expect(results.live.count == 1)
        #expect(results.movies.count == 1)
        #expect(results.series.count == 1)
    }

    @Test func unsichtbareQuellenErscheinenNicht() async throws {
        let container = try makeContainer()
        let foreignSourceID = UUID()
        try insertChannel(container, name: "Fremdkanal", kind: .live, sourceID: foreignSourceID)

        let searcher = CatalogSearcher.make(modelContainer: container)
        let results = try await searcher.search(query: "fremdkanal", visibleSourceIDs: [UUID()])

        #expect(results.isEmpty)
    }

    @Test func deckelGreiftNachSichtbarkeitsFilter() async throws {
        let container = try makeContainer()
        let hiddenSourceID = UUID()
        let visibleSourceID = UUID()
        for index in 0..<40 {
            try insertChannel(container, name: "Treffer \(index)", kind: .live, sourceID: hiddenSourceID)
        }
        try insertChannel(container, name: "Treffer sichtbar", kind: .live, sourceID: visibleSourceID)

        let searcher = CatalogSearcher.make(modelContainer: container)
        let results = try await searcher.search(query: "treffer", visibleSourceIDs: [visibleSourceID], limitPerKind: 5)

        #expect(results.live.map(\.name) == ["Treffer sichtbar"])
    }

    @Test func kurzeQueryLiefertLeer() async throws {
        let container = try makeContainer()
        let sourceID = UUID()
        try insertChannel(container, name: "Ard", kind: .live, sourceID: sourceID)

        let searcher = CatalogSearcher.make(modelContainer: container)
        let resultsSingleChar = try await searcher.search(query: "a", visibleSourceIDs: [sourceID])
        let resultsPadded = try await searcher.search(query: " a ", visibleSourceIDs: [sourceID])

        #expect(resultsSingleChar.isEmpty)
        #expect(resultsPadded.isEmpty)
    }

    @Test func sortiertAlphabetisch() async throws {
        let container = try makeContainer()
        let sourceID = UUID()
        try insertChannel(container, name: "Zebra Sender", kind: .live, sourceID: sourceID)
        try insertChannel(container, name: "Alpha Sender", kind: .live, sourceID: sourceID)

        let searcher = CatalogSearcher.make(modelContainer: container)
        let results = try await searcher.search(query: "sender", visibleSourceIDs: [sourceID])

        #expect(results.live.map(\.name) == ["Alpha Sender", "Zebra Sender"])
    }
}
