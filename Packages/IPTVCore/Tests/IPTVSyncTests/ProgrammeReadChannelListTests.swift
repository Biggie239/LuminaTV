import Testing
import Foundation
import SwiftData
import IPTVEPG
import IPTVModels
@testable import IPTVSync

/// **Leseweg mit Kennungsliste** (B-905 Stufe 2, Plan §21.5 L1 bis L7; §21.10 B20, B21, C27, C29, C30,
/// C33; Abfragezahlen §21.7).
@Suite struct ProgrammeReadChannelListTests {
    typealias Show = ReadOrderShow
    typealias Lookup = LiveProgrammeLayout.ChannelLookup
    let t0 = EPGReadOrderFixture.t0

    // MARK: - Abfragezahlen je Lage (§21.7)

    /// Die Lagen aus §4.6 und zweimal Lage e: Die Kennung hat im **zweiten** Bestand nur abgelaufene
    /// Sendungen, der Treffer liegt im letzten.
    /// - `e1`: Ende genau „jetzt" — gleich der Grenze der Liste (nein), ragt aber ins Rasterfenster
    ///   (−60 bis 120 Minuten): Dort muss die Liste „ja" sagen.
    /// - `e2`: Ende genau am Fensterbeginn (−60) — gleich der Grenze des Rasters: in beiden Lesungen nein.
    enum Lage: CaseIterable {
        case a, b, c, d, e1, e2
    }

    /// Der Aufbau einer Lage: Fixture, 64 Sender und die sechs Bestände der Lesereihenfolge.
    struct LageSetup {
        let fx: EPGReadOrderFixture
        let lookups: [Lookup]
        let stores: [UUID]
    }

    /// Wie `ProgrammeReadPathTests.build`, aber jeder Bestand hat eine gültige Liste (Produktions-Sammler).
    static func build(_ lage: Lage) async throws -> LageSetup {
        let fx = try EPGReadOrderFixture()
        let running = ProgrammeReadPathTests.running
        let filler = Show("zz", "Woanders", from: running.from, to: running.to)
        let ids = (0..<64).map { "k\($0)" }
        let wanted = ids.map { Show($0, "Gesucht \($0)", from: running.from, to: running.to) }
        var stores = [fx.playlist]
        for index in 0..<5 { stores.append(try await fx.addSource(sortIndex: index)) }
        let hidden = try await fx.addSource(sortIndex: 9, enabled: false)
        for (position, id) in (stores + [hidden]).enumerated() {
            var shows = [filler]
            switch (lage, position) {
            case (.a, 0), (.c, 5), (.d, 6), (.e1, 5), (.e2, 5): shows += wanted
            case (.e1, 1): shows += ids.map { Show($0, "Vorbei \($0)", from: -60, to: 0) }
            case (.e2, 1): shows += ids.map { Show($0, "Vorbei \($0)", from: -120, to: -60) }
            default: break
            }
            try ChannelListStoreEdits.swapWithList(id, shows, in: fx.container)
        }
        let lookups = try ids.map { try fx.lookup($0, name: "Kein Sender \($0)") }
        return LageSetup(fx: fx, lookups: lookups, stores: stores)
    }

    struct PageRead {
        var list: ProgrammeNowNextBatchRead
        var listQueries: Int
        var grid: ProgrammeWindowRead
        var gridQueries: Int
    }

    static func readPages(_ fx: EPGReadOrderFixture, _ lookups: [Lookup], lists: Bool) async throws -> PageRead {
        let store = await fx.store(gateOpen: true)
        await store.setChannelListsEnabledForTesting(lists)
        let list = try await store.nowNextBatch(lookups: lookups, sourceID: fx.playlist, at: EPGReadOrderFixture.t0)
        let listQueries = await store.readQueryCount
        await store.resetReadCountersForTesting()
        let grid = try await store.programmes(
            lookups: Array(lookups.prefix(32)), sourceID: fx.playlist, window: fx.window(-60, 120),
            resolvingAt: EPGReadOrderFixture.t0
        )
        return PageRead(list: list, listQueries: listQueries, grid: grid, gridQueries: await store.readQueryCount)
    }

