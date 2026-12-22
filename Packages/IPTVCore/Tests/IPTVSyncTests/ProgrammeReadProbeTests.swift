import Testing
import Foundation
import SwiftData
import IPTVEPG
import IPTVModels
@testable import IPTVSync

/// **Vorprobe, Rennen innerhalb der Seite, Wiederholung und Namenstabelle** (B-905 PR 3, Plan §4.3).
@Suite struct ProgrammeReadProbeTests {
    typealias Show = ReadOrderShow
    let t0 = EPGReadOrderFixture.t0

    private func twoStoreFixture(
        own: [Show] = [], external: [Show] = []
    ) async throws -> (fx: EPGReadOrderFixture, external: UUID) {
        let fx = try EPGReadOrderFixture()
        let id = try await fx.addSource(sortIndex: 0)
        try ReadOrderStoreEdits.swapRaw(fx.playlist, [Show("zz", "Füll", from: -10, to: 50)] + own, in: fx.container)
        try ReadOrderStoreEdits.swapRaw(id, [Show("zz", "Füll", from: -10, to: 50)] + external, in: fx.container)
        return (fx, id)
    }

    /// Vorprobe „nein": Der zusätzliche Bestand wird gar nicht erst mit einer Punktabfrage gefragt.
    @Test func aNegativeProbeSavesTheAdditionalStoresPointQuery() async throws {
        let (fx, _) = try await twoStoreFixture()
        let store = await fx.store(gateOpen: true)
        await store.resetReadCountersForTesting()
        let read = try await store.nowNextRead(lookup: fx.lookup("nirgends"), sourceID: fx.playlist, at: t0)
        #expect(read.nowNext.now == nil && read.nowNext.next == nil)
        #expect(await store.readQueryCount == 6 + 1 + 1, "Schnappschuss, eigener Bestand, eine Vorprobe — keine Abfrage des externen")
    }

    /// Vorprobe „ja" beweist nichts: verwaiste Generation, fremder Bestand und Altpool machen sie „ja",
    /// ändern aber kein Ergebnis — der zusätzliche Bestand wird gefragt und bleibt leer.
    @Test func aPositiveProbeFromForeignRowsChangesNoResult() async throws {
        let (fx, external) = try await twoStoreFixture()
        let foreign = try await fx.addSource(sortIndex: 5, enabled: false)
        try ReadOrderStoreEdits.swapRaw(foreign, [Show("fremd", "Fremder Bestand", from: -10, to: 50)], in: fx.container)
        let context = ModelContext(fx.container)
        context.insert(CachedProgramme(
            channelTvgID: "verwaist", title: "Verwaiste Generation", start: EPGReadOrderFixture.at(-10),
            stop: EPGReadOrderFixture.at(50), sourceID: external, generation: UUID()
        ))
        try context.save()
        try fx.insertWithoutGeneration(Show("altpool", "Altpool", from: -10, to: 50), sourceID: nil)
        let store = await fx.store(gateOpen: true)

        for id in ["fremd", "verwaist", "altpool"] {
            await store.resetReadCountersForTesting()
            let read = try await store.nowNextRead(lookup: fx.lookup(id), sourceID: fx.playlist, at: t0)
            #expect(read.nowNext.now == nil && read.nowNext.next == nil, "\(id)")
            #expect(await store.readQueryCount == 6 + 1 + 1 + 1, "\(id): Schnappschuss, eigener, Vorprobe ja, externer")
        }
    }

