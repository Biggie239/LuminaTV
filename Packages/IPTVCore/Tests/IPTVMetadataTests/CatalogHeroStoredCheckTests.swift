import Foundation
import SwiftData
import Testing
import IPTVModels
import IPTVSync
@testable import IPTVMetadata

/// B-980: Ein gespeicherter Kopf wird nach Import oder Kategorieänderung nur mit Plätzen gezeigt, die
/// im aktuellen Katalog noch stehen und erlaubt sind. Leser und Regel laufen hier zusammen.
@Suite("CatalogHeroStoredCheck")
@MainActor
struct CatalogHeroStoredCheckTests {
    private let sourceID = UUID()
    private let generation = UUID()

    private func snapshot(_ id: String, group: String? = "Kino", name: String? = nil) -> CachedChannelSnapshot {
        CachedChannelSnapshot(
            streamID: id, name: name ?? "Film \(id)", groupTitle: group, kind: .vod, sourceID: sourceID
        )
    }

    private func slide(_ target: CatalogHeroTarget, id: String) -> CatalogHeroSlideModel {
        CatalogHeroSlideModel(
            id: id, target: target, posterURL: nil, title: id, categoryTitle: nil, overview: nil,
            ratingText: nil, yearText: nil, genreText: nil, pot: .recent
        )
    }

    private func film(_ versions: CachedChannelSnapshot...) throws -> CatalogHeroSlideModel {
        slide(.movie(try #require(CatalogHeroVersions(versions))), id: versions[0].streamID)
    }

    private func container(
        _ kind: ChannelKind = .vod, fill: (ModelContext) -> Void
    ) throws -> ModelContainer {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let meta = CachedSourceMeta(sourceID: sourceID, lastRefreshedAt: Date())
        meta.setActiveChannelGeneration(generation, for: kind)
        container.mainContext.insert(meta)
        fill(container.mainContext)
        try container.mainContext.save()
        return container
    }

    private func insert(
        _ id: String, group: String? = "Kino", name: String? = nil, plot: String? = nil,
        generation: UUID? = nil, into context: ModelContext
    ) {
        let row = CachedChannel(
            streamID: id, name: name ?? "Film \(id)", groupTitle: group, kind: .vod, sourceID: sourceID
        )
        row.generation = generation ?? self.generation
        row.plot = plot
        context.insert(row)
    }

    private func check(
        _ slides: [CatalogHeroSlideModel], in container: ModelContainer, kind: ChannelKind = .vod,
        locks: ContentLockSnapshot = .off, hidden: Set<String?> = []
    ) async throws -> [CatalogHeroSlideModel] {
        let rows = try await CatalogStoredRowsReader.read(
            modelContainer: container, sourceID: sourceID, kind: kind,
            wanted: CatalogHeroStoredCheck.request(for: slides), locks: locks
        )
        return CatalogHeroStoredCheck.stillValid(slides, rows: rows) { hidden.contains($0) }
    }

    @Test func nurUnveraenderteZeilenDerAktuellenGenerationBleiben() async throws {
        let container = try container { context in
            insert("bleibt", plot: "neuer Text", into: context)
            insert("umbenannt", name: "Anderer Film", into: context)
            insert("verschoben", group: "Archiv", into: context)
            insert("alt", generation: UUID(), into: context)
        }
        let slides = try [
            film(snapshot("bleibt")), film(snapshot("umbenannt")), film(snapshot("verschoben")),
            film(snapshot("alt")), film(snapshot("weg")),
        ]

        let valid = try await check(slides, in: container)

        #expect(valid.map(\.id) == ["bleibt"])
        // Gezeigt wird die Zeile von heute, nicht die gespeicherte.
        guard case let .movie(versions)? = valid.first?.target else { return #expect(Bool(false)) }
        #expect(versions.first.plot == "neuer Text")
    }

    @Test func ausgeblendeteKategorieFaelltAuchOhneKategorie() async throws {
        let container = try container { context in
            insert("a", into: context)
            insert("b", group: "Spezial", into: context)
            insert("c", group: nil, into: context)
        }
        let slides = try [
            film(snapshot("a")), film(snapshot("b", group: "Spezial")), film(snapshot("c", group: nil)),
        ]

        #expect(try await check(slides, in: container, hidden: ["Spezial", nil]).map(\.id) == ["a"])
    }

    @Test func gesperrteKategorieErscheintNie() async throws {
        let container = try container { context in
            insert("a", into: context)
            insert("b", group: "Spezial", into: context)
        }
        let slides = try [film(snapshot("a")), film(snapshot("b", group: "Spezial"))]
        let list = try #require(ContentLockList(
            locksRecognizedAdult: false,
            lockedGroups: [HiddenGroupKey(sourceID: sourceID, kind: .vod, groupTitle: "Spezial")]
        ))

        #expect(try await check(slides, in: container, locks: .enforced(list)).map(\.id) == ["a"])
        #expect(try await check(slides, in: container, locks: .lockEverything).isEmpty)
    }

    @Test func weitereFassungFaelltEinzelnErsteFassungNimmtDenPlatzMit() async throws {
        let container = try container { context in
            insert("a", into: context)
            insert("c", into: context)
        }
        let slides = try [film(snapshot("a"), snapshot("fort")), film(snapshot("fort"), snapshot("c"))]

        let valid = try await check(slides, in: container)

        #expect(valid.map(\.id) == ["a"])
        guard case let .movie(versions)? = valid.first?.target else { return #expect(Bool(false)) }
        #expect(versions.all.map(\.streamID) == ["a"])
    }

    @Test func m3uSerienWerdenImVerzeichnisGeprueft() async throws {
        let container = try container(.series) { context in
            context.insert(CachedSeries(
                sourceID: sourceID, groupTitle: "Serien", seriesKey: "da", displayTitle: "Da",
                episodeCount: 9, generation: generation
            ))
            context.insert(CachedSeries(
                sourceID: sourceID, groupTitle: "Serien", seriesKey: "alt", displayTitle: "Alt",
                generation: UUID()
            ))
        }
        let slides = try ["da", "alt", "weg"].map { key in
            let series = CachedSeriesSnapshot(
                sourceID: sourceID, groupTitle: "Serien", seriesKey: key,
                displayTitle: key.capitalized, logoURL: nil, episodeCount: 1
            )
            return slide(.m3uSeries(try #require(CatalogHeroVersions([series]))), id: key)
        }

        let valid = try await check(slides, in: container, kind: .series)

        #expect(valid.map(\.id) == ["da"])
        guard case let .m3uSeries(versions)? = valid.first?.target else { return #expect(Bool(false)) }
        #expect(versions.first.episodeCount == 9)
    }
}
