import Testing
import Foundation
import SwiftData
import IPTVEPG
import IPTVModels
@testable import IPTVSync

/// **Leseweg über mehrere Bestände: Punktabfragen, Vorprobe, Seitenzustand** (B-905 PR 3, Plan §4.3
/// und §4.6). Ersetzt den früheren Kostentest der gesammelten Abfragen.
@Suite struct ProgrammeReadPathTests {
    typealias Show = ReadOrderShow
    typealias Lookup = LiveProgrammeLayout.ChannelLookup
    let t0 = EPGReadOrderFixture.t0
    static let running = (from: -10.0, to: 50.0)

    // MARK: - Aufbau

    /// Lagen des Plans §4.6: a Treffer im eigenen Bestand, b in keinem, c erst im letzten, d nur in einem
    /// Bestand außerhalb der Lesereihenfolge (siebter, abgeschalteter Bestand).
    enum Lage: CaseIterable { case a, b, c, d }

    /// Sechs Bestände in der Lesereihenfolge (eigener plus fünf externe) und ein siebter, abgeschalteter.
    /// Jeder Bestand trägt eine Füllzeile, damit er einen Marker hat. 64 Sender mit einer Kennung und
    /// einem erfolglosen Rückfallnamen.
    static func build(_ lage: Lage) async throws -> (fx: EPGReadOrderFixture, lookups: [Lookup]) {
        let fx = try EPGReadOrderFixture()
        let filler = Show("zz", "Woanders", from: running.from, to: running.to)
        let ids = (0..<64).map { "k\($0)" }
        let wanted = ids.map { Show($0, "Gesucht \($0)", from: running.from, to: running.to) }
        var stores = [fx.playlist]
        for index in 0..<5 { stores.append(try await fx.addSource(sortIndex: index)) }
        let hidden = try await fx.addSource(sortIndex: 9, enabled: false)
        for (position, id) in (stores + [hidden]).enumerated() {
            var shows = [filler]
            switch (lage, position) {
            case (.a, 0), (.c, 5), (.d, 6): shows += wanted
            default: break
            }
            try ReadOrderStoreEdits.swapRaw(id, shows, in: fx.container)
        }
        let lookups = try ids.map { try fx.lookup($0, name: "Kein Sender \($0)") }
        return (fx, lookups)
    }

    static func hits(_ results: some Sequence<NowNext>) -> Int {
        results.filter { $0.now != nil || $0.next != nil }.count
    }

    // MARK: - Abfragegrenzen je Lage (§4.6 Nr. 1)

    /// Liste 64 ≤ 70 / 140 / 460 / 460, Raster 32 ≤ 70 / 76 / 267 / 428 (Lagen a / b / c / d) mit sechs
    /// Beständen. Die Ergebnisse stimmen mit der Lage überein.
    @Test(arguments: Lage.allCases)
    func queryCountsStayWithinTheBoundsOfEveryLage(lage: Lage) async throws {
        let (fx, lookups) = try await Self.build(lage)
        let listBound = [Lage.a: 70, .b: 140, .c: 460, .d: 460][lage] ?? 0
        let gridBound = [Lage.a: 70, .b: 76, .c: 267, .d: 428][lage] ?? 0
        let expectedHits = (lage == .a || lage == .c) ? 64 : 0

        let store = await fx.store(gateOpen: true)
        let list = try await store.nowNextBatch(lookups: lookups, sourceID: fx.playlist, at: t0)
        let listQueries = await store.readQueryCount
        #expect(list.version.stores.count == 6)
        #expect(Self.hits(list.results.values) == expectedHits)
        #expect(listQueries <= listBound, "Liste \(lage): \(listQueries) Abfragen")

        await store.resetReadCountersForTesting()
        let grid = try await store.programmes(
            lookups: Array(lookups.prefix(32)), sourceID: fx.playlist, window: fx.window(-60, 120), resolvingAt: t0
        )
        let gridQueries = await store.readQueryCount
        #expect(grid.lanes.values.filter { !$0.isEmpty }.count == min(expectedHits, 32))
        #expect(gridQueries <= gridBound, "Raster \(lage): \(gridQueries) Abfragen")
    }

    // MARK: - Ein Bestand: drei getrennte Fälle (§4.6 Nr. 4)

    /// Ein eigener Bestand, 32 Sender mit Treffer oder mit Fehltreffer und einem Namen.
    private static func singleStoreFixture(hit: Bool) throws -> (fx: EPGReadOrderFixture, lookups: [Lookup]) {
        let fx = try EPGReadOrderFixture()
        let ids = (0..<32).map { "k\($0)" }
        try ReadOrderStoreEdits.swapRaw(fx.playlist, [Show("zz", "Woanders", from: -10, to: 50)]
            + (hit ? ids.map { Show($0, "Eigen \($0)", from: -10, to: 50) } : []), in: fx.container)
        return (fx, try ids.map { try fx.lookup($0, name: "Kein Sender \($0)") })
    }

    private struct SingleCosts { var list = 0; var grid = 0 }

