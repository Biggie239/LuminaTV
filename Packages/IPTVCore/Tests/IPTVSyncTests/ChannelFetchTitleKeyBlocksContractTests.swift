import Testing
import Foundation
import SwiftData
import IPTVModels
@testable import IPTVSync

/// B-908 G1a, Plan §30.r.3: Vertrag des Blockabrufs `ChannelFetch.rowsByTitleKeys` — Muster `ChannelFetchStreamIDsContractTests`. Das Prädikat
/// greift über Quelle, Art und Kennungen und kennt die Generation nicht (B-934), die Ordnung ist die Playlist-Ordnung **vor** dem
/// Abschneiden, und ein abgeschnittener Block meldet seinen Horizont.
@MainActor
@Suite struct ChannelFetchTitleKeyBlocksContractTests {
    private let s1 = UUID(), s2 = UUID()
    private let g1 = UUID(), g2 = UUID()

    /// Zwei Quellen, zwei Arten, drei Generationen (g1, g2, ohne), je Kombination dieselben Kennungen.
    private func fixture() throws -> ModelContainer {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let context = container.mainContext
        var order = 0
        // swiftlint:disable:next large_tuple
        let rows: [(String, String, String?)] = [
            ("s1", "t:a", "Frei"), ("s2", "t:a", "Frei"), ("s3", "t:b", nil), ("s4", "t:c", "Frei"), ("s5", "", "Frei")
        ]
        for source in [s1, s2] {
            for kind in [ChannelKind.vod, .series, .live] {
                for generation in [g1, g2, nil] as [UUID?] {
                    for (id, key, group) in rows {
                        order += 1
                        context.insert(CachedChannel(
                            streamID: id, name: "Titel \(order)", groupTitle: group, kind: kind, sourceID: source,
                            importOrder: order, generation: generation, titleKey: key
                        ))
                    }
                }
            }
        }
        try context.save()
        return container
    }

    private func block(
        _ context: ModelContext, _ chunk: [String], _ scope: ChannelFetch.Scope, rowLimit: Int = 100
    ) throws -> TitleKeyBlock {
        try ChannelFetch.rowsByTitleKeys(chunk: chunk, scope: scope, rowLimit: rowLimit, fetch: { try context.fetch($0) })
    }

    /// Dieselbe Menge wie je Kennung die Einzelabfrage (`byTitleKeys` mit der Generation im Prädikat), für alle Geltungsbereiche.
    @Test func blockGleichtDerSummeDerEinzelabfragen() throws {
        let container = try fixture()
        let context = container.mainContext
        let scopes: [ChannelFetch.Scope] = [
            .init(sourceID: s1, kind: .vod, activeGeneration: g1), .init(sourceID: s1, kind: .vod, activeGeneration: nil),
            .init(sourceID: s2, kind: .series, activeGeneration: g2), .init(sourceID: UUID(), kind: .vod, activeGeneration: g1),
            .init(sourceID: s1, kind: .vod, activeGeneration: UUID())
        ]
        for scope in scopes {
            for chunk in [["t:a"], ["t:a", "t:b", "t:c"], ["t:a", "nichts"], ["nichts"]] {
                var single: [PersistentIdentifier] = []
                for key in chunk {
                    let descriptor = ChannelFetch.byTitleKeys(chunk: [key], scope: scope, page: .init(limit: 100, offset: 0))
                    single += try context.fetch(descriptor).map(\.persistentModelID)
                }
                let rows = try block(context, chunk, scope).rows.map(\.persistentModelID)
                #expect(Set(rows) == Set(single) && rows.count == single.count, "\(scope) \(chunk)")
            }
        }
        withExtendedLifetime(container) {}
    }

    /// Leere Kennungen treffen nie den ungruppierten Bestand (K10): ohne Kennung kein Abruf, mit einer leeren daneben nur die echte.
    @Test func leereKennungenFallenVorDerAbfrageWeg() throws {
        let container = try fixture()
        let context = container.mainContext
        let scope = ChannelFetch.Scope(sourceID: s1, kind: .vod, activeGeneration: g1)
        var fetches = 0
        let none = try ChannelFetch.rowsByTitleKeys(chunk: ["", ""], scope: scope, rowLimit: 100, fetch: { fetches += 1; return try context.fetch($0) })
        #expect(fetches == 0 && none.rows.isEmpty && !none.truncated && none.horizon == nil)
        #expect(try block(context, ["", "t:b"], scope).rows.map(\.titleKey) == ["t:b"])
        #expect(try block(context, [], scope).rows.isEmpty)
        withExtendedLifetime(container) {}
    }

