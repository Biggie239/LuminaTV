import Testing
import Foundation
import SwiftData
import IPTVEPG
import IPTVModels
@testable import IPTVSync

/// **Schnappschuss, Lesefassung und Lesekosten** (B-905 PR 3, Plan §4.3, §4.6, C25).
@Suite struct ProgrammeReadVersionTests {
    typealias Show = ReadOrderShow
    let t0 = EPGReadOrderFixture.t0

    // MARK: - Wiederholung über die Fassung

    /// Die Politik vergleicht die ganze Fassung, nicht nur den eigenen Marker: Ändert sich nur ein
    /// zusätzlicher Bestand, wird trotzdem wiederholt — und das Ergebnis gehört zur stabilen Fassung.
    @Test func retryingComparesTheWholeVersion() throws {
        let own = UUID()
        let external = UUID()
        func snapshot(_ generation: UUID) -> EPGReadSnapshot {
            EPGReadSnapshot(version: EPGReadVersion(stores: [
                EPGReadStore(storeID: own, access: .ownLegacy(generation: nil)),
                EPGReadStore(storeID: external, access: .strict(generation: generation))
            ]), ownGeneration: nil)
        }
        let first = snapshot(UUID())
        let second = snapshot(UUID())
        var sequence = [first, second]
        var seen: [EPGReadSnapshot] = []

        let outcome = try ProgrammeFetch.retryingOnChange(
            readToken: { sequence.isEmpty ? second : sequence.removeFirst() },
            read: { token -> Int in
                seen.append(token)
                return seen.count
            }
        )
        #expect(seen == [first, second], "nach der Abweichung genau eine Wiederholung")
        #expect(outcome.token == second, "die Rückgabe nennt die Fassung, zu der das Ergebnis gehört")
        #expect(outcome.result == 2)
    }

    /// C25: Eine Räumregel (Leerpfad = Umschwenk auf eine leere Generation) läuft genau zwischen
    /// Lesung und Nachprüfung. Der Leser wiederholt über die Lesefassung und liefert den neuen Stand.
    @Test func c25AClearBetweenReadAndRecheckIsReadAgain() async throws {
        let fx = try EPGReadOrderFixture()
        try await fx.swap(fx.playlist, [Show("a", "Alt", from: -10, to: 50)])
        let store = await fx.store(gateOpen: true)
        let cleared = UUID()
        await store.setAfterScopedReadForTesting(OneShot.hook { [container = fx.container, playlist = fx.playlist] in
            try ReadOrderStoreEdits.setMarker(cleared, of: playlist, in: container)
        })
        await store.resetReadCountersForTesting()

        let read = try await store.nowNextRead(lookup: fx.lookup("a"), sourceID: fx.playlist, at: t0)

        #expect(read.nowNext.now == nil, "das Ergebnis gehört zum geräumten Stand, nicht zum alten")
        #expect(read.version?.stores == [EPGReadStore(storeID: fx.playlist, access: .ownLegacy(generation: cleared))])
        #expect(await store.readAttemptCount == 2)
    }

    /// Ändert sich nur die Lesereihenfolge (ein externer Bestand schwenkt um), ohne dass der eigene
    /// Marker sich bewegt, wird ebenfalls wiederholt.
    @Test func aChangedReadOrderWithoutOwnSwapIsReadAgain() async throws {
        let fx = try EPGReadOrderFixture()
        try await fx.swap(fx.playlist, [Show("a", "Eigen", from: -10, to: 50)])
        let external = try await fx.addSource(sortIndex: 0)
        let store = await fx.store(gateOpen: true)
        await store.setAfterScopedReadForTesting(OneShot.hook { [container = fx.container] in
            try ReadOrderStoreEdits.swapRaw(external, [Show("x", "Extern", from: -10, to: 50)], in: container)
        })
        await store.resetReadCountersForTesting()

        let read = try await store.nowNextRead(lookup: fx.lookup("x"), sourceID: fx.playlist, at: t0)

        #expect(read.nowNext.now?.title == "Extern")
        #expect(read.version?.stores.count == 2)
        #expect(await store.readAttemptCount == 2)
    }

