import Foundation
import Testing
import IPTVModels
import IPTVSync
@testable import IPTVPlayer_iOS

/// B-908 P4e-1: Eine Trend-Karte gilt nur unter der **veröffentlichten Liste**, unter der
/// sie getippt wurde. Die Tests laufen am echten `TrendingRailStore`: Die neue Liste (mit derselben Kartenkennung)
/// kommt über den echten Abrufweg (`refreshIfNeeded`), nicht über einen von Hand gesetzten Zähler. Das Ende eines
/// Abgleichs ohne neue Liste entwertet nichts (Gegenprobe).
@MainActor
@Suite struct GroupedEntryTrendStoreHostedTests {
    private typealias Fixture = TrendingRailHostedFixture
    private let source = UUID()

    private struct Bed {
        let aufbau: Fixture.Aufbau
        let katalog: Fixture.Katalog
        let harness: GroupedEntryHarness
        var store: TrendingRailStore { aufbau.store }
    }

    private func row(_ id: String, group: String = "Filme") -> CachedChannelSnapshot {
        CachedChannelSnapshot(streamID: id, name: "Moonlit Platform", groupTitle: group, kind: .vod, sourceID: source, titleKey: "t:1")
    }

    private func bed(gate: Fixture.ScanGate?, result: GroupedEntryResult?) async throws -> Bed {
        let aufbau = try Fixture.aufbau(seams: Fixture.zaehlenderScan(Fixture.Zaehler(), ergebnis: Fixture.treffer, gate: gate))
        let katalog = try Fixture.seed(aufbau.container)
        try await aufbau.fileStore.write(Fixture.gueltigeListe(fetchedAt: Date().addingTimeInterval(-8 * 24 * 3600)))
        _ = await aufbau.store.cachedList() // veröffentlicht die Liste A
        let harness = GroupedEntryHarness(world: GroupedEntryWorld(
            gate: .init(isOpen: true, generation: 0), revision: 0, catalogEpoch: 0, catalogGeneration: 0, navigation: 0, tab: 0
        ))
        let store = aufbau.store
        harness.candidates = .film([row("a")])
        harness.result = result
        harness.subjectProvider = { store.subject(cardID: "k", hidden: []) }
        harness.firstAction = {
            _ = await store.resolution(id: 1, mediaType: .movie, sourceID: katalog.sourceID, catalogGeneration: 0)
        }
        return Bed(aufbau: aufbau, katalog: katalog, harness: harness)
    }

    private func deckResult() -> GroupedEntryResult {
        .channels(
            TitleVersionDeck(
                entry: .film(sourceID: source, streamID: "a"), scope: .init(sourceID: source, kind: .vod, titleKey: "t:1"),
                generation: nil, versions: [row("a"), row("b", group: "Movies EN")]
            ),
            remembered: "b", downloaded: []
        )
    }

    /// Veröffentlicht die Liste B über den echten Abrufweg und wartet auf die Veröffentlichung.
    private func publishNewList(_ store: TrendingRailStore) async throws {
        let before = store.revision
        let generation = store.listGeneration
        store.refreshIfNeeded()
        try await Fixture.warteAufAbruf(store, revision: before)
        #expect(store.listGeneration == generation + 1, "eine andere Liste wurde veröffentlicht")
    }

    @Test func neueListeWaehrendDesAbgleichsEntwertetDenAuftrag() async throws {
        let gate = Fixture.ScanGate()
        let bed = try await bed(gate: gate, result: deckResult())
        defer { try? FileManager.default.removeItem(at: bed.aufbau.directory) }
        bed.harness.goContinuation.yield() // der Leser würde sofort antworten
        let task = try #require(bed.harness.tap(candidates: nil, known: false))
        await gate.waitUntilHeld()          // erster Wartepunkt: der Abgleich für A läuft
        try await publishNewList(bed.store)
        gate.open()
        await task.value
        #expect(bed.harness.applied.isEmpty, "weder Ziel noch Blatt aus der alten Liste")
        #expect(bed.harness.readCalls == 0, "der Leser läuft für den entwerteten Auftrag nicht")
    }

    @Test(arguments: [true, false])
    func neueListeWaehrendDesLesersEntwertetZielUndBasisweg(withResult: Bool) async throws {
        let bed = try await bed(gate: nil, result: withResult ? deckResult() : nil) // nil: Lesefehler, Basisweg
        defer { try? FileManager.default.removeItem(at: bed.aufbau.directory) }
        let task = try #require(bed.harness.tap(candidates: nil, known: false))
        for await _ in bed.harness.reached { break } // zweiter Wartepunkt: der Leser
        try await publishNewList(bed.store)
        bed.harness.goContinuation.yield()
        await task.value
        #expect(bed.harness.applied.isEmpty, "keine Auflösung aus der alten Liste, auch nicht als Basisweg nach Fehler")
    }

    @Test func abgleichEndeOhneNeueListeEntwertetNichts() async throws {
        let gate = Fixture.ScanGate()
        let bed = try await bed(gate: gate, result: deckResult())
        defer { try? FileManager.default.removeItem(at: bed.aufbau.directory) }
        let (revision, generation) = (bed.store.revision, bed.store.listGeneration)
        bed.harness.goContinuation.yield()
        let task = try #require(bed.harness.tap(candidates: nil, known: false))
        await gate.waitUntilHeld()
        gate.open() // der Abgleich endet: `revision` steigt, die Liste bleibt
        await task.value
        #expect(bed.store.revision > revision && bed.store.listGeneration == generation, "Ende des Abgleichs ist keine neue Liste")
        #expect(bed.harness.applied == ["ziel:b"], "der Auftrag gilt weiter")
    }
}