    /// Im eigenen, generationslosen Bestand ist eine passende Altpool-Zeile ein ECHTER Treffer — auch
    /// mit einem zusätzlichen Bestand. „Leer" gilt nur, wenn der Altpool unsichtbar ist (eigener Marker).
    @Test func theLegacyPoolIsARealHitOnlyInAGenerationlessOwnStore() async throws {
        let fx = try EPGReadOrderFixture()
        let external = try await fx.addSource(sortIndex: 0)
        try ReadOrderStoreEdits.swapRaw(external, [Show("zz", "Füll", from: -10, to: 50)], in: fx.container)
        try fx.insertWithoutGeneration(Show("alt", "Altpool", from: -10, to: 50), sourceID: nil)
        let store = await fx.store(gateOpen: true)

        let real = try await store.nowNextRead(lookup: fx.lookup("alt"), sourceID: fx.playlist, at: t0)
        #expect(real.nowNext.now?.title == "Altpool", "eigener Bestand ohne Marker: Altpool sichtbar")

        try ReadOrderStoreEdits.swapRaw(fx.playlist, [Show("zz", "Füll", from: -10, to: 50)], in: fx.container)
        let empty = try await store.nowNextRead(lookup: fx.lookup("alt"), sourceID: fx.playlist, at: t0)
        #expect(empty.nowNext.now == nil, "eigener Marker gesetzt: Altpool unsichtbar")
    }

    /// Rastergrenze: Ein Fenster in der Vergangenheit — die einzige Sendung liegt im zusätzlichen Bestand
    /// und endet vor „jetzt", aber nach dem Fensterbeginn. Die Vorprobe darf sie nicht ablehnen.
    @Test func theGridProbeBoundaryIsTheEarlierOfNowAndWindowStart() async throws {
        let (fx, external) = try await twoStoreFixture(external: [Show("alt", "Gestern", from: -500, to: -400)])
        let store = await fx.store(gateOpen: true)
        let lookup = try fx.lookup("alt")
        let grid = try await store.programmes(lookups: [lookup], sourceID: fx.playlist, window: fx.window(-600, -300), resolvingAt: t0)
        #expect(grid.lanes[lookup]?.first?.title == "Gestern")
        #expect(grid.channels[lookup]?.store.storeID == external)
    }

    /// Fenster ganz in der Zukunft: Phase 1 und Phase 2 finden die kommende Sendung des zusätzlichen Bestands.
    @Test func aWindowEntirelyInTheFutureFindsAFutureProgramme() async throws {
        let (fx, external) = try await twoStoreFixture(external: [Show("fern", "Später", from: 600, to: 660)])
        let store = await fx.store(gateOpen: true)
        let lookup = try fx.lookup("fern")
        let grid = try await store.programmes(lookups: [lookup], sourceID: fx.playlist, window: fx.window(540, 720), resolvingAt: t0)
        #expect(grid.lanes[lookup]?.first?.title == "Später")
        #expect(grid.channels[lookup]?.store.storeID == external)
    }

    /// Versatz: Die Vorprobe fragt bei „jetzt minus Versatz". Dieselbe Kennung mit und ohne Versatz in
    /// einer Seite: Nur der Lookup mit Versatz findet die Sendung, die gespeichert vor einer Stunde lief.
    @Test func theProbeHonoursTheShiftOfEachLookup() async throws {
        let (fx, _) = try await twoStoreFixture(external: [Show("v", "Vorstunde", from: -90, to: -30)])
        let store = await fx.store(gateOpen: true)
        let plain = try fx.lookup("v")
        let shifted = try fx.lookup("v", shift: 3600)
        let read = try await store.nowNextBatch(lookups: [plain, shifted], sourceID: fx.playlist, at: t0)
        #expect(read.results[shifted]?.now?.title == "Vorstunde")
        #expect(read.results[plain]?.now == nil && read.results[plain]?.next == nil)
    }

    // MARK: - Rennen innerhalb der Seite (eigene Testnaht)

