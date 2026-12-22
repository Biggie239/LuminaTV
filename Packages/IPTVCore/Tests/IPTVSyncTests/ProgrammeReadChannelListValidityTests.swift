import Testing
import Foundation
import SwiftData
import IPTVEPG
import IPTVModels
@testable import IPTVSync

/// **Gültigkeit der Kennungsliste beim Lesen** (B-905 Stufe 2, Plan §21.5 L1, L4; §21.10 C29, C30, C33):
/// eine kaputte Zeile heißt „keine Liste", eine Liste einer anderen Generation bleibt unsichtbar, und
/// der eigene Bestand nutzt nie eine Liste.
@Suite struct ProgrammeReadChannelListValidityTests {
    typealias Show = ReadOrderShow
    let t0 = EPGReadOrderFixture.t0

    // MARK: - C29: Zeile fehlt, doppelt, unlesbar, fremde Fassung — trotz Marke

    enum BrokenList: CaseIterable {
        case missing, duplicate, wrongLength, foreignFormat, unsorted, tooMany
    }

    /// Je Fall: Das Ergebnis ist das ohne Liste, und der Weg fällt auf die Vorprobe zurück (Listenladung,
    /// Vorprobe, Punktabfrage) — nie „leer".
    @Test(arguments: BrokenList.allCases)
    func c29ABrokenListRowMeansNoListNeverEmpty(broken: BrokenList) async throws {
        let fx = try EPGReadOrderFixture()
        let external = try await fx.addSource(sortIndex: 0)
        try ReadOrderStoreEdits.swapRaw(fx.playlist, [Show("zz", "Füll", from: -10, to: 50)], in: fx.container)
        let generation = try ChannelListStoreEdits.swapWithList(
            external, [Show("x", "Extern", from: -10, to: 50), Show("y", "Anders", from: -10, to: 50)], in: fx.container
        )
        let context = ModelContext(fx.container)
        let row = try #require(try context.fetch(ProgrammeFetch.channelList(sourceID: external, generation: generation)).first)
        switch broken {
        case .missing: context.delete(row)
        case .duplicate:
            context.insert(CachedEPGChannelList(
                sourceID: external, generation: generation, formatVersion: 1, entryCount: 0, entries: Data()
            ))
        case .wrongLength: row.entries = Data(row.entries.dropLast())
        case .foreignFormat: row.formatVersion = 2
        case .unsorted: row.entries = row.entries.suffix(16) + row.entries.prefix(16)
        case .tooMany: row.entryCount = EPGChannelListPayload.entryLimit + 1
        }
        try context.save()
        #expect(try ChannelListStoreEdits.mark(of: external, in: fx.container) == generation, "die Marke steht")

        let store = await fx.store(gateOpen: true)
        let read = try await fx.pageNowNext(store, fx.lookup("x"))
        #expect(read.now?.title == "Extern")
        #expect(await store.readQueryCount == 6 + 1 + 1 + 1 + 1, "eigener, Listenladung, Vorprobe, Punktabfrage")

        let without = await fx.store(gateOpen: true)
        await without.setChannelListsEnabledForTesting(false)
        #expect(try await fx.pageNowNext(without, fx.lookup("x")) == read)
    }

    // MARK: - C30: Liste einer anderen Generation

    /// Die Listenzeile einer früheren Generation sagt „nein" zu „x". Sie bleibt unsichtbar — mit einer
    /// veralteten Marke (Marke ≠ Marker) und auch mit einer Marke gleich dem Marker, zu dessen Generation
    /// es keine Zeile gibt: Die Abfrage nennt Bestand UND Generation.
    @Test(arguments: [false, true])
    func c30AnOrphanListOfAnotherGenerationStaysInvisible(markPointsAtTheNewMarker: Bool) async throws {
        let fx = try EPGReadOrderFixture()
        let external = try await fx.addSource(sortIndex: 0)
        try ReadOrderStoreEdits.swapRaw(fx.playlist, [Show("zz", "Füll", from: -10, to: 50)], in: fx.container)
        let old = try ChannelListStoreEdits.swapWithList(external, [Show("zz", "Füll", from: -10, to: 50)], in: fx.container)
        try ReadOrderStoreEdits.swapRaw(external, [Show("x", "Neu", from: -10, to: 50)], in: fx.container)
        let new = try #require(try fx.marker(of: external))
        if markPointsAtTheNewMarker { try ChannelListStoreEdits.setMark(new, of: external, in: fx.container) }
        #expect(try ChannelListStoreEdits.lists(of: external, in: fx.container).map(\.generation) == [old])

        let store = await fx.store(gateOpen: true)
        #expect(try await fx.pageTitle(store, "x") == "Neu")
    }

