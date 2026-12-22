import Testing
import Foundation
import SwiftData
import IPTVModels
@testable import IPTVSync

/// B-934: Vertrag „alte Abfrage gegen neue Abfrage“. Die frühere `byStreamIDs` trug Quelle, Art und Generation im
/// Prädikat; `rowsByStreamIDs` greift nur über Quelle, Art und Kennung zu (der Composite `[sourceID, kindRawValue,
/// streamID]`), filtert die Generation danach in Swift und ordnet nach der Playlist. Beide müssen auf einer
/// gemischten Fixture **dieselbe Zeilenmenge** liefern; die Ordnung ist fest, und der Leistungsgewinn ist geschützt.
@MainActor
@Suite struct ChannelFetchStreamIDsContractTests {
    private let s1 = UUID(), s2 = UUID()
    private let g1 = UUID(), g2 = UUID()

    /// Die frühere Abfrage, wortgleich.
    private func oldDescriptor(chunk: [String], scope: ChannelFetch.Scope) -> FetchDescriptor<CachedChannel> {
        let sourceID = scope.sourceID
        let kindRaw = scope.kind.rawValue
        let generation: UUID? = scope.activeGeneration
        var descriptor = FetchDescriptor<CachedChannel>(
            predicate: #Predicate<CachedChannel> {
                chunk.contains($0.streamID) && $0.sourceID == sourceID
                    && $0.kindRawValue == kindRaw && $0.generation == generation
            }
        )
        descriptor.includePendingChanges = false
        return descriptor
    }

    private func fixture() throws -> ModelContainer {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let context = container.mainContext
        var order = 0
        let rows: [(String, String?)] = [("a", "Frei"), ("a", "## Marker"), ("b", "Versteckt"), ("c", nil), ("zz", "Frei")]
        for source in [s1, s2] {
            for kind in [ChannelKind.vod, .series, .live] {
                for generation in [g1, g2, nil] as [UUID?] {
                    for (id, group) in rows {
                        order += 1
                        context.insert(CachedChannel(
                            streamID: id, name: "Titel \(order)", groupTitle: group, kind: kind, sourceID: source,
                            importOrder: order, generation: generation
                        ))
                    }
                }
            }
        }
        // Eine Zeile ohne Quelle.
        context.insert(CachedChannel(streamID: "a", name: "Waise", kind: .vod, sourceID: nil, importOrder: 0, generation: g1))
        try context.save()
        return container
    }

    private func newRows(_ context: ModelContext, _ chunk: [String], _ scope: ChannelFetch.Scope) throws -> [CachedChannel] {
        try ChannelFetch.rowsByStreamIDs(chunk: chunk, scope: scope, fetch: { try context.fetch($0) })
    }

    @Test func alteUndNeueAbfrageLiefernDieselbeMenge() throws {
        let container = try fixture()
        let context = container.mainContext
        let scopes: [ChannelFetch.Scope] = [
            .init(sourceID: s1, kind: .vod, activeGeneration: g1), .init(sourceID: s1, kind: .vod, activeGeneration: nil),
            .init(sourceID: s2, kind: .series, activeGeneration: g2), .init(sourceID: s2, kind: .live, activeGeneration: nil),
            .init(sourceID: UUID(), kind: .vod, activeGeneration: g1), .init(sourceID: s1, kind: .vod, activeGeneration: UUID())
        ]
        for scope in scopes {
            for chunk in [["a"], ["a", "b", "c"], ["a", "nichts"], ["nichts"], []] {
                let old = try context.fetch(oldDescriptor(chunk: chunk, scope: scope)).map(\.persistentModelID)
                let new = try newRows(context, chunk, scope).map(\.persistentModelID)
                #expect(Set(old) == Set(new) && old.count == new.count, "\(scope) \(chunk)")
            }
        }
        // Gegenprobe, dass die Fixture etwas misst: gleiche Kennung, mehrere Zeilen im Geltungsbereich.
        let probe = ChannelFetch.Scope(sourceID: s1, kind: .vod, activeGeneration: nil)
        #expect(try newRows(context, ["a", "b", "c"], probe).count == 4)
        withExtendedLifetime(container) {}
    }

    /// Schützt den Leistungsgewinn: Stünde die Generation wieder im Prädikat, wählte SQLite den Generationsstreifen.
    /// Der abgefangene Descriptor, direkt gegen den Store ausgeführt, liefert deshalb Zeilen **anderer Generationen**
    /// (gleiche Quelle und Art) — und keine anderer Quellen oder Arten.
    @Test func derDescriptorEnthaeltKeineGeneration() throws {
        let container = try fixture()
        let context = container.mainContext
        let scope = ChannelFetch.Scope(sourceID: s1, kind: .vod, activeGeneration: g1)
        var captured: FetchDescriptor<CachedChannel>?
        let rows = try ChannelFetch.rowsByStreamIDs(chunk: ["a", "c"], scope: scope, fetch: {
            captured = $0
            return try context.fetch($0)
        })
        let raw = try context.fetch(try #require(captured))
        #expect(Set(raw.compactMap(\.generation)) == [g1, g2], "Zeilen anderer Generationen kommen vom Store")
        #expect(raw.contains { $0.generation == nil })
        #expect(raw.allSatisfy { $0.sourceID == s1 && $0.kind == .vod }, "Quelle und Art stehen im Prädikat")
        #expect(rows.count == 3 && rows.allSatisfy { $0.generation == g1 }, "die Funktion filtert die Generation")
        withExtendedLifetime(container) {}
    }

    @Test func eineNilGenerationTrifftNurZeilenOhneGeneration() throws {
        let container = try fixture()
        let context = container.mainContext
        let scope = ChannelFetch.Scope(sourceID: s2, kind: .series, activeGeneration: nil)
        let rows = try newRows(context, ["a", "c"], scope)
        #expect(rows.count == 3 && rows.allSatisfy { $0.generation == nil && $0.sourceID == s2 && $0.kind == .series })
        withExtendedLifetime(container) {}
    }

    @Test func einLesefehlerWirdWeitergereicht() {
        struct Boom: Error {}
        #expect(throws: Boom.self) {
            _ = try ChannelFetch.rowsByStreamIDs(
                chunk: ["a"], scope: .init(sourceID: s1, kind: .vod, activeGeneration: nil), fetch: { _ in throw Boom() }
            )
        }
    }

    // MARK: - Feste Ordnung (Playlist-Reihenfolge)

    @Test func dieOrdnungIstDiePlaylistReihenfolgeUndDieErsteZeileVertrittDenFavoriten() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let cache = ChannelCacheRepository.make(modelContainer: container)
        let favorites = FavoriteRepository.make(modelContainer: container)
        let source = UUID()
        try seedSource(sourceID: source, in: container)
        // Dieselbe Kennung in den Gruppen „A“ (Playlist-Position 1) und „B“ (Position 0), **in umgekehrter**
        // Einfügereihenfolge: Weder Zeilennummer noch Gruppenname liefern die Ordnung, nur `importOrder`.
        let context = container.mainContext
        context.insert(CachedChannel(streamID: "x", name: "Film", groupTitle: "A", kind: .vod, sourceID: source, importOrder: 1))
        context.insert(CachedChannel(streamID: "x", name: "Film", groupTitle: "B", kind: .vod, sourceID: source, importOrder: 0))
        try context.save()
        try await favorites.insertForTest(FavoriteChannel(channelStreamID: "x", sourceID: source, kind: .vod))
        let snapshots = try await cache.favoriteChannelSnapshots(kind: .vod, sourceIDs: [source])
        #expect(snapshots.map(\.groupTitle) == ["B"], "der Vertreter ist die Zeile mit der kleineren Playlist-Position")
        let rows = try newRows(context, ["x"], .init(sourceID: source, kind: .vod, activeGeneration: nil))
        #expect(rows.map(\.groupTitle) == ["B", "A"])
    }

    @Test func dieOrdnungGiltUeberMehrereTeilstuecke() throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let context = container.mainContext
        let source = UUID()
        let count = 750   // mehr als ein Teilstück (500)
        for index in 0..<count {
            context.insert(CachedChannel(
                streamID: "k\(index)", name: "Film \(index)", kind: .vod, sourceID: source,
                importOrder: count - index, generation: nil
            ))
        }
        try context.save()
        let rows = CachedChannelLookup.channels(
            in: context, uniqueStreamIDs: (0..<count).map { "k\($0)" }, sourceID: source, kind: .vod, activeGeneration: nil
        )
        #expect(rows.count == count)
        #expect(rows.map(\.importOrder) == Array(1...count), "aufsteigend über alle Teilstücke, obwohl die Kennungen absteigend liegen")
        withExtendedLifetime(container) {}
    }

    @Test func dieTrendFassungenFolgenDerPlaylistNichtDerLexikografie() throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let context = container.mainContext
        let source = UUID()
        // Playlist-Reihenfolge „20“, „100“, „3“; lexikografisch wäre „100“, „20“, „3“. Dazu 30 weitere Fassungen:
        // Der Deckel (`prefix(24)`) wirkt auf die Playlist-Ordnung.
        let ids = ["20", "100", "3"] + (0..<30).map { "z\($0)" }
        for (position, id) in ids.enumerated().reversed() {
            context.insert(CachedChannel(
                streamID: id, name: "Fassung \(id)", groupTitle: "G\(position % 3)", kind: .vod, sourceID: source,
                importOrder: position, generation: nil
            ))
        }
        try context.save()
        let rows = CachedChannelLookup.channels(
            in: context, uniqueStreamIDs: ids.sorted(), sourceID: source, kind: .vod, activeGeneration: nil
        )
        #expect(rows.prefix(3).map(\.streamID) == ["20", "100", "3"])
        #expect(rows.prefix(TrendingCatalogMatcher.maxResolvedVersions).map(\.streamID) == Array(ids.prefix(24)))
        withExtendedLifetime(container) {}
    }

}