    /// Schalter zu: Nur der eigene Marker zählt (wie heute). Ein Umschwenk eines externen Bestands
    /// löst keine Wiederholung aus und bleibt unsichtbar.
    @Test func withTheGateClosedOnlyTheOwnMarkerIsCompared() async throws {
        let fx = try EPGReadOrderFixture()
        try await fx.swap(fx.playlist, [Show("a", "Eigen", from: -10, to: 50)])
        let external = try await fx.addSource(sortIndex: 0)
        let store = await fx.store(gateOpen: false)
        await store.setAfterScopedReadForTesting(OneShot.hook { [container = fx.container] in
            try ReadOrderStoreEdits.swapRaw(external, [Show("x", "Extern", from: -10, to: 50)], in: container)
        })
        await store.resetReadCountersForTesting()

        let read = try await store.nowNextRead(lookup: fx.lookup("x"), sourceID: fx.playlist, at: t0)

        #expect(read.nowNext.now == nil)
        #expect(await store.readAttemptCount == 1)
        #expect(await store.readQueryCount == 3, "Marker vorher, eine Punktabfrage, Marker nachher")
    }

    // MARK: - Abfragezähler (Plan §4.6)

    /// **Lesekosten eines Versuchs mit sechs Beständen** gegen einen: Jetzt/Gleich ohne Treffer und
    /// ein volles Rasterpaket (32 Sender) ohne Treffer, Kennungen in allen Beständen gleich. Der
    /// Schnappschuss kostet offen 6 statt 2 Abfragen je Versuch. Offen bleibt die Zahl der Punktabfragen
    /// dank Vorprobe und Namenstabelle **unabhängig von der Bestandszahl** (je Sender eine Vorprobe je
    /// versuchter Kennung, je Bestand eine Namensabfrage je Seite); geschlossen ist es wörtlich der Weg
    /// von `release/2.0`.
    @Test func queryCountsScaleLinearlyWithTheStores() async throws {
        let fx = try EPGReadOrderFixture()
        let filler = [Show("zz", "Woanders", from: -10, to: 50)]
        try await fx.swap(fx.playlist, filler)
        for index in 0..<5 {
            let external = try await fx.addSource(sortIndex: index)
            try await fx.swap(external, filler)
        }
        // Rohkennung ≠ kanonische Kennung und zwei Namen: je Bestand 4 Abfragen für Jetzt/Gleich
        // (kanonisch, roh, zwei Namen), im Raster je Phase dieselben 4.
        let miss = try #require(LiveProgrammeLayout.channelLookup(
            tvgID: "Fehl.ID", name: "Kein Sender", epgName: "Auch kein Sender", shiftSeconds: 0
        ))
        let lanes = try (0..<32).map { index in
            try #require(LiveProgrammeLayout.channelLookup(
                tvgID: "Fehl.\(index)", name: "Kein Sender \(index)", epgName: "Programm \(index)", shiftSeconds: 0
            ))
        }

        let closed = try await Self.costs(fx, gateOpen: false, nowNext: miss, grid: lanes)
        let open = try await Self.costs(fx, gateOpen: true, nowNext: miss, grid: lanes)

        #expect(open.versionStores == 6)
        #expect(closed.nowNext == 2 + 4, "heute: Marker vorher und nachher plus 4 Punktabfragen")
        // Offen: Schnappschuss 6; eigener Bestand: kanonisch und roh (2), die zwei Namen über die
        // Namenstabelle (1 je Bestand = 6); Vorprobe kanonisch und roh, einmal für alle fünf zusätzlichen
        // Bestände (2).
        #expect(open.nowNext == 6 + 2 + 6 + 2)
        #expect(closed.grid == 2 + 32 * 8)
        // Raster offen: Schnappschuss 6, Namenstabelle je Bestand einmal je Seite (6), je Spur kanonisch
        // und roh im eigenen Bestand sowie die zwei Vorproben (4); Phase 2 findet alles in der Vorprobe.
        #expect(open.grid == 6 + 6 + 32 * 4)
        #expect(closed.attempts == 2 && open.attempts == 2, "je Lesung genau ein Versuch")
    }

    private struct Costs {
        var nowNext = 0
        var grid = 0
        var attempts = 0
        var versionStores = 0
    }

    private static func costs(
        _ fx: EPGReadOrderFixture, gateOpen: Bool,
        nowNext lookup: LiveProgrammeLayout.ChannelLookup, grid lanes: [LiveProgrammeLayout.ChannelLookup]
    ) async throws -> Costs {
        let store = await fx.store(gateOpen: gateOpen)
        // B-905 Stufe 2: Die Bestände entstehen über den echten Import und haben deshalb gültige
        // Kennungslisten. Dieser Test hält die Zahlen des Wegs OHNE Liste fest (Vorprobe); die Zahlen
        // mit Liste deckt `ProgrammeReadChannelListTests.queryCountsPerLageWithAndWithoutLists` ab.
        await store.setChannelListsEnabledForTesting(false)
        // Die einmalige B-599-Diagnose läuft beim ersten Aufruf; sie zählt nicht zu den Lesekosten.
        _ = try await store.nowNext(lookup: lookup, sourceID: fx.playlist, at: EPGReadOrderFixture.t0)
        var costs = Costs()
        await store.resetReadCountersForTesting()
        let read = try await store.nowNextRead(lookup: lookup, sourceID: fx.playlist, at: EPGReadOrderFixture.t0)
        #expect(read.nowNext.now == nil && read.nowNext.next == nil)
        costs.nowNext = await store.readQueryCount
        costs.versionStores = read.version?.stores.count ?? 0
        let nowNextAttempts = await store.readAttemptCount
        await store.resetReadCountersForTesting()
        let grid = try await store.programmes(
            lookups: lanes, sourceID: fx.playlist, window: fx.window(-60, 120), resolvingAt: EPGReadOrderFixture.t0
        )
        let allEmpty = grid.lanes.values.allSatisfy { $0.isEmpty }
        #expect(allEmpty)
        costs.grid = await store.readQueryCount
        costs.attempts = nowNextAttempts + (await store.readAttemptCount)
        return costs
    }
}

