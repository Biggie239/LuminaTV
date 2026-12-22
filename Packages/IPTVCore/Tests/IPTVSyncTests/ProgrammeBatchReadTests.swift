import Testing
import Foundation
import SwiftData
import IPTVEPG
import IPTVModels
@testable import IPTVSync

/// **Die Seitenlesung liefert dasselbe wie die Lesung je Sender** (B-905 PR 3, Plan §4.3).
///
/// Ein Datenbestand mit allen Lagen der `firstHit`-Kette und von E2: Laufendes, nur ferne Zukunft,
/// letzte Sendung ohne „Gleich", mehr als acht Sendungen, Überlappung, nur Vergangenes, Rohkennung in
/// Großschreibung, Namensrückfall, Fehltreffer und Zeitversatz.
@Suite struct ProgrammeBatchReadTests {
    typealias Show = ReadOrderShow
    let t0 = EPGReadOrderFixture.t0

    private static func hourly(_ id: String, _ prefix: String, from: Int, count: Int) -> [Show] {
        (0..<count).map { Show(id, "\(prefix) \($0)", from: Double(from + $0 * 60), to: Double(from + ($0 + 1) * 60)) }
    }

    private static let ownFeed = EPGReadOrderFixture.feed(
        channels: ["c1": "Eins", "c2": "Zwei", "c3": "Drei", "c4": "Vier", "c6": "Sechs"].map {
            EPGIconChannel(id: $0.key, names: [$0.value], icon: nil)
        },
        shows: hourly("c1", "Eigen Eins", from: -10, count: 12)
            + [Show("c2", "Fern", from: 30 * 60, to: 31 * 60),
               Show("c3", "Letzte", from: -10, to: 50),
               Show("c4", "Vorbei", from: -200, to: -100),
               Show("c6", "Überlappt A", from: -20, to: 40), Show("c6", "Überlappt B", from: -5, to: 70),
               Show("c6", "Danach", from: 70, to: 130)]
    )

    /// Die Lookups aller Lagen; `shift` auf einem davon.
    private static func lookups(_ fx: EPGReadOrderFixture) throws -> [LiveProgrammeLayout.ChannelLookup] {
        try [
            fx.lookup("c1"), fx.lookup("C1"), fx.lookup("c2"), fx.lookup("c3"), fx.lookup("c4"),
            fx.lookup("c6"), fx.lookup("c7"), fx.lookup("x1"), fx.lookup("zz"),
            fx.lookup(nil, name: "Nur Name"), fx.lookup("unbekannt", name: "Eins"),
            fx.lookup("c1", shift: 3600), fx.lookup("c4", name: "Vier")
        ]
    }

    private static func addExternals(_ fx: EPGReadOrderFixture) async throws {
        let first = try await fx.addSource(sortIndex: 0)
        let second = try await fx.addSource(sortIndex: 1)
        try await fx.swap(first, feed: EPGReadOrderFixture.feed(
            channels: [EPGIconChannel(id: "x1", names: ["Extern Eins"], icon: nil)],
            shows: [Show("c2", "Extern läuft", from: -10, to: 50), Show("x1", "X", from: -10, to: 50),
                    Show("c7", "Extern fern", from: 40 * 60, to: 41 * 60)]
        ))
        try await fx.swap(second, feed: EPGReadOrderFixture.feed(
            channels: [EPGIconChannel(id: "n1", names: ["Nur Name"], icon: nil)],
            shows: [Show("c7", "Zweit läuft", from: -10, to: 50), Show("n1", "Über Namen", from: -10, to: 50),
                    Show("c3", "Zweit Gleich", from: 50, to: 110), Show("c4", "Zweit vorbei", from: -90, to: -30)]
        ))
    }

    private func perLookup(
        _ store: ProgrammeStore, _ fx: EPGReadOrderFixture, _ lookups: [LiveProgrammeLayout.ChannelLookup], at: Date
    ) async throws -> [LiveProgrammeLayout.ChannelLookup: NowNext] {
        var result: [LiveProgrammeLayout.ChannelLookup: NowNext] = [:]
        for lookup in lookups {
            result[lookup] = try await store.nowNextRead(lookup: lookup, sourceID: fx.playlist, at: at).nowNext
        }
        return result
    }

    /// Jetzt/Gleich: Seitenlesung = je Sender, mit einem Bestand und mit drei, Schalter offen und zu,
    /// zu mehreren Zeitpunkten.
    @Test func batchNowNextMatchesThePerChannelRead() async throws {
        let fx = try EPGReadOrderFixture()
        try await fx.swap(fx.playlist, feed: Self.ownFeed)
        let lookups = try Self.lookups(fx)
        for withExternals in [false, true] {
            if withExternals { try await Self.addExternals(fx) }
            for gateOpen in [false, true] {
                let store = await fx.store(gateOpen: gateOpen)
                for minutes: Double in [0, 45, 95, 1440] {
                    let at = EPGReadOrderFixture.at(minutes)
                    let expected = try await perLookup(store, fx, lookups, at: at)
                    let batch = try await store.nowNextBatch(lookups: lookups, sourceID: fx.playlist, at: at)
                    #expect(batch.results == expected, "Quellen \(withExternals), offen \(gateOpen), Minute \(minutes)")
                }
            }
        }
    }