    /// Mit gültigen Listen in allen zusätzlichen Beständen: Liste 64 = 70 / 81 / 144 / 81, Raster 32 =
    /// 70 / 81 / 112 / 113 (Lagen a bis d); Lage e1 144 / 144, e2 144 / 112. Ohne Liste dieselben
    /// Ergebnisse innerhalb der Grenzen aus PR 3.
    @Test(arguments: Lage.allCases)
    func queryCountsPerLageWithAndWithoutLists(lage: Lage) async throws {
        let setup = try await Self.build(lage)
        let (fx, lookups, stores) = (setup.fx, setup.lookups, setup.stores)
        let expected: [Lage: (list: Int, grid: Int)] = [
            .a: (70, 70), .b: (81, 81), .c: (144, 112), .d: (81, 113), .e1: (144, 144), .e2: (144, 112)
        ]
        let prThreeBound: [Lage: (list: Int, grid: Int)] = [.a: (70, 70), .b: (140, 76), .c: (460, 267), .d: (460, 428)]
        let hits = [Lage.a, .c, .e1, .e2].contains(lage) ? 64 : 0

        let store = await fx.store(gateOpen: true)
        #expect(try await store.listedStoresForTesting(playlist: fx.playlist).count == 5, "alle fünf zusätzlichen")

        let with = try await Self.readPages(fx, lookups, lists: true)
        #expect(ProgrammeReadPathTests.hits(with.list.results.values) == hits)
        #expect(with.grid.lanes.values.filter { !$0.isEmpty }.count == min(hits, 32))
        #expect(with.listQueries == expected[lage]?.list, "Liste \(lage): \(with.listQueries)")
        #expect(with.gridQueries == expected[lage]?.grid, "Raster \(lage): \(with.gridQueries)")
        if [Lage.c, .e1, .e2].contains(lage) {
            #expect(with.grid.channels.values.allSatisfy { $0.store.storeID == stores[5] }, "Treffer im letzten Bestand")
        }

        let without = try await Self.readPages(fx, lookups, lists: false)
        #expect(without.list.results == with.list.results && without.list.version == with.list.version)
        #expect(without.grid.lanes == with.grid.lanes && without.grid.channels == with.grid.channels)
        if let bound = prThreeBound[lage] {
            #expect(without.listQueries <= bound.list, "ohne Liste \(lage): \(without.listQueries)")
            #expect(without.gridQueries <= bound.grid, "ohne Liste \(lage): \(without.gridQueries)")
        }
    }

    // MARK: - L7: ein Bestand oder Schalter zu — die Listentabelle wird nie gelesen

    /// Jeder Bestand hat eine gültige Liste; trotzdem kosten die Lesungen genau die Zahlen von
    /// `release/2.0` bzw. PR 3 — jede Listenladung zählte als Abfrage.
    @Test func oneStoreOrAClosedGateNeverTouchesTheListTable() async throws {
        let fx = try EPGReadOrderFixture()
        let external = try await fx.addSource(sortIndex: 0)
        let ids = (0..<32).map { "k\($0)" }
        try ChannelListStoreEdits.swapWithList(fx.playlist, ids.map { Show($0, "Eigen \($0)", from: -10, to: 50) }, in: fx.container)
        try ChannelListStoreEdits.swapWithList(external, ids.map { Show($0, "Extern \($0)", from: -10, to: 50) }, in: fx.container)
        let lookups = try ids.map { try fx.lookup($0, name: "Kein Sender \($0)") }

        // Schalter zu: wie `release/2.0` (Treffer im eigenen Bestand) — Liste 3, Raster 66.
        let closed = await fx.store(gateOpen: false)
        _ = try await closed.nowNextRead(lookup: lookups[0], sourceID: fx.playlist, at: t0)
        #expect(await closed.readQueryCount == 3)
        await closed.resetReadCountersForTesting()
        _ = try await closed.programmes(lookups: lookups, sourceID: fx.playlist, window: fx.window(-60, 120), resolvingAt: t0)
        #expect(await closed.readQueryCount == 66)
        #expect(try await closed.listedStoresForTesting(playlist: fx.playlist).isEmpty)

        // Schalter offen, nur der externe Bestand (Anbieter aus): streng, ohne Vorprobe und ohne Liste.
        try await fx.setProvider(fx.playlist, enabled: false)
        let single = await fx.store(gateOpen: true)
        let read = try await single.nowNextRead(lookup: lookups[0], sourceID: fx.playlist, at: t0)
        #expect(read.nowNext.now?.title == "Extern k0")
        #expect(await single.readQueryCount == 6 + 1)
        await single.resetReadCountersForTesting()
        _ = try await single.programmes(lookups: lookups, sourceID: fx.playlist, window: fx.window(-60, 120), resolvingAt: t0)
        #expect(await single.readQueryCount == 6 + 32 * 2)
    }

