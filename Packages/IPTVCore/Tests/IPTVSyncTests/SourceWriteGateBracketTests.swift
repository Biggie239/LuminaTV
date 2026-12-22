#if DEBUG
import Testing
import Foundation
import SwiftData
import IPTVProviders
@testable import IPTVModels
@testable import IPTVSync

/// B-908 (Katalogklammer als Sofortversuch): `SourceWriteGate.withCatalogBracketIfFree` wartet nie, zählt nie und gibt auf
/// jedem Ausgang frei. Alle Namen und Kennungen sind erfunden; jede Quelle ist frisch, die Tore sind je Quelle geschlüsselt.
@Suite struct SourceWriteGateBracketTests {
    private struct Boom: Error {}

    /// Ein Halter, der das Tor `gate` für `source` hält, bis `release` aufgeht.
    private func holder(
        _ gate: SourceWriteGate, source: UUID, release: TestSignal, entered: TestSignal
    ) -> Task<Void, Error> {
        Task {
            try await SourceWriteGate.withExclusiveAccess(sourceID: source, on: gate) {
                await entered.open()
                await release.wait()
            }
        }
    }

    @Test func freiLaeuftDieArbeitUndGibtBeideToreFrei() async throws {
        let (gate, tables, source) = (SourceWriteGate(), CacheTableMutationGate(), UUID())
        let value = try await SourceWriteGate.withCatalogBracketIfFree(sourceID: source, on: gate, tables: tables) { 7 }
        #expect(value == 7)
        #expect(await gate.state(sourceID: source) == (false, 0))
        #expect(tables.currentState().activeReaders == 0)
    }

    @Test func besetztGibtNilOhneZuWartenUndLaesstDieArbeitAus() async throws {
        let (gate, source) = (SourceWriteGate(), UUID())
        let (release, entered) = (TestSignal(), TestSignal())
        let task = holder(gate, source: source, release: release, entered: entered)
        await entered.wait()
        var ran = false
        let value: Int? = try await SourceWriteGate.withCatalogBracketIfFree(sourceID: source, on: gate, tables: CacheTableMutationGate()) {
            ran = true
            return 1
        }
        #expect(value == nil && !ran, "besetzt: nil, die Arbeit läuft nicht")
        #expect(await gate.state(sourceID: source) == (true, 0), "kein Wartender entstanden, der Halter hält weiter")
        await release.open()
        try await task.value
        #expect(await gate.state(sourceID: source) == (false, 0))
    }

    @Test func hinterWartendenLehntDerSofortversuchAb() async throws {
        let (gate, source) = (SourceWriteGate(), UUID())
        let (release, entered) = (TestSignal(), TestSignal())
        let first = holder(gate, source: source, release: release, entered: entered)
        await entered.wait()
        let second = Task { try await SourceWriteGate.withExclusiveAccess(sourceID: source, on: gate) {} }
        await waitUntil("der zweite Schreiber steht in der Schlange") { await gate.state(sourceID: source).waiting == 1 }
        let value: Int? = try await SourceWriteGate.withCatalogBracketIfFree(sourceID: source, on: gate, tables: CacheTableMutationGate()) { 1 }
        #expect(value == nil)
        #expect(await gate.state(sourceID: source).waiting == 1, "der Sofortversuch hat sich nicht eingereiht")
        await release.open()
        try await first.value
        try await second.value
    }

