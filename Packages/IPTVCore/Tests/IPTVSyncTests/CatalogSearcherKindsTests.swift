import Foundation
import SwiftData
import Testing
import IPTVModels
@testable import IPTVSync

/// B-877: `kinds:` begrenzt die Suche auf sichtbare Arten.
@MainActor
struct CatalogSearcherKindsTests {
    private func makeFixture() throws -> (ModelContainer, UUID) {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let source = UUID()
        let context = container.mainContext
        for (name, kind) in [("Treffer Live", ChannelKind.live), ("Treffer Film", .vod), ("Treffer Serie", .series)] {
            context.insert(CachedChannel(
                streamID: name, name: name, groupTitle: nil, kind: kind, sourceID: source
            ))
        }
        context.insert(CachedSeries(
            sourceID: source, groupTitle: nil, seriesKey: "treffer verzeichnis",
            displayTitle: "Treffer Verzeichnis", logoURL: nil, episodeCount: 2
        ))
        try context.save()
        return (container, source)
    }

    private func search(
        _ container: ModelContainer, source: UUID, kinds: Set<ChannelKind>
    ) async throws -> SearchResults {
        try await CatalogSearcher.make(modelContainer: container).search(
            query: "treffer", visibleSourceIDs: [source], m3uSourceIDs: [source], kinds: kinds
        )
    }

    @Test func defaultSearchesAllKinds() async throws {
        let (container, source) = try makeFixture()
        let results = try await CatalogSearcher.make(modelContainer: container).search(
            query: "treffer", visibleSourceIDs: [source], m3uSourceIDs: [source]
        )

        #expect(results.live.count == 1)
        #expect(results.movies.count == 1)
        #expect(results.m3uSeries.count == 1)
    }

    @Test func hiddenKindsYieldNoHits() async throws {
        let (container, source) = try makeFixture()

        let ohneFilme = try await search(container, source: source, kinds: [.live, .series])
        #expect(ohneFilme.movies.isEmpty)
        #expect(ohneFilme.live.count == 1)
        #expect(ohneFilme.m3uSeries.count == 1)

        let ohneLive = try await search(container, source: source, kinds: [.vod, .series])
        #expect(ohneLive.live.isEmpty)
        #expect(ohneLive.movies.count == 1)
    }

    @Test func withoutSeriesThereAreNoDirectoryHits() async throws {
        let (container, source) = try makeFixture()
        let results = try await search(container, source: source, kinds: [.vod, .live])

        #expect(results.series.isEmpty)
        #expect(results.m3uSeries.isEmpty)
    }

    @Test func noKindsMeansNoHits() async throws {
        let (container, source) = try makeFixture()
        let results = try await search(container, source: source, kinds: [])

        #expect(results.isEmpty)
    }
}