    /// Raster: Mit offenem Schalter und einem Bestand liefert die Lesung für den eigenen Bestand dasselbe
    /// wie mit geschlossenem Schalter — Spuren und aufgelöste Sender, auch Phase 2 und Versatz.
    @Test func batchGridMatchesThePerChannelReadForTheOwnStore() async throws {
        let fx = try EPGReadOrderFixture()
        try await fx.swap(fx.playlist, feed: Self.ownFeed)
        let lookups = try Self.lookups(fx)
        for (from, to): (Double, Double) in [(-60, 120), (-300, 60), (0, 840)] {
            let window = fx.window(from, to)
            let closed = try await fx.store(gateOpen: false).programmes(
                lookups: lookups, sourceID: fx.playlist, window: window, resolvingAt: t0
            )
            let open = try await fx.store(gateOpen: true).programmes(
                lookups: lookups, sourceID: fx.playlist, window: window, resolvingAt: t0
            )
            #expect(open.lanes == closed.lanes, "Fenster \(from)…\(to)")
            #expect(open.channels == closed.channels, "Fenster \(from)…\(to)")
            #expect(open.version == closed.version)
        }
    }

    /// Raster mit mehreren Beständen: Phase 1 wählt Bestand und Kennung wie Jetzt/Gleich je Sender.
    @Test func batchGridChoosesTheSameStoreAsNowNext() async throws {
        let fx = try EPGReadOrderFixture()
        try await fx.swap(fx.playlist, feed: Self.ownFeed)
        try await Self.addExternals(fx)
        let store = await fx.store(gateOpen: true)
        let lookups = try Self.lookups(fx)
        let grid = try await store.programmes(
            lookups: lookups, sourceID: fx.playlist, window: fx.window(-60, 120), resolvingAt: t0
        )
        let list = try await perLookup(store, fx, lookups, at: t0)
        for lookup in lookups {
            guard let now = list[lookup]?.now else { continue }
            #expect(grid.lanes[lookup]?.contains { $0.title == now.title && $0.start == now.start } == true,
                    "\(lookup.queryTVGID ?? lookup.channelNames.joined())")
        }
    }

    /// Streng bleibt streng: Eine Zeile ohne Quelle mit derselben Generation wie ein externer Bestand
    /// (von keinem Schreibweg erzeugt) erscheint in der Seitenlesung so wenig wie im Weg je Sender.
    @Test func strictBatchIgnoresRowsWithoutSourceEvenWithTheSameGeneration() async throws {
        let fx = try EPGReadOrderFixture()
        let external = try await fx.addSource(sortIndex: 0)
        try await fx.swap(external, [Show("e", "Extern", from: -10, to: 50)])
        let generation = try #require(try fx.marker(of: external))
        let context = ModelContext(fx.container)
        context.insert(CachedProgramme(
            channelTvgID: "q", title: "Ohne Quelle", start: EPGReadOrderFixture.at(-10),
            stop: EPGReadOrderFixture.at(50), sourceID: nil, generation: generation
        ))
        try context.save()
        try await fx.setProvider(fx.playlist, enabled: false)
        let store = await fx.store(gateOpen: true)
        let lookups = try [fx.lookup("q"), fx.lookup("e")]

        let batch = try await store.nowNextBatch(lookups: lookups, sourceID: fx.playlist, at: t0)
        #expect(batch.results[lookups[0]]?.now == nil)
        #expect(batch.results[lookups[1]]?.now?.title == "Extern")
        #expect(try await perLookup(store, fx, lookups, at: t0) == batch.results)
        let grid = try await store.programmes(
            lookups: lookups, sourceID: fx.playlist, window: fx.window(-60, 120), resolvingAt: t0
        )
        #expect(grid.lanes[lookups[0]] == [])
    }

    /// Der Deckel ist eine Vorgabe an den Aufrufer, keine stille Kürzung.
    @Test func moreThanTheCapIsRejected() async throws {
        let fx = try EPGReadOrderFixture()
        let lookups = try (0...ProgrammeStore.maxNowNextLookupsPerRead).map { try fx.lookup("k\($0)") }
        let store = await fx.store(gateOpen: true)
        await #expect(throws: ProgrammeWindowError.self) {
            _ = try await store.nowNextBatch(lookups: lookups, sourceID: fx.playlist, at: t0)
        }
    }
}
