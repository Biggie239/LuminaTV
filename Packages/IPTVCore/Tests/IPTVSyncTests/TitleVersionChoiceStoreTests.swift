import Testing
import Foundation
import SwiftData
import IPTVModels
@testable import IPTVSync

/// B-908 P3: die gemerkte Fassung (lokal, je Gerät und Titel).
@Suite struct TitleVersionChoiceStoreTests {
    private static func t(_ seconds: TimeInterval) -> Date { Date(timeIntervalSince1970: 1_000_000 + seconds) }

    /// Plan §21.2: Zwei schnelle Wahlen können das Tor vertauscht erreichen. Der Zeitpunkt kommt vom
    /// Aufrufer; die ältere Wahl, die später eintrifft, ändert nichts.
    @Test func vertauschteAnkunftZweierWahlenBehaeltDieJuengere() async throws {
        try await TitleGroupingReadGate.$testOverride.withValue(true) {
            let world = try TitleWorld()
            let store = TitleVersionChoiceStore.make(modelContainer: world.container)
            try await store.remember(scope: world.scope, anchor: .stream("neu"), chosenAt: Self.t(20))
            try await store.remember(scope: world.scope, anchor: .stream("alt"), chosenAt: Self.t(10))
            let kept = try #require(try await store.choice(scope: world.scope))
            #expect(kept.anchor == .stream("neu"))
            #expect(kept.chosenAt == Self.t(20), "der Zeitpunkt der älteren Wahl überschreibt nichts")
            try await store.remember(scope: world.scope, anchor: .stream("neu"), chosenAt: Self.t(20))
            try await store.remember(scope: world.scope, anchor: .stream("noch-neuer"), chosenAt: Self.t(30))
            #expect(try await store.choice(scope: world.scope)?.anchor == .stream("noch-neuer"))
            #expect(try ModelContext(world.container).fetchCount(FetchDescriptor<TitleVersionChoice>()) == 1)
        }
    }

    @Test func merktDieFassungUndUeberschreibtDenAltenWertDerselbenKennung() async throws {
        try await TitleGroupingReadGate.$testOverride.withValue(true) {
            let world = try TitleWorld()
            let store = TitleVersionChoiceStore.make(modelContainer: world.container)
            try await store.remember(scope: world.scope, anchor: .stream("a"), chosenAt: Self.t(1))
            try await store.remember(scope: world.scope, anchor: .stream("b"), chosenAt: Self.t(2))
            #expect(try await store.choice(scope: world.scope)?.anchor == .stream("b"))
            let rows = try ModelContext(world.container).fetch(FetchDescriptor<TitleVersionChoice>())
            #expect(rows.count == 1, "eine Zeile je (Quelle, Art, Kennung), letzter Schreiber gewinnt")
        }
    }

    @Test func m3uSerieMerktGruppeUndSerienschluessel() async throws {
        try await TitleGroupingReadGate.$testOverride.withValue(true) {
            let world = try TitleWorld()
            let store = TitleVersionChoiceStore.make(modelContainer: world.container)
            try await store.remember(scope: world.scope(.series), anchor: .series(seriesKey: "s", groupTitle: ""), chosenAt: Self.t(1))
            #expect(try await store.choice(scope: world.scope(.series))?.anchor == .series(seriesKey: "s", groupTitle: nil))
            #expect(try await store.choice(scope: world.scope) == nil, "andere Art, andere Zeile")
        }
    }

    @Test func leereKennungUndLiveWerdenNieGemerkt() async throws {
        try await TitleGroupingReadGate.$testOverride.withValue(true) {
            let world = try TitleWorld()
            let store = TitleVersionChoiceStore.make(modelContainer: world.container)
            let empty = TitleVersionLookup.Scope(sourceID: world.source, kind: .vod, titleKey: "")
            let live = TitleVersionLookup.Scope(sourceID: world.source, kind: .live, titleKey: "t:1")
            try await store.remember(scope: empty, anchor: .stream("a"), chosenAt: Self.t(1))
            try await store.remember(scope: live, anchor: .stream("a"), chosenAt: Self.t(1))
            #expect(try ModelContext(world.container).fetchCount(FetchDescriptor<TitleVersionChoice>()) == 0)
        }
    }

