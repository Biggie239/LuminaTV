import Testing
import Foundation
import SwiftData
import IPTVEPG
import IPTVModels
@testable import IPTVSync

/// **Klasse „Gültigkeit" der Lesewege** (B-905 PR 3): Jede Lese-API gibt nur ein Ergebnis
/// unter einer stabilen Lesefassung zurück, und kein negatives Ergebnis wird über seinen
/// Gültigkeitsbereich hinaus wiederverwendet. Hier: Beschreibung, Fenster-Zwischenspeicher, Icon-Antworten.
@MainActor
@Suite struct ProgrammeReadValidityTests {
    typealias Show = ReadOrderShow
    let t0 = EPGReadOrderFixture.t0

    /// Ein Bestand mit Marker, dessen Sendung eine Beschreibung trägt.
    nonisolated private static func swapWithDescription(
        _ storeID: UUID, id: String, title: String, desc: String, in container: ModelContainer
    ) throws {
        let generation = UUID()
        let context = ModelContext(container)
        context.insert(CachedProgramme(
            channelTvgID: id, title: title, desc: desc, start: EPGReadOrderFixture.at(-10),
            stop: EPGReadOrderFixture.at(50), sourceID: storeID, generation: generation
        ))
        try context.save()
        try ReadOrderStoreEdits.setMarker(generation, of: storeID, in: container)
    }

    private struct Lane {
        let channel: ResolvedChannel
        let programme: GridProgramme
        let external: UUID
    }