    // MARK: - Einzellesung ohne Liste (Messung PR 3b)

    /// Die Einzellesung des Players (`nowNextRead`) nutzt keine Kennungsliste: Bei offenem Schalter und
    /// fünf gelisteten zusätzlichen Beständen (sechs in der Lesereihenfolge) fragt sie die Listentabelle
    /// nie ab und kostet genau so viel wie ohne Listen — der Weg aus PR 3 mit Vorprobe.
    ///
    /// Lage b (nirgends ein Treffer) trennt die Wege: ohne Liste Schnappschuss 6, eigener Bestand 1 plus
    /// Namenstabelle 1, eine Vorprobe, fünf Namenstabellen = 14; mit Listen wären es fünf Ladungen statt
    /// der Vorprobe = 18 — so viel kostet die Seitenlesung desselben Senders. Lage c belegt dasselbe
    /// Ergebnis mit Treffer im letzten Bestand.
    @Test func theSingleReadNeverLoadsAList() async throws {
        for (lage, title) in [(Lage.b, nil as String?), (.c, "Gesucht k0")] {
            let setup = try await Self.build(lage)
            let (fx, lookup) = (setup.fx, setup.lookups[0])
            let with = await fx.store(gateOpen: true)
            let without = await fx.store(gateOpen: true)
            await without.setChannelListsEnabledForTesting(false)
            #expect(try await with.listedStoresForTesting(playlist: fx.playlist).count == 5)

            let read = try await with.nowNextRead(lookup: lookup, sourceID: fx.playlist, at: t0)
            let plain = try await without.nowNextRead(lookup: lookup, sourceID: fx.playlist, at: t0)
            #expect(read == plain && read.nowNext.now?.title == title, "\(lage)")
            #expect(await with.readQueryCount == (await without.readQueryCount), "\(lage): wie ohne Liste")
            guard lage == .b else { continue }
            #expect(await with.readQueryCount == 6 + 1 + 1 + 1 + 5, "Vorprobe statt Listenladungen")

            await with.resetReadCountersForTesting()
            _ = try await fx.pageNowNext(with, lookup)
            #expect(await with.readQueryCount == 6 + 1 + 1 + 5 + 5, "die Seitenlesung lädt die fünf Listen")
        }
    }

    // MARK: - B20: „nein" eines früheren Versuchs wirkt nicht weiter

    @Test func b20ASecondReadAfterASwapLoadsTheNewListAndFindsTheNewID() async throws {
        let fx = try EPGReadOrderFixture()
        let external = try await fx.addSource(sortIndex: 0)
        try ReadOrderStoreEdits.swapRaw(fx.playlist, [Show("zz", "Füll", from: -10, to: 50)], in: fx.container)
        try await fx.swap(external, [Show("zz", "Füll", from: -10, to: 50)])
        let store = await fx.store(gateOpen: true)
        let lookup = try fx.lookup("neu")

        let first = try await fx.pageNowNext(store, lookup)
        #expect(first.now == nil)
        #expect(await store.readQueryCount == 6 + 1 + 1, "Schnappschuss, eigener Bestand, Listenladung — keine Punktabfrage")

        try await fx.swap(external, [Show("neu", "Neu", from: -10, to: 50)])
        await store.resetReadCountersForTesting()
        let second = try await fx.pageNowNext(store, lookup)
        #expect(second.now?.title == "Neu")
        #expect(await store.readQueryCount == 6 + 1 + 1 + 1, "die Liste wird neu geladen, dann die Punktabfrage")
    }

    // MARK: - B21: Umschwenk zwischen Listenladung und Punktabfrage

    @Test func b21ASwapBetweenListLoadAndPointQueryIsReadAgain() async throws {
        let fx = try EPGReadOrderFixture()
        let external = try await fx.addSource(sortIndex: 0)
        try ReadOrderStoreEdits.swapRaw(fx.playlist, [Show("zz", "Füll", from: -10, to: 50)], in: fx.container)
        try ChannelListStoreEdits.swapWithList(external, [Show("zz", "Füll", from: -10, to: 50)], in: fx.container)
        let store = await fx.store(gateOpen: true)
        await store.setBetweenPageLookupsForTesting(OneShot.hook { [container = fx.container] in
            try ChannelListStoreEdits.swapWithList(
                external, [Show("n1", "Eins", from: -10, to: 50), Show("n2", "Zwei", from: -10, to: 50)], in: container
            )
        })
        let lookups = [try fx.lookup("n1"), try fx.lookup("n2")]

        let read = try await store.nowNextBatch(lookups: lookups, sourceID: fx.playlist, at: t0)

        #expect(ProgrammeReadPathTests.hits(read.results.values) == 2, "der zweite Versuch sieht den neuen Bestand")
        #expect(await store.readAttemptCount == 2)
    }

