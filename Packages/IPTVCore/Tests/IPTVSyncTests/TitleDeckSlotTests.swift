import Testing
import Foundation
import IPTVModels
@testable import IPTVSync

/// B-908 P4a-2 (Plan §24.5): das Fach für das Deck einer Detailseite. P1 bis P4 und die Fälle zu B3.
@Suite struct TitleDeckSlotTests {
    private let source = UUID()

    private func stamp(
        _ stream: String = "a", revision: Int = 0, epoch: Int = 0, gate: Int = 0
    ) -> TitleDeckStamp {
        TitleDeckStamp(
            entry: .film(sourceID: source, streamID: stream), revision: revision, catalogEpoch: epoch, gateGeneration: gate
        )
    }

    private func deck(_ stream: String = "a") -> TitleVersionDeck {
        let rows = ["a", "b"].map {
            CachedChannelSnapshot(streamID: $0, name: "Film \($0)", kind: .vod, sourceID: source)
        }
        return TitleVersionDeck(
            entry: .film(sourceID: source, streamID: stream),
            scope: TitleVersionLookup.Scope(sourceID: source, kind: .vod, titleKey: "t:1"), generation: nil,
            versions: rows
        )
    }

    /// `finish` verändert den Wert; im `#expect` darf nichts mutiert werden, daher dieser Umweg.
    private func write(
        _ slot: inout TitleDeckSlot, _ run: Int, _ now: TitleDeckStamp, _ result: TitleVersionDeckResult?,
        cancelled: Bool
    ) -> Bool {
        slot.finish(run: run, now: now, result: result, isCancelled: cancelled)
    }

    // MARK: - P1: begin leert und zählt

    @Test func p1BeginZaehltHochUndLeertDasFach() {
        var slot = TitleDeckSlot()
        #expect(slot.run == 0)
        let first = slot.begin(stamp())
        #expect(first == 1)
        #expect(write(&slot, first, stamp(), .deck(deck()), cancelled: false))
        #expect(slot.deck(now: stamp()) != nil)
        let second = slot.begin(stamp())
        #expect(second == 2)
        #expect(slot.deck(now: stamp()) == nil, "begin leert das Fach, auch unter demselben Stempel")
    }

    // MARK: - P2: ein älterer Lauf nach einem jüngeren

    @Test func p2AelterErfolgNachJuengeremLaufSchreibtNichts() {
        var slot = TitleDeckSlot()
        let old = slot.begin(stamp())
        let young = slot.begin(stamp())
        #expect(!write(&slot, old, stamp(), .deck(deck()), cancelled: false))
        #expect(slot.deck(now: stamp()) == nil)
        #expect(write(&slot, young, stamp(), .deck(deck()), cancelled: false))
        #expect(slot.deck(now: stamp()) != nil)
    }

    @Test func p2AelterFehlerOderErfolgNachJuengeremErfolgLaesstDasDeckStehen() {
        var slot = TitleDeckSlot()
        let old = slot.begin(stamp())
        let young = slot.begin(stamp())
        #expect(write(&slot, young, stamp(), .deck(deck()), cancelled: false))
        #expect(!write(&slot, old, stamp(), nil, cancelled: false))
        #expect(!write(&slot, old, stamp(), .ungrouped, cancelled: false))
        #expect(!write(&slot, old, stamp(), .deck(deck()), cancelled: false))
        #expect(slot.deck(now: stamp()) != nil, "keine Nachzügler räumen oder überschreiben das Fach")
    }

    @Test func abbruchSchreibtNichts() {
        var slot = TitleDeckSlot()
        let run = slot.begin(stamp())
        #expect(!write(&slot, run, stamp(), .deck(deck()), cancelled: true))
        #expect(slot.deck(now: stamp()) == nil)
    }

    // MARK: - P3: deck(now:) unter anderem Stempel

    @Test func p3DeckIstLeerBeiAnderemSperrKatalogzaehlerOderEinstieg() {
        var slot = TitleDeckSlot()
        let run = slot.begin(stamp())
        _ = write(&slot, run, stamp(), .deck(deck()), cancelled: false)
        #expect(slot.deck(now: stamp()) != nil)
        #expect(slot.deck(now: stamp(revision: 1)) == nil, "Sperrzähler gestiegen")
        #expect(slot.deck(now: stamp(epoch: 1)) == nil, "Katalogzähler gestiegen")
        #expect(slot.deck(now: stamp("b")) == nil, "anderer Einstieg")
        #expect(slot.deck(now: stamp(gate: 1)) == nil, "Debug-Tor umgeschaltet (Generation gestiegen)")
        #expect(slot.deck(now: stamp()) != nil, "Der Fachinhalt bleibt unter dem eigenen Stempel gleich")
    }

    // MARK: - P4: kein Deck-Ergebnis hält nichts

    @Test func p4KeinDeckErgebnisHaeltNichts() {
        var slot = TitleDeckSlot()
        for result in [nil, TitleVersionDeckResult.ungrouped, .entryExcluded] {
            let run = slot.begin(stamp())
            #expect(!write(&slot, run, stamp(), result, cancelled: false))
            #expect(slot.deck(now: stamp()) == nil, "Lesefehler und leere Antworten sind nie eine Freigabe")
        }
    }

    @Test func einDeckFuerEinenAnderenEinstiegWirdNichtGehalten() {
        var slot = TitleDeckSlot()
        let run = slot.begin(stamp("a"))
        #expect(!write(&slot, run, stamp("a"), .deck(deck("b")), cancelled: false))
        #expect(slot.deck(now: stamp("a")) == nil)
    }

    // MARK: - B3: alter Erfolg zwischen Stempeländerung und nächstem begin

    @Test func b3AlterErfolgNachStempelaenderungVorDemNaechstenBeginSchreibtNichts() {
        var slot = TitleDeckSlot()
        let run = slot.begin(stamp())
        // Der Sperrzähler steigt; die Ersatz-Task hat noch nicht begonnen (kein zweites `begin`).
        let changed = stamp(revision: 1)
        #expect(!write(&slot, run, changed, .deck(deck()), cancelled: false))
        #expect(slot.deck(now: changed) == nil)
        #expect(slot.deck(now: stamp()) == nil, "auch unter dem alten Stempel hält das Fach nichts")
    }

    @Test func b3StempelKehrtNichtZurueckAberEinNeuerLaufUnterGleichemStempelIstEinNeuerLauf() {
        var slot = TitleDeckSlot()
        let first = slot.begin(stamp())
        let second = slot.begin(stamp())
        #expect(first != second)
        #expect(!write(&slot, first, stamp(), .deck(deck()), cancelled: false),
                "gleicher Stempel genügt nicht: die Laufnummer entscheidet zuerst")
    }

    /// Das Tor schließt bei angehaltenem Leser vor dem nächsten `begin` — der Rücklauf speichert nichts,
    /// auch nicht nach zu→auf (die Generation ist nur gestiegen, nie zurückgekehrt).
    @Test func torSchliesstVorDemNaechstenBeginDerRuecklaufSpeichertNichts() {
        var slot = TitleDeckSlot()
        let run = slot.begin(stamp())
        #expect(!write(&slot, run, stamp(gate: 1), .deck(deck()), cancelled: false), "Tor zu: Generation gestiegen")
        #expect(!write(&slot, run, stamp(gate: 2), .deck(deck()), cancelled: false), "zu→auf: weitere Generation")
        #expect(slot.deck(now: stamp(gate: 2)) == nil)
        #expect(slot.deck(now: stamp()) == nil)
    }
}