    private func externalLane(_ fx: EPGReadOrderFixture, _ store: ProgrammeStore) async throws -> Lane {
        let external = try await fx.addSource(sortIndex: 0)
        try ReadOrderStoreEdits.swapRaw(fx.playlist, [Show("zz", "Füll", from: -10, to: 50)], in: fx.container)
        try Self.swapWithDescription(external, id: "e", title: "Extern", desc: "Text", in: fx.container)
        let lookup = try fx.lookup("e")
        let grid = try await store.programmes(lookups: [lookup], sourceID: fx.playlist, window: fx.window(-60, 120), resolvingAt: t0)
        return Lane(channel: try #require(grid.channels[lookup]), programme: try #require(grid.lanes[lookup]?.first), external: external)
    }

    // MARK: Beschreibung (ResolvedChannel)

    /// Offen: Der Text kommt mit der Lesefassung; wird die Quelle abgeschaltet, kommt kein Text und die neue
    /// Fassung ohne den Bestand.
    @Test func aDescriptionIsOnlyReadFromAStoreInTheVersion() async throws {
        let fx = try EPGReadOrderFixture()
        let store = await fx.store(gateOpen: true)
        let lane = try await externalLane(fx, store)
        let (channel, programme, external) = (lane.channel, lane.programme, lane.external)

        let before = try await store.programmeDescriptionRead(channel: channel, programme: programme, sourceID: fx.playlist)
        #expect(before.description == "Text")
        #expect(before.version.stores.contains { $0.storeID == external })

        try await fx.setEnabled(external, false)
        let after = try await store.programmeDescriptionRead(channel: channel, programme: programme, sourceID: fx.playlist)
        #expect(after.description == nil, "abgeschaltete Quelle: kein Text, auch wenn ihr Marker bleibt")
        #expect(!after.version.stores.contains { $0.storeID == external })
        #expect(try await store.programmeDescription(channel: channel, programme: programme, sourceID: fx.playlist) == nil)
    }

    /// Ein Umschwenk des Bestands zwischen Textabfrage und Nachprüfung: Die alte Antwort besteht die
    /// Nachprüfung nicht; gelesen wird erneut, mit dem neuen Marker (zwei Versuche).
    @Test func aSwapBetweenTextQueryAndRecheckIsReadAgain() async throws {
        let fx = try EPGReadOrderFixture()
        let store = await fx.store(gateOpen: true)
        let lane = try await externalLane(fx, store)
        let (channel, programme, external) = (lane.channel, lane.programme, lane.external)
        await store.setAfterScopedReadForTesting(OneShot.hook { [container = fx.container] in
            try Self.swapWithDescription(external, id: "e", title: "Extern", desc: "Neuer Text", in: container)
        })
        await store.resetReadCountersForTesting()

        let read = try await store.programmeDescriptionRead(channel: channel, programme: programme, sourceID: fx.playlist)

        #expect(read.description == "Neuer Text")
        #expect(await store.readAttemptCount == 2)
    }

    /// Geschlossen bleibt es exakt: zwei Markerabfragen und eine Textabfrage, Text wie bisher.
    @Test func theClosedGateKeepsTwoMarkerQueriesAndOneTextQuery() async throws {
        let fx = try EPGReadOrderFixture()
        let store = await fx.store(gateOpen: false)
        try Self.swapWithDescription(fx.playlist, id: "e", title: "Eigen", desc: "Eigener Text", in: fx.container)
        let lookup = try fx.lookup("e")
        let grid = try await store.programmes(lookups: [lookup], sourceID: fx.playlist, window: fx.window(-60, 120), resolvingAt: t0)
        await store.resetReadCountersForTesting()

        let read = try await store.programmeDescriptionRead(
            channel: try #require(grid.channels[lookup]), programme: try #require(grid.lanes[lookup]?.first), sourceID: fx.playlist
        )

        #expect(read.description == "Eigener Text")
        #expect(await store.readQueryCount == 3, "Marker vorher, Text, Marker nachher")
    }

    // MARK: Fenster-Zwischenspeicher (ShiftedWindowReader)

    /// Ein leeres Fenster eines Bestands wird im Mehrbestandsweg nicht für die nächste Spur behalten: Zwei
    /// Spuren mit gleicher Kennung und gleichem Versatz, dazwischen wird die Kennung des strengen Bestands
    /// umbenannt (kein Markerwechsel); die fremde Zeile hält die Vorprobe auf „ja". Eine Spur findet die Sendung.
    @Test func anEmptyWindowIsNotKeptForTheNextLane() async throws {
        let fx = try EPGReadOrderFixture()
        let external = try await fx.addSource(sortIndex: 0)
        let foreign = try await fx.addSource(sortIndex: 5, enabled: false)
        try ReadOrderStoreEdits.swapRaw(fx.playlist, [Show("zz", "Füll", from: -10, to: 50)], in: fx.container)
        try ReadOrderStoreEdits.swapRaw(external, [Show("ABC", "Gestern", from: -500, to: -400)], in: fx.container)
        try ReadOrderStoreEdits.swapRaw(foreign, [Show("abc", "Fremd", from: -500, to: -400)], in: fx.container)
        let store = await fx.store(gateOpen: true)
        await store.setBetweenPageLookupsForTesting(OneShot.hook { [container = fx.container] in
            let context = ModelContext(container)
            let rows = try context.fetch(FetchDescriptor<CachedProgramme>(predicate: #Predicate { $0.channelTvgID == "ABC" }))
            for row in rows { row.channelTvgID = "abc" }
            try context.save()
        })
        let lookups = [try fx.lookup("abc", name: "Eins"), try fx.lookup("abc", name: "Zwei")]

        let grid = try await store.programmes(lookups: lookups, sourceID: fx.playlist, window: fx.window(-600, -300), resolvingAt: t0)

        #expect(grid.lanes.values.filter { $0.first?.title == "Gestern" }.count == 1, "die zweite Spur sieht die Umbenennung")
        #expect(await store.readAttemptCount == 1)
    }

    /// Offen mit genau einem Bestand (eigener oder ein einzelner strenger externer): Das Fenster-Memo gilt
    /// ebenfalls nur je Spur. Zwei Spuren mit gleicher Kennung, gleichem Versatz und verschiedenen Namen;
    /// dazwischen wird umbenannt (kein Markerwechsel). Die zweite Spur findet die Sendung.
    @Test(arguments: [true, false])
    func anEmptyWindowIsNotKeptForTheNextLaneWithOneStoreAndTheGateOpen(externalOnly: Bool) async throws {
        let fx = try EPGReadOrderFixture()
        let holder: UUID
        if externalOnly {
            holder = try await fx.addSource(sortIndex: 0)
            try await fx.setProvider(fx.playlist, enabled: false)
        } else {
            holder = fx.playlist
        }
        try ReadOrderStoreEdits.swapRaw(holder, [Show("ABC", "Gestern", from: -500, to: -400)], in: fx.container)
        let store = await fx.store(gateOpen: true)
        await store.setBetweenPageLookupsForTesting(OneShot.hook { [container = fx.container] in
            let context = ModelContext(container)
            let rows = try context.fetch(FetchDescriptor<CachedProgramme>(predicate: #Predicate { $0.channelTvgID == "ABC" }))
            for row in rows { row.channelTvgID = "abc" }
            try context.save()
        })
        let lookups = [try fx.lookup("abc", name: "Eins"), try fx.lookup("abc", name: "Zwei")]

        let grid = try await store.programmes(lookups: lookups, sourceID: fx.playlist, window: fx.window(-600, -300), resolvingAt: t0)

        #expect(grid.version.stores.count == 1)
        #expect(grid.lanes.values.filter { $0.first?.title == "Gestern" }.count == 1, "die zweite Spur sieht die Umbenennung")
    }

    // MARK: Icons

    private func iconKey() -> EPGIconKey {
        EPGIconKey(sourceID: UUID(), channelID: "a", channelNames: [])
    }

    /// Eine Erfolgsmeldung mit Generation, aber ohne Fassung bestätigt weder Adresse noch Fehltreffer;
    /// mit Fassung (auch ohne Marker) bestätigt sie den Fehltreffer weiterhin.
    @Test func anIconReadWithoutAVersionIsNoAnswer() async throws {
        let key = iconKey()
        let version = EPGReadVersion(stores: [])
        let withoutVersion = EPGIconBatchReader(window: .milliseconds(5)) { keys in
            EPGIconRead(
                addresses: Dictionary(uniqueKeysWithValues: keys.map { ($0, "https://l.example/a.png") }),
                generations: [key.sourceID: UUID()], queryCount: 1
            )
        }
        #expect(await withoutVersion.answer(for: key).outcome == .noAnswer, "Adresse ohne Fassung")
        let missWithoutVersion = EPGIconBatchReader(window: .milliseconds(5)) { _ in
            EPGIconRead(addresses: [:], generations: [key.sourceID: UUID()], queryCount: 1)
        }
        #expect(await missWithoutVersion.answer(for: key).outcome == .noAnswer, "Fehltreffer ohne Fassung")
        let complete = EPGIconBatchReader(window: .milliseconds(5)) { _ in
            EPGIconRead(addresses: [:], generations: [key.sourceID: nil], queryCount: 1, versions: [key.sourceID: version])
        }
        let answer = await complete.answer(for: key)
        #expect(answer.outcome == .none && answer.version == version, "vollständige Lesung ohne Marker bestätigt")
    }
}
