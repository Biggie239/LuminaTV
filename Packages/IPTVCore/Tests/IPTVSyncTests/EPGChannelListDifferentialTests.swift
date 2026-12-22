import Testing
import Foundation
import SwiftData
import IPTVEPG
import IPTVModels
@testable import IPTVSync

/// **Differenz- und Eigenschaftstests der Kennungsliste** (B-905 Stufe 2, Plan §21.10 C31, C32; §8
/// Abnahme „Differenztest" und „Obermenge").
///
/// - **Differenztest:** Einzel-, Seiten- und Rasterlesung liefern mit und ohne Liste dasselbe —
///   Ergebnisse, aufgelöster Sender samt Bestand, Lesefassung und Generation. Über Fixtures der
///   Regeltabelle (§4.2) und über Zufallsdaten mit festen Startwerten.
/// - **Eigenschaft gegen einen echten Store:** Findet die strenge Abfrage Zeilen, sagt die Liste „ja".
@Suite struct EPGChannelListDifferentialTests {
    typealias Show = ReadOrderShow
    typealias Lookup = LiveProgrammeLayout.ChannelLookup

    // MARK: - Vergleich mit und ohne Liste

    /// Liest alles einmal mit und einmal ohne Liste und vergleicht. Gibt zurück, wie viele Treffer es
    /// gab und ob überhaupt ein Bestand gelistet war — damit kein Fall leer durchläuft.
    @discardableResult
    static func expectSameReads(
        _ fx: EPGReadOrderFixture, lookups: [Lookup], times: [Date], windows: [Range<Date>],
        sourceLocation: SourceLocation = #_sourceLocation
    ) async throws -> (hits: Int, listed: Int) {
        let with = await fx.store(gateOpen: true)
        let without = await fx.store(gateOpen: true)
        await without.setChannelListsEnabledForTesting(false)
        let listed = try await with.listedStoresForTesting(playlist: fx.playlist).count
        var hits = 0
        for at in times {
            for lookup in lookups {
                let left = try await with.nowNextRead(lookup: lookup, sourceID: fx.playlist, at: at, includingDescription: true)
                let right = try await without.nowNextRead(lookup: lookup, sourceID: fx.playlist, at: at, includingDescription: true)
                #expect(left == right, "Einzellesung \(lookup)", sourceLocation: sourceLocation)
                if left.nowNext.now != nil || left.nowNext.next != nil { hits += 1 }
            }
            let left = try await with.nowNextBatch(lookups: lookups, sourceID: fx.playlist, at: at)
            let right = try await without.nowNextBatch(lookups: lookups, sourceID: fx.playlist, at: at)
            #expect(left.results == right.results && left.version == right.version, "Seite", sourceLocation: sourceLocation)
            for window in windows {
                let grid = Array(Set(lookups).prefix(EPGGridLayout.maxLookupsPerRead))
                let leftGrid = try await with.programmes(lookups: grid, sourceID: fx.playlist, window: window, resolvingAt: at)
                let rightGrid = try await without.programmes(lookups: grid, sourceID: fx.playlist, window: window, resolvingAt: at)
                #expect(leftGrid.lanes == rightGrid.lanes, "Raster Spuren", sourceLocation: sourceLocation)
                #expect(leftGrid.channels == rightGrid.channels, "Raster Sender und Bestand", sourceLocation: sourceLocation)
                #expect(leftGrid.version == rightGrid.version && leftGrid.generation == rightGrid.generation,
                        sourceLocation: sourceLocation)
            }
        }
        return (hits, listed)
    }

    static let times = [EPGReadOrderFixture.t0, EPGReadOrderFixture.at(45), EPGReadOrderFixture.at(-200)]
    static let windows = [EPGReadOrderFixture.at(-60)..<EPGReadOrderFixture.at(120),
                          EPGReadOrderFixture.at(-400)..<EPGReadOrderFixture.at(-100),
                          EPGReadOrderFixture.at(500)..<EPGReadOrderFixture.at(900)]

    // MARK: - Fixtures der Regeltabelle (§4.2)

    enum RuleFixture: CaseIterable {
        /// C1: generationslose Zeilen und Altpool im eigenen Bestand, daneben zwei gelistete externe.
        case c1OwnGenerationless
        /// C2: Anbieter aus, nur externe Bestände; Altpool und generationslose Zeilen unsichtbar.
        case c2ProviderOff
        /// C16/Regel 3: eine andere Playlist mit Marker-Altfeld und `custom`-Daten, eine ohne Altfeld.
        case c16LegacyField
        /// Regel 2: Stellvertreter über eine übernommene Quelle.
        case proxy
        /// E2: eigener Bestand nur fern, externer läuft; dazu nichts Laufendes (Raster Phase 2).
        case e2AndPhaseTwo
        /// Namen je Bestand, Rohkennungen und Versatz, gelistete und ungelistete Bestände gemischt.
        case namesRawAndShift
    }

    static func build(_ rule: RuleFixture) async throws -> (EPGReadOrderFixture, [Lookup]) {
        let fx = try EPGReadOrderFixture()
        switch rule {
        case .c1OwnGenerationless, .c2ProviderOff, .c16LegacyField: try await buildReadOrder(rule, fx)
        case .proxy, .e2AndPhaseTwo, .namesRawAndShift: try await buildResolution(rule, fx)
        }
        let lookups = try [
            fx.lookup("x"), fx.lookup("y"), fx.lookup("p"), fx.lookup("q"), fx.lookup("alt"), fx.lookup("eigen"),
            fx.lookup("ABC"), fx.lookup("abc"), fx.lookup(nil, name: "Gleich"), fx.lookup(nil, name: "Roh"),
            fx.lookup("v", shift: 3600), fx.lookup("v"), fx.lookup("e1", shift: -1800), fx.lookup("nirgends", name: "Gleich")
        ]
        return (fx, lookups)
    }

    /// Regeln der Lesereihenfolge: eigener Bestand, Anbieter aus, Marker-Altfeld.
    private static func buildReadOrder(_ rule: RuleFixture, _ fx: EPGReadOrderFixture) async throws {
        switch rule {
        case .c1OwnGenerationless:
            let first = try await fx.addSource(sortIndex: 0)
            let second = try await fx.addSource(sortIndex: 1)
            try fx.insertWithoutGeneration(Show("eigen", "Ohne Generation", from: -10, to: 50), sourceID: fx.playlist)
            try fx.insertWithoutGeneration(Show("alt", "Altpool", from: -10, to: 50), sourceID: nil)
            try await fx.swap(first, [Show("x", "Extern eins", from: -10, to: 50), Show("alt", "Extern alt", from: 30, to: 90)])
            try await fx.swap(second, [Show("y", "Extern zwei", from: -300, to: -150), Show("x", "Später", from: 600, to: 700)])
        case .c2ProviderOff:
            let first = try await fx.addSource(sortIndex: 0)
            let second = try await fx.addSource(sortIndex: 1)
            try fx.insertWithoutGeneration(Show("alt", "Altpool", from: -10, to: 50), sourceID: nil)
            try fx.insertWithoutGeneration(Show("eigen", "Ohne Generation", from: -10, to: 50), sourceID: first)
            try await fx.swap(fx.playlist, [Show("eigen", "Eigen", from: -10, to: 50)])
            try await fx.swap(first, [Show("x", "Eins", from: -10, to: 50)])
            try await fx.swap(second, [Show("x", "Zwei", from: -10, to: 50), Show("y", "Vorbei", from: -90, to: -20)])
            try await fx.setProvider(fx.playlist, enabled: false)
        case .c16LegacyField:
            let other = try fx.addPlaylist(legacyField: true)
            let plain = try fx.addPlaylist()
            try await fx.swap(fx.playlist, [Show("zz", "Füll", from: -10, to: 50)])
            try await fx.swap(other, [Show("x", "Altfeld", from: -10, to: 50)], origin: .custom)
            try await fx.swap(plain, [Show("x", "Ohne Altfeld", from: -10, to: 50)], origin: .custom)
        default: break
        }
    }

    /// Regeln der Auflösung: Stellvertreter, E2 und Phase 2, Namen, Rohkennungen und Versatz.
    private static func buildResolution(_ rule: RuleFixture, _ fx: EPGReadOrderFixture) async throws {
        switch rule {
        case .proxy:
            let origin = try fx.addPlaylist()
            try await fx.adopt(origin, sortIndex: 0)
            try await fx.swap(fx.playlist, [Show("zz", "Füll", from: -10, to: 50)])
            try await fx.swap(origin, [Show("x", "Stellvertreter", from: -10, to: 50), Show("y", "Vorbei", from: -50, to: -5)], origin: .custom)
        case .e2AndPhaseTwo:
            let first = try await fx.addSource(sortIndex: 0)
            let second = try await fx.addSource(sortIndex: 1)
            try await fx.swap(fx.playlist, [Show("x", "Eigen fern", from: 30 * 60, to: 31 * 60), Show("p", "Eigen vorbei", from: -50, to: -40)])
            try await fx.swap(first, [Show("x", "Extern läuft", from: -10, to: 50)])
            try await fx.swap(second, [Show("p", "Extern vorbei", from: -55, to: -30), Show("q", "Nur Fenster", from: -59, to: -1)])
        case .namesRawAndShift:
            let first = try await fx.addSource(sortIndex: 0)
            let second = try await fx.addSource(sortIndex: 1)
            let third = try await fx.addSource(sortIndex: 2)
            try ProgrammeReadPathTests.swapRaw(fx.playlist, [Show("o1", "Eigen fern", from: 30 * 60, to: 31 * 60)],
                                               names: [("Gleich", "o1")], in: fx.container)
            try ChannelListStoreEdits.swapWithList(first, [Show("ABC", "Roh", from: -10, to: 50), Show("v", "Vorstunde", from: -90, to: -30)],
                                                   names: [("Gleich", "e1"), ("Roh", "ABC")], in: fx.container)
            try ProgrammeReadPathTests.swapRaw(second, [Show("e1", "Ungelistet", from: -10, to: 50)], in: fx.container)
            try ChannelListStoreEdits.swapWithList(third, [Show("e1", "Gelistet", from: 5, to: 60)], in: fx.container)
            // Eine veraltete Marke: Marker neu, Marke alt — die Liste ist ungültig.
            try ReadOrderStoreEdits.swapRaw(third, [Show("e1", "Neu ohne Liste", from: -10, to: 50)], in: fx.container)
        default: break
        }
    }

    @Test(arguments: RuleFixture.allCases)
    func ruleTableFixturesReadTheSameWithAndWithoutLists(rule: RuleFixture) async throws {
        let (fx, lookups) = try await Self.build(rule)
        let outcome = try await Self.expectSameReads(fx, lookups: lookups, times: Self.times, windows: Self.windows)
        #expect(outcome.hits > 0, "\(rule): kein leerer Vergleich")
        #expect(outcome.listed > 0, "\(rule): mindestens ein Bestand ist gelistet")
    }

    // MARK: - Zufallsdaten

    static let alphabet = ["a", "b", "c", "A", "ab", "x y", "caf\u{E9}", "cafe\u{301}", "ABC", "abc "]
    static let names = ["Eins", "Zwei", "Drei"]

    enum StoreWrite: CaseIterable { case list, realImport, raw, staleMark }

    static func randomShows(_ rng: inout SeededGenerator) -> [Show] {
        (0..<Int.random(in: 0...6, using: &rng)).map { index in
            let from = Double(Int.random(in: -400...600, using: &rng))
            let id = alphabet.randomElement(using: &rng) ?? "a"
            return Show(id, "S\(index) \(id)", from: from, to: from + Double(Int.random(in: 5...180, using: &rng)))
        }
    }

    static func randomNames(_ shows: [Show], _ rng: inout SeededGenerator) -> [(name: String, id: String)] {
        names.compactMap { name in
            guard Bool.random(using: &rng), let show = shows.randomElement(using: &rng) else { return nil }
            return (name, show.id)
        }
    }

    static func write(_ store: UUID, _ rng: inout SeededGenerator, own: Bool, in fx: EPGReadOrderFixture) async throws {
        let shows = randomShows(&rng)
        let names = randomNames(shows, &rng)
        switch StoreWrite.allCases.randomElement(using: &rng) ?? .list {
        case .list: try ChannelListStoreEdits.swapWithList(store, shows, names: names, in: fx.container)
        case .realImport: try await fx.swap(store, shows, origin: .custom)
        case .raw: try ProgrammeReadPathTests.swapRaw(store, shows, names: names, in: fx.container)
        case .staleMark:
            try ChannelListStoreEdits.swapWithList(store, randomShows(&rng), names: names, in: fx.container)
            try ProgrammeReadPathTests.swapRaw(store, shows, names: names, in: fx.container)
        }
        if own, Bool.random(using: &rng) {
            try fx.insertWithoutGeneration(Show("a", "Altpool", from: -10, to: 50), sourceID: nil)
        }
    }

    @Test(arguments: Array(UInt64(1)...UInt64(24)))
    func randomDataReadsTheSameWithAndWithoutLists(seed: UInt64) async throws {
        var rng = SeededGenerator(seed: seed)
        let fx = try EPGReadOrderFixture()
        try await Self.write(fx.playlist, &rng, own: true, in: fx)
        for index in 0..<Int.random(in: 1...5, using: &rng) {
            let source = try await fx.addSource(sortIndex: index, enabled: Int.random(in: 0..<5, using: &rng) > 0)
            try await Self.write(source, &rng, own: false, in: fx)
        }
        if Bool.random(using: &rng) {
            let other = try fx.addPlaylist(legacyField: true)
            try await Self.write(other, &rng, own: false, in: fx)
            try ProgrammeReadChannelListTests.setCustomOrigin(of: other, in: fx.container)
        }
        let lookups: [Lookup] = try (0..<10).compactMap { _ in
            let id = Bool.random(using: &rng) ? Self.alphabet.randomElement(using: &rng) : nil
            let name = Bool.random(using: &rng) ? (Self.names.randomElement(using: &rng) ?? "") : ""
            guard EPGChannelID.normalized(id) != nil || !name.isEmpty else { return nil }
            return try fx.lookup(id, name: name, shift: [0, 3600, -1800].randomElement(using: &rng) ?? 0)
        }
        try await Self.expectSameReads(fx, lookups: lookups, times: Self.times, windows: Self.windows)
    }

    // MARK: - Eigenschaft gegen einen echten Store (C31, C32)

    /// Kennungen, deren Zeichenform zwischen Schreiben und Lesen auseinanderlaufen könnte.
    static let variants = [
        "caf\u{E9}", "cafe\u{301}", "\u{C4}\u{D6}", "A\u{308}O\u{308}", "ABC", "abc", "Abc", " abc", "abc ", "a bc",
        "", String(repeating: "lang", count: 100), "\u{DF}", "SS"
    ]

    /// **Findet die strenge Abfrage Zeilen, sagt die Liste „ja".** Gegen einen dateigestützten Store, in
    /// beiden Richtungen jedes Zeichenpaars (NFC/NFD, groß/klein, Leerraum, leer, lang), mit Grenzen
    /// genau auf, knapp vor und knapp nach jedem Ende. Zwei Schreibwege: die Naht mit Rohkennungen und
    /// der echte Array-Import (kanonische Kennungen). Geprüft mit der Jetzt/Gleich- und der
    /// Fensterabfrage des Lesers.
    @Test(arguments: [false, true])
    func wheneverTheStrictQueryFindsRowsTheListSaysYes(realImport: Bool) async throws {
        let file = try FileBackedStore()
        let source = UUID()
        try seedSource(sourceID: source, in: file.container)
        let shows = Self.variants.enumerated().flatMap { index, id in
            [Show(id, "Früh \(index)", from: Double(index * 7), to: Double(index * 7 + 30)),
             Show(id, "Spät \(index)", from: Double(index * 7 + 40), to: Double(index * 7 + 40))]
        }
        if realImport {
            let cache = ChannelCacheRepository.make(modelContainer: file.container)
            try await cache.replaceProgrammes(sourceID: source, shows.map(\.dto))
        } else {
            try ChannelListStoreEdits.swapWithList(source, shows, in: file.container)
        }
        let context = ModelContext(file.container)
        let generation = try #require(try ProgrammeFetch.activeGeneration(sourceID: source, in: context))
        #expect(try ChannelListStoreEdits.hasValidList(source, in: file.container))
        let row = try #require(try context.fetch(ProgrammeFetch.channelList(sourceID: source, generation: generation)).first)
        let list = try #require(EPGChannelList(formatVersion: row.formatVersion, entryCount: row.entryCount, entries: row.entries))
        let strict = EPGReadStore(storeID: source, access: .strict(generation: generation))
        let stops = Set(try context.fetch(FetchDescriptor<CachedProgramme>()).map(\.stop))
        let boundaries = [Date.distantPast] + stops.flatMap { [$0, $0.addingTimeInterval(-1), $0.addingTimeInterval(1)] }

        var found = 0
        var denied = 0
        for query in Self.variants + Self.variants.compactMap({ EPGChannelID.normalized($0) }) {
            for boundary in boundaries {
                let point = try context.fetch(ProgrammeFetch.nowNext(tvgID: query, store: strict, at: boundary, limit: 1))
                let window = try context.fetch(ProgrammeFetch.window(
                    tvgID: query, store: strict, in: boundary..<boundary.addingTimeInterval(3600), limit: 1
                ))
                let says = list.mayHaveRows(query, after: boundary)
                if !point.isEmpty || !window.isEmpty {
                    found += 1
                    #expect(says, "Zeile für „\(query)“ nach \(boundary), die Liste sagt nein")
                }
                if !says { denied += 1 }
            }
        }
        #expect(found > 0 && denied > 0, "der Vergleich ist nicht leer: \(found) Treffer, \(denied) bewiesene Nein")
    }
}