    @Test func geloeschteQuelleBekommtKeineZeile() async throws {
        try await TitleGroupingReadGate.$testOverride.withValue(true) {
            let world = try TitleWorld()
            let store = TitleVersionChoiceStore.make(modelContainer: world.container)
            await #expect {
                try await store.remember(
                    scope: TitleVersionLookup.Scope(sourceID: UUID(), kind: .vod, titleKey: "t:1"), anchor: .stream("a"),
                    chosenAt: Self.t(1)
                )
            } throws: { error in
                if case ImportError.sourceRemoved = error { return true }
                return false
            }
            #expect(try ModelContext(world.container).fetchCount(FetchDescriptor<TitleVersionChoice>()) == 0)
        }
    }

    /// M1 (Plan §28.8): Ist das Lese-Tor zu, schreibt der Schreiber nichts — auch ohne Fehler.
    @Test func toreZuSchreibtNichts() async throws {
        let world = try TitleWorld()
        let store = TitleVersionChoiceStore.make(modelContainer: world.container)
        try await TitleGroupingReadGate.$testOverride.withValue(false) {
            try await store.remember(scope: world.scope, anchor: .stream("a"), chosenAt: Self.t(1))
        }
        #expect(try ModelContext(world.container).fetchCount(FetchDescriptor<TitleVersionChoice>()) == 0)
    }

    /// M3: Trifft ein Schreibauftrag während eines Resets ein, entsteht keine Zeile.
    @Test func schreibenWaehrendEinesResetsErgibtKeineZeile() async throws {
        let world = try TitleWorld()
        let store = TitleVersionChoiceStore.make(modelContainer: world.container)
        let gate = ActivityQuiesce()
        gate.engage()
        try await TitleGroupingReadGate.$testOverride.withValue(true) {
            await ActivityQuiesce.$current.withValue(gate) {
                await #expect(throws: ActivityQuiesced.self) {
                    try await store.remember(scope: world.scope, anchor: .stream("a"), chosenAt: Self.t(1))
                }
            }
        }
        #expect(try ModelContext(world.container).fetchCount(FetchDescriptor<TitleVersionChoice>()) == 0)
    }

    /// A4 (Plan §28.17): Das Tor wird auch im exklusiven Schreibabschnitt gegen die Generation der Entstehung
    /// geprüft. Ein Auftrag, der unter einer älteren Öffnung entstand, schreibt nach zu→auf nichts mehr — gleich,
    /// ob er schon am Tor der Quelle wartet oder noch nicht dort ist. (Der Debug-Öffner ist die einzige Naht, die
    /// Zustand **und** Generation ändert; er gibt es nur in Debug-Builds.) Die Gegenprobe zeigt, dass ein Auftrag
    /// der jetzigen Öffnung schreibt.
    #if DEBUG
    @Test func auftragAusAelstererOeffnungSchreibtNachUmschaltenNicht() async throws {
        let world = try TitleWorld()
        let store = TitleVersionChoiceStore.make(modelContainer: world.container)
        TitleGroupingReadGate.setDebugOverride(true)
        defer { TitleGroupingReadGate.setDebugOverride(nil) }
        let before = TitleGroupingReadGate.snapshot
        #expect(before.isOpen)
        TitleGroupingReadGate.setDebugOverride(false)
        TitleGroupingReadGate.setDebugOverride(true)
        let after = TitleGroupingReadGate.snapshot
        #expect(after.isOpen && after.generation != before.generation)
        try await store.remember(scope: world.scope, anchor: .stream("alt"), chosenAt: Self.t(1), origin: before)
        #expect(try ModelContext(world.container).fetchCount(FetchDescriptor<TitleVersionChoice>()) == 0)
        try await store.remember(scope: world.scope, anchor: .stream("neu"), chosenAt: Self.t(2), origin: after)
        #expect(try await store.choice(scope: world.scope)?.anchor == .stream("neu"))
    }
    #endif

    @Test func zuruecksetzenRaeumtDieTabelle() throws {
        let world = try TitleWorld()
        let context = ModelContext(world.container)
        context.insert(TitleVersionChoice(sourceID: world.source, kind: .vod, titleKey: "t:1", anchorStreamID: "a"))
        try context.save()
        try AppResetLocalCoverage.deleteCatalog(in: context)
        try context.save()
        #expect(try ModelContext(world.container).fetchCount(FetchDescriptor<TitleVersionChoice>()) == 0)
        #expect(try AppResetLocalCoverage.remainingCatalogCount(in: ModelContext(world.container)) == 0)
    }
}