    @Test func eineArbeitDieWirftGibtDasTorFrei() async throws {
        let (gate, tables, source) = (SourceWriteGate(), CacheTableMutationGate(), UUID())
        await #expect(throws: Boom.self) {
            try await SourceWriteGate.withCatalogBracketIfFree(sourceID: source, on: gate, tables: tables) { () throws -> Int in throw Boom() }
        }
        #expect(await gate.state(sourceID: source) == (false, 0))
        #expect(tables.currentState().activeReaders == 0)
        let again: Int? = try await SourceWriteGate.withCatalogBracketIfFree(sourceID: source, on: gate, tables: tables) { 2 }
        #expect(again == 2, "danach ist die Klammer wieder zu haben")
    }

    @Test func eineAndereQuelleBleibtUnberuehrt() async throws {
        let (gate, source, other) = (SourceWriteGate(), UUID(), UUID())
        let (release, entered) = (TestSignal(), TestSignal())
        let task = holder(gate, source: source, release: release, entered: entered)
        await entered.wait()
        let value: Int? = try await SourceWriteGate.withCatalogBracketIfFree(sourceID: other, on: gate, tables: CacheTableMutationGate()) { 3 }
        #expect(value == 3)
        await release.open()
        try await task.value
    }

    @Test func einExklusiverTabellenScanMachtDieKlammerBesetztAuchWennErNurVorgemerktIst() async throws {
        let (gate, tables, source) = (SourceWriteGate(), CacheTableMutationGate(), UUID())
        // Aktiv: ein Scan hält das Tabellen-Tor exklusiv.
        try await tables.acquireExclusive()
        var ran = false
        let active: Int? = try await SourceWriteGate.withCatalogBracketIfFree(sourceID: source, on: gate, tables: tables) { ran = true; return 1 }
        #expect(active == nil && !ran)
        #expect(await gate.state(sourceID: source) == (false, 0), "das Katalog-Tor ist nach der Absage wieder frei")
        tables.releaseExclusive()
        // Vorgemerkt: ein Leser hält, ein Schreiber wartet.
        try await tables.acquireShared()
        let scan = Task { try await CacheTableMutationGate.withExclusiveAccess(on: tables) {} }
        await waitUntil("der Scan ist vorgemerkt") { tables.currentState().waitingWriters == 1 }
        let pending: Int? = try await SourceWriteGate.withCatalogBracketIfFree(sourceID: source, on: gate, tables: tables) { 1 }
        #expect(pending == nil, "ein vorgemerkter Scan hat Vorrang")
        #expect(await gate.state(sourceID: source) == (false, 0))
        tables.releaseShared()
        try await scan.value
    }

    @Test func derSofortversuchZaehltDieRevisionNicht() async throws {
        let source = UUID()
        let start = CatalogRevision.shared.value(sourceID: source)
        let value: Int? = try await SourceWriteGate.withCatalogBracketIfFree(sourceID: source) {
            #expect(CatalogRevision.shared.value(sourceID: source) == start, "auch in der Klammer unverändert")
            return 1
        }
        #expect(value == 1)
        #expect(CatalogRevision.shared.value(sourceID: source) == start)
    }

    // MARK: - Jeder Katalogschreiber zählt Beginn und Ende (Inventur im PR-Body)

    private typealias Writer = (name: String, run: @Sendable (ChannelCacheRepository, UUID) async throws -> Void)

    private static let writers: [Writer] = [
        ("replaceChannels", { cache, source in try await cache.replaceChannels(sourceID: source, [CachedChannelDTO(streamID: "1", name: "A", kind: .live)]) }),
        ("replaceChannels(kind)", { cache, source in try await cache.replaceChannels(sourceID: source, kind: .vod, []) }),
        ("removeAll", { cache, source in _ = try await cache.removeAll(sourceID: source) }),
        ("markRefreshed", { cache, source in try await cache.markRefreshed(sourceID: source) }),
        ("replaceProgrammes", { cache, source in try await cache.replaceProgrammes(sourceID: source, []) }),
        ("storeConnectionLimit", { cache, source in try await cache.storeConnectionLimit(sourceID: source, accountDigest: nil, maxConnections: 2) }),
        ("storeProviderDetail", { cache, source in
            try await cache.storeProviderDetail(
                ProviderDetailDTO(title: nil, posterURL: nil, plot: "x", rating: nil, genre: nil, year: nil, durationSeconds: nil, providerTMDBID: nil),
                sourceID: source, streamID: "1"
            )
        }),
        ("setEPGOrigin", { cache, source in try await cache.setEPGOrigin(nil, sourceID: source) })
    ]

    @Test(arguments: SourceWriteGateBracketTests.writers.map(\.name))
    func jederSchreiberDerInventurZaehltBeginnUndEnde(name: String) async throws {
        let writer = try #require(Self.writers.first { $0.name == name })
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let cache = ChannelCacheRepository.make(modelContainer: container)
        let source = UUID()
        try seedSource(sourceID: source, kind: .xtream, in: container)
        let before = CatalogRevision.shared.value(sourceID: source)
        try await writer.run(cache, source)
        let after = CatalogRevision.shared.value(sourceID: source)
        #expect(after >= before + 2 && CatalogRevision.isQuiet(after), "\(name): Beginn und Ende gezählt, ruhig danach")
    }

    @Test func dieTitelkennungsHeilungZaehltBeginnUndEnde() async throws {
        let world = try TitleWorld(stamped: false)
        try world.channel("e1", kind: .vod)
        let repository = ChannelCacheRepository.make(modelContainer: world.container)
        #expect(try await repository.needsTitleKeyReheal(sourceID: world.source), "ohne Stempel gibt es etwas zu heilen")
        let before = CatalogRevision.shared.value(sourceID: world.source)
        try await repository.rehealTitleKeysIfNeeded(sourceID: world.source)
        let after = CatalogRevision.shared.value(sourceID: world.source)
        #expect(after >= before + 2 && CatalogRevision.isQuiet(after))
    }

    // MARK: - Echte Schreibfälle mit Persistenzbehauptung

    private static let episodesJSON = """
    {"info": {"name": "Serie"}, "seasons": [{"season_number": 1, "name": "Staffel 1"}],
     "episodes": {"1": [{"id": "101", "episode_num": 1, "title": "Pilot", "container_extension": "mkv", "season": 1}]}}
    """

    private func expectCounted(_ source: UUID, since before: UInt64, atLeast steps: UInt64 = 2, _ name: String) {
        let after = CatalogRevision.shared.value(sourceID: source)
        #expect(after >= before + steps && CatalogRevision.isQuiet(after), "\(name): Beginn und Ende gezählt, ruhig danach")
    }

    @Test func dasSpeichernEinerFolgenlisteZaehltBeginnUndEndeUndSchreibtDieZeile() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let cache = ChannelCacheRepository.make(modelContainer: container)
        let source = UUID()
        try seedSource(sourceID: source, kind: .xtream, in: container)
        let info = try JSONDecoder().decode(XtreamSeriesInfo.self, from: Data(Self.episodesJSON.utf8))
        let before = CatalogRevision.shared.value(sourceID: source)
        let stored = try await cache.storeSeriesEpisodeList(SeriesEpisodeListPayload(info), sourceID: source, seriesID: "7")
        #expect(stored)
        let rows = try ModelContext(container).fetch(FetchDescriptor<CachedSeriesEpisodeList>(predicate: #Predicate { $0.sourceID == source }))
        #expect(rows.count == 1, "die Zeile steht")
        expectCounted(source, since: before, "storeSeriesEpisodeList")
    }

    @Test func dieKanalgruppenHeilungZaehltBeginnUndEndeUndSchreibtDieGruppenzeilen() async throws {
        let world = try TitleWorld()
        for index in 0..<3 { try world.channel("l\(index)", kind: .live, group: "Alt") }
        let cache = ChannelCacheRepository.make(modelContainer: world.container)
        let before = CatalogRevision.shared.value(sourceID: world.source)
        let summaries = try await cache.healForTest(sourceID: world.source, kind: .live)
        #expect(summaries.map(\.groupTitle) == ["Alt"] && summaries.map(\.channelCount) == [3])
        let source = world.source
        let rows = try ModelContext(world.container).fetch(FetchDescriptor<CachedChannelGroup>(predicate: #Predicate { $0.sourceID == source }))
        #expect(rows.map(\.groupTitle) == ["Alt"], "die Gruppenzeile steht")
        expectCounted(source, since: before, "ChannelGroupHeal")
    }

    @Test func dieWaisenRaeumungZaehltLoeschenUndMetaNachtragung() async throws {
        // Quelle gelöscht, Katalogzeilen und Meta-Zeile bleiben (Waise): Das Löschen läuft unter dem Katalog-Tor.
        let world = try TitleWorld()
        try world.channel("v1")
        let context = ModelContext(world.container)
        for row in try context.fetch(FetchDescriptor<Source>()) { context.delete(row) }
        try context.save()
        let cache = ChannelCacheRepository.make(modelContainer: world.container)
        let before = CatalogRevision.shared.value(sourceID: world.source)
        try await cache.removeCachesForDeletedSources()
        let source = world.source
        #expect(try ModelContext(world.container).fetchCount(FetchDescriptor<CachedChannel>(predicate: #Predicate { $0.sourceID == source })) == 0)
        expectCounted(source, since: before, "Waisen-Räumung (Löschen)")
    }

    @Test func dieWaisenRaeumungZaehltAuchDieMetaNachtragungDesAltbestands() async throws {
        // Altbestand ohne Meta-Zeile (frischer Store, Marker noch offen): erst die Nachtragung (eigener Erwerb), dann das
        // Löschen der Waise: mindestens vier Schritte.
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let cache = ChannelCacheRepository.make(modelContainer: container)
        let legacy = UUID()
        let legacyContext = ModelContext(container)
        legacyContext.insert(CachedChannel(streamID: "x", name: "X", groupTitle: "G", kind: .vod, sourceID: legacy, generation: UUID(), titleKey: "t"))
        try legacyContext.save()
        let legacyBefore = CatalogRevision.shared.value(sourceID: legacy)
        try await cache.removeCachesForDeletedSources()
        #expect(try ModelContext(container).fetchCount(FetchDescriptor<CachedChannel>(predicate: #Predicate { $0.sourceID == legacy })) == 0)
        expectCounted(legacy, since: legacyBefore, atLeast: 4, "Waisen-Räumung (Nachtragung und Löschen)")
    }
}
#endif