/// Ein Haken, der genau einmal feuert — die Wiederholung soll den neuen Stand stabil vorfinden.
final class OneShot: @unchecked Sendable {
    private let lock = NSLock()
    private var fired = false

    static func hook(_ body: @escaping @Sendable () throws -> Void) -> @Sendable () throws -> Void {
        let shot = OneShot()
        return {
            let first = shot.lock.withLock { () -> Bool in
                defer { shot.fired = true }
                return !shot.fired
            }
            if first { try body() }
        }
    }
}

/// Schreibvorgänge an einem frischen Kontext, wie sie ein anderer Aktor gleichzeitig ausführen könnte.
enum ReadOrderStoreEdits {
    /// Setzt den Programm-Marker eines Bestands (eine leere neue Generation = der Leerpfad einer Räumregel).
    static func setMarker(_ generation: UUID, of storeID: UUID, in container: ModelContainer) throws {
        let context = ModelContext(container)
        let rows = try context.fetch(FetchDescriptor<CachedSourceMeta>(predicate: #Predicate { $0.sourceID == storeID }))
        if rows.isEmpty {
            context.insert(CachedSourceMeta(
                sourceID: storeID, lastRefreshedAt: CachedSourceMeta.neverRefreshed, activeProgrammeGeneration: generation
            ))
        }
        for row in rows { row.activeProgrammeGeneration = generation }
        try context.save()
    }

    /// Ein Umschwenk in Kurzform: Zeilen unter einer neuen Generation, dann der Marker.
    static func swapRaw(_ storeID: UUID, _ shows: [ReadOrderShow], in container: ModelContainer) throws {
        let generation = UUID()
        let context = ModelContext(container)
        for show in shows {
            context.insert(CachedProgramme(
                channelTvgID: show.id, title: show.title, start: EPGReadOrderFixture.at(show.from),
                stop: EPGReadOrderFixture.at(show.to), sourceID: storeID, generation: generation
            ))
        }
        try context.save()
        try setMarker(generation, of: storeID, in: container)
    }
}