    // MARK: - C33: der eigene Bestand nutzt die Liste nie (L1)

    /// Eine Liste des eigenen Bestands, die die Kennung nicht nennt, ändert nichts — weder in Jetzt/Gleich
    /// noch in Phase 2 des Rasters (beendete Sendung im Fenster). Der eigene Bestand steht nie unter den
    /// gelisteten.
    @Test func c33TheOwnStoreNeverUsesAList() async throws {
        let fx = try EPGReadOrderFixture()
        let external = try await fx.addSource(sortIndex: 0)
        let own = try ChannelListStoreEdits.swapWithList(fx.playlist, [Show("zz", "Füll", from: -10, to: 50)], in: fx.container)
        try ChannelListStoreEdits.swapWithList(external, [Show("zz", "Füll", from: -10, to: 50)], in: fx.container)
        // Spät eingefügt, an der Liste vorbei und ohne die Marke anzufassen.
        let context = ModelContext(fx.container)
        context.insert(CachedProgramme(
            channelTvgID: "spaet", title: "Läuft", start: EPGReadOrderFixture.at(-10), stop: EPGReadOrderFixture.at(50),
            sourceID: fx.playlist, generation: own
        ))
        context.insert(CachedProgramme(
            channelTvgID: "vorbei", title: "Vorbei", start: EPGReadOrderFixture.at(-50), stop: EPGReadOrderFixture.at(-20),
            sourceID: fx.playlist, generation: own
        ))
        try context.save()
        #expect(try ChannelListStoreEdits.mark(of: fx.playlist, in: fx.container) == own)
        let store = await fx.store(gateOpen: true)
        #expect(try await store.listedStoresForTesting(playlist: fx.playlist).allSatisfy { $0.storeID != fx.playlist })

        #expect(try await fx.pageTitle(store, "spaet") == "Läuft")
        let lookup = try fx.lookup("vorbei")
        let grid = try await store.programmes(lookups: [lookup], sourceID: fx.playlist, window: fx.window(-60, 120), resolvingAt: t0)
        #expect(grid.lanes[lookup]?.first?.title == "Vorbei", "Phase 2 im eigenen Bestand")
    }

    /// Altpool-Variante: Der eigene Bestand hat keinen Marker (generationslos, samt Altpool). Eine
    /// Listenzeile mit Marke der Playlist kann dort nie gelten — der Altpool-Treffer bleibt.
    @Test func c33ALegacyPoolHitStaysAHitWhateverListTheOwnStoreHas() async throws {
        let fx = try EPGReadOrderFixture()
        let external = try await fx.addSource(sortIndex: 0)
        try ChannelListStoreEdits.swapWithList(external, [Show("zz", "Füll", from: -10, to: 50)], in: fx.container)
        try fx.insertWithoutGeneration(Show("alt", "Altpool", from: -10, to: 50), sourceID: nil)
        let stray = UUID()
        let context = ModelContext(fx.container)
        context.insert(CachedEPGChannelList(sourceID: fx.playlist, generation: stray, formatVersion: 1, entryCount: 0, entries: Data()))
        let meta = CachedSourceMeta(sourceID: fx.playlist, lastRefreshedAt: .now)
        meta.programmeChannelListGeneration = stray
        context.insert(meta)
        try context.save()

        let store = await fx.store(gateOpen: true)
        #expect(try await fx.pageTitle(store, "alt") == "Altpool")
    }
}