    private func costs(
        _ fx: EPGReadOrderFixture, _ store: ProgrammeStore, _ lookups: [Lookup]
    ) async throws -> SingleCosts {
        var costs = SingleCosts()
        await store.resetReadCountersForTesting()
        _ = try await store.nowNextRead(lookup: lookups[0], sourceID: fx.playlist, at: t0)
        costs.list = await store.readQueryCount
        await store.resetReadCountersForTesting()
        _ = try await store.programmes(lookups: lookups, sourceID: fx.playlist, window: fx.window(-60, 120), resolvingAt: t0)
        costs.grid = await store.readQueryCount
        return costs
    }

    /// Schalter zu, ein Bestand: Liste einzeln 3 (Treffer) bzw. 4 (Fehltreffer mit einem Namen)
    /// Abfragen, Raster 66 bzw. 130 je Seite — gleich `release/2.0`.
    @Test func gateClosedSingleStoreCostsAsOnRelease() async throws {
        for (hit, expected) in [(true, (list: 3, grid: 66)), (false, (list: 4, grid: 130))] {
            let (fx, lookups) = try Self.singleStoreFixture(hit: hit)
            let store = await fx.store(gateOpen: false)
            let actual = try await costs(fx, store, lookups)
            #expect(actual.list == expected.list && actual.grid == expected.grid, "Treffer \(hit): \(actual)")
        }
    }

    /// Schalter offen, eigener Bestand: derselbe Weg, nur der Schnappschuss kostet 6 statt 2 —
    /// 7 / 8 bzw. 70 / 134. Keine Vorprobe, keine Namenstabelle.
    @Test func gateOpenOwnStoreOnlyCostsTheLargerSnapshot() async throws {
        for (hit, expected) in [(true, (list: 7, grid: 70)), (false, (list: 8, grid: 134))] {
            let (fx, lookups) = try Self.singleStoreFixture(hit: hit)
            let store = await fx.store(gateOpen: true)
            let actual = try await costs(fx, store, lookups)
            #expect(actual.list == expected.list && actual.grid == expected.grid, "Treffer \(hit): \(actual)")
        }
    }

    /// Schalter offen, nur ein **externer** Bestand: Aus „ein Bestand" wird nie der Altpfad abgeleitet.
    /// Er wird streng gelesen (nie Altpool, nie generationslose Zeilen), und es gibt dennoch keine
    /// Vorprobe und keine Namenstabelle.
    @Test func gateOpenOnlyAnExternalStoreIsStillReadStrictly() async throws {
        let fx = try EPGReadOrderFixture()
        let external = try await fx.addSource(sortIndex: 0)
        let ids = (0..<32).map { "k\($0)" }
        try ReadOrderStoreEdits.swapRaw(external, [Show("zz", "Woanders", from: -10, to: 50)]
            + ids.map { Show($0, "Extern \($0)", from: -10, to: 50) }, in: fx.container)
        try await fx.setProvider(fx.playlist, enabled: false)
        // Altpool und generationslose Zeile derselben Kennung: unsichtbar unter einem strengen Bestand.
        try fx.insertWithoutGeneration(Show("alt", "Altpool", from: -10, to: 50), sourceID: nil)
        try fx.insertWithoutGeneration(Show("alt", "Ohne Generation", from: -10, to: 50), sourceID: external)
        let store = await fx.store(gateOpen: true)
        let lookups = try ids.map { try fx.lookup($0, name: "Kein Sender \($0)") }

        let generation = try #require(try fx.marker(of: external))
        let list = try await store.nowNextRead(lookup: lookups[0], sourceID: fx.playlist, at: t0)
        #expect(list.version?.stores == [EPGReadStore(storeID: external, access: .strict(generation: generation))])
        #expect(list.nowNext.now?.title == "Extern k0")
        #expect(await store.readQueryCount == 6 + 1, "Schnappschuss 6, eine Punktabfrage — keine Vorprobe")
        let old = try await store.nowNextRead(lookup: fx.lookup("alt", name: "Kein Sender"), sourceID: fx.playlist, at: t0)
        #expect(old.nowNext.now == nil, "streng: weder Altpool noch generationslose Zeile")
        await store.resetReadCountersForTesting()
        let grid = try await store.programmes(lookups: lookups, sourceID: fx.playlist, window: fx.window(-60, 120), resolvingAt: t0)
        #expect(grid.lanes.values.allSatisfy { !$0.isEmpty })
        #expect(await store.readQueryCount == 6 + 32 * 2, "Schnappschuss 6, je Spur zwei Abfragen")
    }

    /// Ein Bestand mit Marker, Sendungen und Namen — wie ein Umschwenk, nur ohne Parser.
    static func swapRaw(
        _ storeID: UUID, _ shows: [Show], names: [(name: String, id: String)] = [], extra: [Show] = [],
        in container: ModelContainer
    ) throws {
        let generation = UUID()
        let context = ModelContext(container)
        for show in shows + extra {
            context.insert(CachedProgramme(
                channelTvgID: show.id, title: show.title, start: EPGReadOrderFixture.at(show.from),
                stop: EPGReadOrderFixture.at(show.to), sourceID: storeID, generation: generation
            ))
        }
        for entry in names {
            context.insert(CachedEPGChannelName(
                displayName: CachedEPGChannelName.canonical(entry.name) ?? entry.name,
                channelTvgID: entry.id, sourceID: storeID, generation: generation
            ))
        }
        try context.save()
        try ReadOrderStoreEdits.setMarker(generation, of: storeID, in: container)
    }
}
