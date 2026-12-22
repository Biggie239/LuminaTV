import Foundation
import SwiftData
import Testing
import IPTVModels
@testable import IPTVSync

/// B-908 P6-1, Plan §30.d TM1: der eine Schlüsselbauer der Ausblendungsmarke.
@MainActor
struct TitleListHiddenMarkTests {
    private let source = UUID()
    private let foreign = UUID()

    private func makeContainer() throws -> ModelContainer {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let context = container.mainContext
        context.insert(HiddenGroup(sourceID: source, kind: .live, groupTitle: "Sport"))
        context.insert(HiddenGroup(sourceID: source, kind: .vod, groupTitle: "Sport"))
        context.insert(HiddenGroup(sourceID: source, kind: .series, groupTitle: nil))
        // Roh: ein leerer Titel bleibt ein leerer Titel und wird nicht zu `nil` gefaltet.
        context.insert(HiddenGroup(sourceID: source, kind: .vod, groupTitle: ""))
        context.insert(HiddenGroup(sourceID: foreign, kind: .vod, groupTitle: "Fremd"))
        context.insert(HiddenGroup(sourceID: nil, kind: .vod, groupTitle: "Waise"))
        try context.save()
        return container
    }

    private var expected: Set<HiddenGroupKey> {
        [
            HiddenGroupKey(sourceID: source, kind: .live, groupTitle: "Sport"),
            HiddenGroupKey(sourceID: source, kind: .vod, groupTitle: "Sport"),
            HiddenGroupKey(sourceID: source, kind: .series, groupTitle: nil),
            HiddenGroupKey(sourceID: source, kind: .vod, groupTitle: "")
        ]
    }

    /// TM1: alle Arten, roh, ohne Faltung. Rot, wenn der Bauer faltet: Dann fiele `""` mit `nil` zusammen und die
    /// Menge verlöre einen Schlüssel.
    @Test func tm1BauerNimmtAlleArtenRohOhneFaltung() throws {
        let container = try makeContainer()
        #expect(try TitleListHiddenMark.read(in: container.mainContext, sourceIDs: [source]) == expected)
        let rows = try container.mainContext.fetch(FetchDescriptor<HiddenGroup>())
        #expect(TitleListHiddenMark.mark(rows: rows, sourceIDs: [source]) == expected)
    }

    @Test func tm1DieQuellenfilterWirdInSwiftAngewandt() throws {
        let container = try makeContainer()
        #expect(try TitleListHiddenMark.read(in: container.mainContext, sourceIDs: []).isEmpty)
        let both = try TitleListHiddenMark.read(in: container.mainContext, sourceIDs: [source, foreign])
        #expect(both == expected.union([HiddenGroupKey(sourceID: foreign, kind: .vod, groupTitle: "Fremd")]))
    }

    /// TM1: `hiddenGroupKeys` des Suchers und `read` liefern für denselben Bestand dieselbe Menge.
    @Test func tm1DerSucherUndDerBauerLiefernDieselbeMenge() async throws {
        let container = try makeContainer()
        let searcher = CatalogSearcher.make(modelContainer: container)
        let fromSearcher = try await searcher.hiddenGroupKeys(visibleSourceIDs: [source])
        #expect(fromSearcher == (try TitleListHiddenMark.read(in: container.mainContext, sourceIDs: [source])))
        #expect(fromSearcher == expected)
    }

    @Test func tm1DerGespeicherteStandZaehltNichtDerUngespeicherte() throws {
        let container = try makeContainer()
        container.mainContext.insert(HiddenGroup(sourceID: source, kind: .live, groupTitle: "Neu"))
        // Nicht gespeichert: `includePendingChanges = false` liest nur den Speicher.
        #expect(try TitleListHiddenMark.read(in: container.mainContext, sourceIDs: [source]) == expected)
    }
}
