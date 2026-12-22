import Testing
import Foundation
import SwiftData
import IPTVModels
@testable import IPTVSync

/// B-908 P2, K10: `ChannelFetch.byTitleKeys` — leere Kennung nie abfragen, Fenster statt offener
/// Treffermenge, stabile Sortierung.
@MainActor
@Suite struct TitleKeyFetchTests {
    private let source = UUID()
    private let generation = UUID()
    private let container: ModelContainer

    init() throws {
        container = try ModelContainerFactory.makeInMemoryContainer()
    }

    private var scope: ChannelFetch.Scope {
        ChannelFetch.Scope(sourceID: source, kind: .vod, activeGeneration: generation)
    }

    private func insert(_ id: String, key: String, order: Int, generation: UUID? = nil, kind: ChannelKind = .vod) {
        container.mainContext.insert(CachedChannel(
            streamID: id, name: id, groupTitle: "G", kind: kind, sourceID: source,
            importOrder: order, generation: generation ?? self.generation, titleKey: key
        ))
    }

    @Test func leereKennungTrifftNieDenUngruppiertenBestand() throws {
        for index in 0..<50 { insert("u\(index)", key: "", order: index) }
        insert("g", key: "t:1", order: 99)
        try container.mainContext.save()

        let page = ChannelFetch.Page(limit: 100, offset: 0)
        #expect(try container.mainContext.fetch(ChannelFetch.byTitleKeys(chunk: [""], scope: scope, page: page)).isEmpty)
        #expect(try container.mainContext.fetch(ChannelFetch.byTitleKeys(chunk: [], scope: scope, page: page)).isEmpty)
        // Ein Chunk mit leerer UND echter Kennung liefert nur die echte.
        #expect(
            try container.mainContext.fetch(ChannelFetch.byTitleKeys(chunk: ["", "t:1"], scope: scope, page: page))
                .map(\.streamID) == ["g"]
        )
    }

    @Test func fensterDeckeltUndSortiertStabilNachPositionDannStreamKennung() throws {
        // Fünf Zeilen, zwei mit gleicher Position: die Stream-Kennung löst den Gleichstand.
        insert("c", key: "t:1", order: 2)
        insert("b", key: "t:1", order: 1)
        insert("a", key: "t:1", order: 1)
        insert("d", key: "t:1", order: 3)
        insert("e", key: "t:1", order: 4)
        try container.mainContext.save()

        func ids(_ offset: Int, _ limit: Int) throws -> [String] {
            try container.mainContext.fetch(ChannelFetch.byTitleKeys(
                chunk: ["t:1"], scope: scope, page: ChannelFetch.Page(limit: limit, offset: offset)
            )).map(\.streamID)
        }
        #expect(try ids(0, 2) == ["a", "b"])
        #expect(try ids(2, 2) == ["c", "d"])
        #expect(try ids(4, 2) == ["e"])
        #expect(try ids(0, 100) == ["a", "b", "c", "d", "e"])
    }

    @Test func abfrageIstAufArtUndGenerationBegrenzt() throws {
        insert("vod", key: "t:1", order: 1)
        insert("alt", key: "t:1", order: 2, generation: UUID())
        insert("serie", key: "t:1", order: 3, kind: .series)
        try container.mainContext.save()
        let page = ChannelFetch.Page(limit: 100, offset: 0)
        #expect(
            try container.mainContext.fetch(ChannelFetch.byTitleKeys(chunk: ["t:1"], scope: scope, page: page))
                .map(\.streamID) == ["vod"]
        )
    }
}