    /// Schützt den Leistungsgewinn: Stünde die Generation im Prädikat, wählte SQLite den Generationsstreifen. Der abgefangene Descriptor,
    /// direkt gegen den Store ausgeführt, liefert Zeilen **anderer Generationen** (gleiche Quelle und Art), keine anderer Quellen oder Arten.
    @Test func derDescriptorEnthaeltKeineGeneration() throws {
        let container = try fixture()
        let context = container.mainContext
        let scope = ChannelFetch.Scope(sourceID: s1, kind: .vod, activeGeneration: g1)
        var captured: FetchDescriptor<CachedChannel>?
        let result = try ChannelFetch.rowsByTitleKeys(chunk: ["t:a", "t:c"], scope: scope, rowLimit: 100, fetch: {
            captured = $0
            return try context.fetch($0)
        })
        let raw = try context.fetch(try #require(captured))
        #expect(Set(raw.compactMap(\.generation)) == [g1, g2] && raw.contains { $0.generation == nil })
        #expect(raw.allSatisfy { $0.sourceID == s1 && $0.kind == .vod }, "Quelle und Art stehen im Prädikat")
        #expect(result.rows.count == 3 && result.rows.allSatisfy { $0.generation == g1 }, "die Funktion filtert die Generation")
        withExtendedLifetime(container) {}
    }

    /// Die Ordnung ist die Playlist-Ordnung über alle Kennungen des Blocks (nicht je Kennung gruppiert), Gleichstand nach Stream-Kennung.
    @Test func dieOrdnungIstDiePlaylistOrdnungUeberDieKennungen() throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let context = container.mainContext
        let source = UUID(), generation = UUID()
        for (id, key, order) in [("z", "t:a", 5), ("y", "t:b", 2), ("b", "t:a", 5), ("a", "t:b", 9), ("m", "t:a", 1)] {
            context.insert(CachedChannel(
                streamID: id, name: id, kind: .vod, sourceID: source, importOrder: order, generation: generation, titleKey: key
            ))
        }
        try context.save()
        let scope = ChannelFetch.Scope(sourceID: source, kind: .vod, activeGeneration: generation)
        #expect(try block(context, ["t:a", "t:b"], scope).rows.map(\.streamID) == ["m", "y", "b", "z", "a"])
        withExtendedLifetime(container) {}
    }

    /// Abschneiden: Die Ordnung steht im Descriptor, ein abgeschnittener Block ist ein **Präfix** der Ordnung, sein Horizont ist die letzte
    /// gelieferte Zeile. Genau am Limit gilt schon als abgeschnitten (es könnte etwas fehlen); darunter nicht.
    @Test func einAbgeschnittenerBlockIstEinPraefixMitHorizont() throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let context = container.mainContext
        let source = UUID(), generation = UUID(), other = UUID()
        for index in 0..<6 {
            context.insert(CachedChannel(
                streamID: "s\(index)", name: "x", kind: .vod, sourceID: source, importOrder: 10 - index,
                generation: index == 2 ? other : generation, titleKey: "t:a"
            ))
        }
        try context.save()
        let scope = ChannelFetch.Scope(sourceID: source, kind: .vod, activeGeneration: generation)
        let cut = try block(context, ["t:a"], scope, rowLimit: 4)
        // Playlist-Ordnung: s5 (5), s4 (6), s3 (7), s2 (8, andere Generation), s1 (9), s0 (10).
        #expect(cut.truncated && cut.horizon?.streamID == "s2" && cut.horizon?.importOrder == 8, "Horizont: die letzte gelieferte Zeile aller Generationen")
        #expect(cut.rows.map(\.streamID) == ["s5", "s4", "s3"])
        let exact = try block(context, ["t:a"], scope, rowLimit: 6)
        #expect(exact.truncated && exact.rows.count == 5, "genau am Limit gilt als abgeschnitten")
        let whole = try block(context, ["t:a"], scope, rowLimit: 7)
        #expect(!whole.truncated && whole.horizon == nil && whole.rows.count == 5)
        withExtendedLifetime(container) {}
    }

    @Test func einLesefehlerWirdWeitergereicht() {
        struct Boom: Error {}
        #expect(throws: Boom.self) {
            _ = try ChannelFetch.rowsByTitleKeys(
                chunk: ["t:a"], scope: .init(sourceID: s1, kind: .vod, activeGeneration: nil), rowLimit: 10, fetch: { _ in throw Boom() }
            )
        }
    }
}