    /// Zwei Lookups derselben Seite; dazwischen schreibt `normalizeLegacyProgrammeIDs`-gleich eine Zeile von
    /// roh nach kanonisch um, der Marker bleibt unverändert. Der zweite Lookup findet den Treffer: Die
    /// Vorprobe wird nicht über die Lookups einer Seite gemerkt.
    @Test func aRenameBetweenTwoLookupsOfOnePageIsSeenByTheSecondLookup() async throws {
        let (fx, external) = try await twoStoreFixture(external: [Show("ABC", "Umbenannt", from: -10, to: 50)])
        let markerBefore = try fx.marker(of: external)
        let store = await fx.store(gateOpen: true)
        await store.setBetweenPageLookupsForTesting(OneShot.hook { [container = fx.container] in
            let context = ModelContext(container)
            let rows = try context.fetch(FetchDescriptor<CachedProgramme>(predicate: #Predicate { $0.channelTvgID == "ABC" }))
            for row in rows { row.channelTvgID = "abc" }
            try context.save()
        })
        await store.resetReadCountersForTesting()
        let lookups = [try fx.lookup("abc"), try fx.lookup("abc", shift: 60)]

        let read = try await store.nowNextBatch(lookups: lookups, sourceID: fx.playlist, at: t0)

        #expect(ProgrammeReadPathTests.hits(read.results.values) == 1, "der erste Lookup sah vor, der zweite nach der Umbenennung")
        #expect(try fx.marker(of: external) == markerBefore, "kein neuer Marker")
        #expect(await store.readAttemptCount == 1, "keine Wiederholung: die Lesefassung blieb gleich")
    }

    /// Dasselbe im Raster: Zwei Spuren derselben Seite, dazwischen die Umbenennung.
    @Test func aRenameBetweenTwoLanesOfOneGridPageIsSeenByTheSecondLane() async throws {
        let (fx, _) = try await twoStoreFixture(external: [Show("ABC", "Umbenannt", from: -10, to: 50)])
        let store = await fx.store(gateOpen: true)
        await store.setBetweenPageLookupsForTesting(OneShot.hook { [container = fx.container] in
            let context = ModelContext(container)
            let rows = try context.fetch(FetchDescriptor<CachedProgramme>(predicate: #Predicate { $0.channelTvgID == "ABC" }))
            for row in rows { row.channelTvgID = "abc" }
            try context.save()
        })
        let lookups = [try fx.lookup("abc"), try fx.lookup("abc", shift: 60)]

        let grid = try await store.programmes(lookups: lookups, sourceID: fx.playlist, window: fx.window(-60, 120), resolvingAt: t0)

        #expect(grid.lanes.values.filter { !$0.isEmpty }.count == 1)
        #expect(await store.readAttemptCount == 1)
    }

    // MARK: - Wiederholung mit frischem Seitenzustand

    /// Ein Umschwenk eines zusätzlichen Bestands zwischen Lesung und Nachprüfung: Der zweite Versuch
    /// findet die neuen Zeilen — Vorprobe und Namenstabelle des ersten Versuchs gelten nicht mehr. Geprüft
    /// werden Ergebnis und Zahl der Versuche.
    @Test func aRetryStartsWithAFreshPageState() async throws {
        let (fx, external) = try await twoStoreFixture()
        let store = await fx.store(gateOpen: true)
        await store.setAfterScopedReadForTesting(OneShot.hook { [container = fx.container] in
            try ProgrammeReadPathTests.swapRaw(external, [Show("neu", "Neu", from: -10, to: 50)], names: [("Neuer Name", "nn")],
                             extra: [Show("nn", "Über Namen", from: -10, to: 50)], in: container)
        })
        let byID = try fx.lookup("neu")
        let byName = try fx.lookup(nil, name: "Neuer Name")

        let read = try await store.nowNextBatch(lookups: [byID, byName], sourceID: fx.playlist, at: t0)

        #expect(read.results[byID]?.now?.title == "Neu")
        #expect(read.results[byName]?.now?.title == "Über Namen", "die Namenstabelle des ersten Versuchs war leer")
        #expect(await store.readAttemptCount == 2)
    }

    // MARK: - Namen

    /// Mehrdeutige Namen liefern nichts — mit einem Bestand (Abfrage je Name) wie mit mehreren (Tabelle).
    @Test func anAmbiguousNameYieldsNothing() async throws {
        for stores in [1, 2] {
            let fx = try EPGReadOrderFixture()
            try ReadOrderStoreEdits.swapRaw(fx.playlist, [Show("a1", "Eins", from: -10, to: 50), Show("a2", "Zwei", from: -10, to: 50)], in: fx.container)
            let generation = try #require(try fx.marker(of: fx.playlist))
            let context = ModelContext(fx.container)
            for id in ["a1", "a2"] {
                context.insert(CachedEPGChannelName(displayName: "Doppelt", channelTvgID: id, sourceID: fx.playlist, generation: generation))
            }
            try context.save()
            if stores == 2 {
                let external = try await fx.addSource(sortIndex: 0)
                try ReadOrderStoreEdits.swapRaw(external, [Show("zz", "Füll", from: -10, to: 50)], in: fx.container)
            }
            let store = await fx.store(gateOpen: stores == 2)
            let read = try await store.nowNextRead(lookup: fx.lookup(nil, name: "Doppelt"), sourceID: fx.playlist, at: t0)
            #expect(read.nowNext.now == nil, "\(stores) Bestände")
        }
    }

    /// Derselbe Name zeigt in zwei Beständen auf verschiedene Kennungen: Jeder Bestand löst ihn in seiner
    /// eigenen Tabelle auf. Der eigene Bestand hat nur Ferndaten (kein E2), der externe läuft — er gewinnt.
    @Test func theSameNameResolvesPerStore() async throws {
        let fx = try EPGReadOrderFixture()
        let external = try await fx.addSource(sortIndex: 0)
        try ProgrammeReadPathTests.swapRaw(fx.playlist, [Show("o1", "Eigen fern", from: 30 * 60, to: 31 * 60)], names: [("Gleich", "o1")], in: fx.container)
        try ProgrammeReadPathTests.swapRaw(external, [Show("e1", "Extern läuft", from: -10, to: 50)], names: [("Gleich", "e1")], in: fx.container)
        let store = await fx.store(gateOpen: true)
        let lookup = try fx.lookup(nil, name: "Gleich")

        let single = try await store.nowNextRead(lookup: lookup, sourceID: fx.playlist, at: t0)
        let page = try await store.nowNextBatch(lookups: [lookup], sourceID: fx.playlist, at: t0)

        #expect(single.nowNext.now?.title == "Extern läuft")
        #expect(page.results[lookup] == single.nowNext)
    }

    // MARK: - Logos

    /// Logo-Lesung nur über Namen: Mit mehreren Beständen löst eine Mengenabfrage je Bestand alle Namen auf
    /// (3 Bestände, 5 Schlüssel: 3 Namensabfragen plus eine Logo-Abfrage statt 5 Namensabfragen je Bestand);
    /// mit einem Bestand bleibt es bei der Abfrage je Name (wie B-904).
    @Test func iconNamesAreResolvedInOneQueryPerStoreWithSeveralStores() async throws {
        let fx = try EPGReadOrderFixture()
        let ids = (0..<5).map { "x\($0)" }
        let channels = ids.map { EPGIconChannel(id: $0, names: ["Name \($0)"], icon: "https://logo.example/\($0).png") }
        try await fx.swap(fx.playlist, feed: EPGReadOrderFixture.feed(channels: [EPGIconChannel(id: "zz", names: ["Füll"], icon: nil)]))
        let first = try await fx.addSource(sortIndex: 0)
        let second = try await fx.addSource(sortIndex: 1)
        try await fx.swap(first, feed: EPGReadOrderFixture.feed(channels: [EPGIconChannel(id: "zz", names: ["Füll"], icon: nil)]))
        // Die Namenstabelle enthält nur Sender mit Sendungen (Bekannte Grenze der Logo-Lesung).
        let shows = ids.map { Show($0, "Sendung \($0)", from: -10, to: 50) }
        try await fx.swap(second, feed: EPGReadOrderFixture.feed(channels: channels, shows: shows))
        let keys = try ids.map { try fx.lookup(nil, name: "Name \($0)").iconKey(sourceID: fx.playlist) }

        let several = try await fx.store(gateOpen: true).channelIcons(keys: keys)
        #expect(several.addresses.count == 5)
        #expect(several.queryCount == 3 + 1, "je Bestand eine Namensabfrage, eine Logo-Abfrage im letzten")

        try await fx.setEnabled(first, false)
        try await fx.setEnabled(second, false)
        let single = try await fx.store(gateOpen: true).channelIcons(keys: keys)
        #expect(single.addresses.isEmpty)
        #expect(single.queryCount == 5, "ein Bestand: eine Abfrage je Name, wie B-904")
    }
}