    // MARK: - C27: Kennungsumschreibung zwischen zwei Lookups derselben Seite

    enum ListedVia: CaseIterable {
        /// Regel 3: eine andere Playlist mit Marker-Altfeld und eigenen `custom`-Daten.
        case legacyField
        /// Regel 2: Stellvertreter — eine übernommene Quelle ohne eigenen Marker liest den Bestand
        /// ihrer Herkunfts-Playlist.
        case proxy
    }

    /// **G/G → G/nil im schon benutzten Lesekontext, dateigestützter Store.** Ein Bestand Q (eine
    /// Playlist) trägt die Rohkennung „ABC" in seiner sichtbaren Generation mit gültiger Liste. Zwischen
    /// zwei Lookups derselben Seite läuft die Umschreibung W5-gleich: „ABC" → „abc" und die Marke aller
    /// Meta-Zeilen von Q geleert, in einem Speichervorgang. Der zweite Lookup sieht noch das alte „nein"
    /// der Liste — die Nachprüfung erkennt die geänderte Marke und wiederholt; der zweite Versuch findet
    /// beide Treffer. (Die echte Umschreibung erzeugt genau diesen Zustand:
    /// `EPGChannelListRewriteTests`.)
    @Test(arguments: ListedVia.allCases)
    func c27ARewriteBetweenTwoLookupsOfOnePageIsReadAgain(via: ListedVia) async throws {
        let file = try FileBackedStore()
        let fx = try EPGReadOrderFixture(container: file.container)
        let q = try fx.addPlaylist(legacyField: via == .legacyField)
        if via == .proxy { try await fx.adopt(q, sortIndex: 0) }
        try ReadOrderStoreEdits.swapRaw(fx.playlist, [Show("zz", "Füll", from: -10, to: 50)], in: fx.container)
        let generation = try ChannelListStoreEdits.swapWithList(q, [Show("ABC", "Umbenannt", from: -10, to: 50)], in: fx.container)
        try Self.setCustomOrigin(of: q, in: fx.container)
        let store = await fx.store(gateOpen: true)
        let strict = EPGReadStore(storeID: q, access: .strict(generation: generation))
        #expect(try await store.listedStoresForTesting(playlist: fx.playlist).contains(strict), "Q ist gelistet")
        // Der Lesekontext ist schon benutzt: eine erste Lesung lädt Meta-Zeilen und Liste.
        let warm = try await fx.pageNowNext(store, fx.lookup("abc"))
        #expect(warm.now == nil, "die Liste kennt nur die rohe Form")

        await store.setBetweenPageLookupsForTesting(OneShot.hook { [container = fx.container] in
            let context = ModelContext(container)
            for row in try context.fetch(FetchDescriptor<CachedProgramme>(predicate: #Predicate { $0.channelTvgID == "ABC" })) {
                row.channelTvgID = "abc"
            }
            for meta in try context.fetch(FetchDescriptor<CachedSourceMeta>(predicate: #Predicate { $0.sourceID == q })) {
                meta.programmeChannelListGeneration = nil
            }
            try context.save()
        })
        await store.resetReadCountersForTesting()
        let lookups = [try fx.lookup("abc"), try fx.lookup("abc", shift: 60)]

        let read = try await store.nowNextBatch(lookups: lookups, sourceID: fx.playlist, at: t0)

        #expect(ProgrammeReadPathTests.hits(read.results.values) == 2, "zwei Versuche, beide Treffer vorhanden")
        #expect(await store.readAttemptCount == 2, "die geänderte Marke löst die Wiederholung aus")
        #expect(try fx.marker(of: q) == generation, "der Marker blieb unverändert")
        #expect(try await !store.listedStoresForTesting(playlist: fx.playlist).contains(strict))
    }

    static func setCustomOrigin(of storeID: UUID, in container: ModelContainer) throws {
        let context = ModelContext(container)
        for meta in try context.fetch(FetchDescriptor<CachedSourceMeta>(predicate: #Predicate { $0.sourceID == storeID })) {
            meta.epgOriginRaw = M3UEPGAddressResolution.Origin.custom.storageRaw
        }
        try context.save()
    }
}
