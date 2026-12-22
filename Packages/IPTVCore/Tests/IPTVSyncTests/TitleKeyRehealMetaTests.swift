import Testing
import Foundation
import SwiftData
import IPTVModels
@testable import IPTVSync

/// B-908 P2: Der Stempel des Bestandslaufs gilt nur für die Generation, deren
/// Zeilen der Lauf gerechnet hat — auch bei doppelten Meta-Zeilen, deren Konsolidierung Marker
/// verschiebt.
@Suite struct TitleKeyRehealMetaTests {
    /// Zwei Meta-Zeilen: die jüngste ohne Marker, die ältere mit Marker für die Generation G.
    /// Bestand: generationslose Zeilen (andere Namen) und Zeilen der Generation G. Der Lauf muss für
    /// G rechnen — der Stempel gilt genau dafür, und ein zweiter Lauf darf nichts mehr ändern.
    @Test func doppelteMetaZeilenRechnenFuerDieKonsolidierteGeneration() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let sourceID = UUID()
        let generation = UUID()
        try seedSource(sourceID: sourceID, kind: .xtream, in: container)
        let context = ModelContext(container)
        let older = CachedSourceMeta(sourceID: sourceID, lastRefreshedAt: Date(timeIntervalSince1970: 1000))
        for kind in ChannelKind.allCases { older.setActiveChannelGeneration(generation, for: kind) }
        context.insert(older)
        context.insert(CachedSourceMeta(sourceID: sourceID, lastRefreshedAt: Date()))
        context.insert(CachedSeriesDerivation(sourceID: sourceID, version: SeriesGrouping.derivationVersion))
        let visible = [("1", "Matrix (1999)", 603), ("2", "The Matrix (1999)", 603), ("3", "Pig (2021)", 0)]
        for (offset, entry) in visible.enumerated() {
            context.insert(CachedChannel(
                streamID: entry.0, name: entry.1, groupTitle: "G", kind: .vod, sourceID: sourceID,
                providerTMDBID: entry.2 == 0 ? nil : entry.2, importOrder: offset, generation: generation
            ))
        }
        // Generationsloser Altbestand mit anderen Namen: gehört nicht zur sichtbaren Generation.
        for (offset, name) in ["Foo (2001)", "Foo (2001)", "Bar (2002)"].enumerated() {
            context.insert(CachedChannel(
                streamID: "alt\(offset)", name: name, groupTitle: "G", kind: .vod, sourceID: sourceID,
                importOrder: offset, generation: nil
            ))
        }
        try context.save()
        let repo = ChannelCacheRepository.make(modelContainer: container)

        try await repo.rehealTitleKeysIfNeeded(sourceID: sourceID)

        func rows() throws -> [CachedChannel] {
            try ModelContext(container).fetch(FetchDescriptor<CachedChannel>(sortBy: [SortDescriptor(\.streamID)]))
        }
        let byID = Dictionary(uniqueKeysWithValues: try rows().map { ($0.streamID, $0.titleKey) })
        #expect(byID["1"] == "t:603" && byID["2"] == "t:603")
        #expect(byID["3"]?.hasPrefix("n:") == true)
        #expect(byID["alt0"] == "" && byID["alt1"] == "" && byID["alt2"] == "", "unsichtbarer Bestand bleibt")
        let metas = try ModelContext(container).fetch(FetchDescriptor<CachedSourceMeta>())
        #expect(metas.count == 1)
        #expect(metas.first?.activeVodChannelGeneration == generation)
        #expect(metas.first?.vodTitleKeyVersion == TitleIdentity.ruleVersion)

        let before = byID
        try await repo.rehealTitleKeysIfNeeded(sourceID: sourceID)
        #expect(Dictionary(uniqueKeysWithValues: try rows().map { ($0.streamID, $0.titleKey) }) == before)
    }

    /// Ein Duplikat, das erst NACH dem Start entsteht und beim Stempeln Marker verschiebt: Die
    /// gerechneten (generationslosen) Zeilen sind dann nicht mehr die sichtbaren — kein Stempel.
    @Test func duplikatMitMarkerNachDemStartVerwirftDenStempel() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, kind: .xtream, in: container)
        let context = ModelContext(container)
        context.insert(CachedSourceMeta(sourceID: sourceID, lastRefreshedAt: Date()))
        context.insert(CachedSeriesDerivation(sourceID: sourceID, version: SeriesGrouping.derivationVersion))
        for index in 0..<6 {
            context.insert(CachedChannel(
                streamID: "\(index)", name: "Titel \(index) (2020)", groupTitle: "G", kind: .vod,
                sourceID: sourceID, importOrder: index, generation: nil
            ))
        }
        try context.save()
        let repo = ChannelCacheRepository.make(modelContainer: container)

        var batches = 0
        try await repo.rehealTitleKeys(sourceID: sourceID, batchSize: 2) { context in
            batches += 1
            guard batches == 1 else { return }
            let older = CachedSourceMeta(sourceID: sourceID, lastRefreshedAt: Date(timeIntervalSince1970: 1000))
            older.activeVodChannelGeneration = UUID()
            context.insert(older)
            try context.save()
        }

        let metas = try ModelContext(container).fetch(FetchDescriptor<CachedSourceMeta>())
        #expect(metas.allSatisfy { $0.vodTitleKeyVersion == 0 }, "kein Stempel ohne gerechnete Generation")
        #expect(metas.count == 2, "die Konsolidierung wurde mit verworfen")
    }
}
