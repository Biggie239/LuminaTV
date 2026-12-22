import Testing
import Foundation
import IPTVModels
@testable import IPTVSync

/// B-908 P5d-1 (Plan §29.29.4, SL1 bis SL6; Befund N4): das Fach des Folgenstands und sein Stempel.
@Suite struct TitleEpisodeSlotTests {
    private let source = UUID()

    private func stamp(
        entry: TitleEntryRef? = nil, revision: Int = 0, catalog: Int = 0, gate: Int = 0, listEpoch: Int = 0,
        hidden: Set<HiddenGroupKey> = [], loadRun: Int = 0
    ) -> TitleEpisodeStamp {
        TitleEpisodeStamp(
            deck: TitleDeckStamp(
                entry: entry ?? .series(sourceID: source, streamID: "P1"), revision: revision, catalogEpoch: catalog,
                gateGeneration: gate
            ),
            listEpoch: listEpoch, hiddenGroups: hidden, loadRun: loadRun
        )
    }

    private func key(_ group: String?) -> HiddenGroupKey {
        HiddenGroupKey(sourceID: source, kind: .series, groupTitle: group)
    }

    private func reading() -> TitleEpisodeStandReading {
        TitleEpisodeStandReading(
            foreign: [EpisodeNumbering(season: 1, episode: 2)!: TitleEpisodeStand(
                streamID: "x", positionSeconds: 300, durationSeconds: 1200,
                updatedAt: Date(timeIntervalSince1970: 1_000_000), finished: false
            )],
            withheld: ["w"]
        )
    }

    /// `finish` verändert den Wert; im `#expect` darf nichts mutiert werden, daher dieser Umweg.
    private func write(
        _ slot: inout TitleEpisodeSlot, _ run: Int, _ now: TitleEpisodeStamp, _ result: TitleEpisodeStandReading?,
        cancelled: Bool = false
    ) -> Bool {
        slot.finish(run: run, now: now, result: result, isCancelled: cancelled)
    }

    @Test func sl1BeginZaehltHochLeertUndMachtUnerledigt() {
        var slot = TitleEpisodeSlot()
        let first = slot.begin(stamp())
        #expect(first == 1)
        #expect(write(&slot, first, stamp(), reading()))
        #expect(slot.reading(now: stamp()) == reading() && slot.isSettled(now: stamp()))
        let second = slot.begin(stamp())
        #expect(second == first + 1)
        #expect(slot.reading(now: stamp()) == nil && !slot.isSettled(now: stamp()), "begin leert und ist nicht erledigt")
    }

    @Test func sl2FinishNurFuerDenJuengstenLauf() {
        var slot = TitleEpisodeSlot()
        let old = slot.begin(stamp())
        let young = slot.begin(stamp())
        #expect(!write(&slot, old, stamp(), reading()))
        #expect(!write(&slot, old, stamp(), nil), "auch ein alter Fehler erledigt nichts")
        #expect(!slot.isSettled(now: stamp()) && slot.reading(now: stamp()) == nil)
        #expect(write(&slot, young, stamp(), .own))
        #expect(slot.isSettled(now: stamp()) && slot.reading(now: stamp()) == .own)
    }

    /// Mit genau einem verschiedenen Stempelfeld wird das Ergebnis verworfen (Rot: Feld aus dem Vergleich genommen).
    private func expectDiscarded(base: TitleEpisodeStamp, changed: TitleEpisodeStamp, _ field: String) {
        #expect(changed != base, "\(field): der Stempel unterscheidet sich")
        var slot = TitleEpisodeSlot()
        let run = slot.begin(base)
        #expect(!write(&slot, run, changed, reading()), "\(field): verworfen")
        #expect(!slot.isSettled(now: base) && slot.reading(now: base) == nil, "\(field): nichts im Fach")
        #expect(write(&slot, run, base, reading()), "\(field): unter dem eigenen Stempel gilt das Ergebnis")
        #expect(slot.reading(now: changed) == nil && !slot.isSettled(now: changed), "\(field): unter neuem Stempel synchron weg")
    }

    @Test func sl3aEinstiegWechseltDasErgebnisWirdVerworfen() {
        expectDiscarded(
            base: stamp(hidden: [key("Filme")]),
            changed: stamp(entry: .series(sourceID: source, streamID: "P2"), hidden: [key("Filme")]), "Einstieg"
        )
    }

    @Test func sl3bSperrrevisionSteigtDasErgebnisWirdVerworfen() {
        expectDiscarded(base: stamp(hidden: [key("Filme")]), changed: stamp(revision: 1, hidden: [key("Filme")]), "Sperrrevision")
    }

    @Test func sl3cKatalogzaehlerSteigtDasErgebnisWirdVerworfen() {
        expectDiscarded(base: stamp(hidden: [key("Filme")]), changed: stamp(catalog: 1, hidden: [key("Filme")]), "Katalogzähler")
    }

    @Test func sl3dTorGenerationSteigtDasErgebnisWirdVerworfen() {
        expectDiscarded(base: stamp(hidden: [key("Filme")]), changed: stamp(gate: 1, hidden: [key("Filme")]), "Tor-Generation")
    }

    @Test func sl3eListengenerationSteigtDasErgebnisWirdVerworfen() {
        expectDiscarded(base: stamp(hidden: [key("Filme")]), changed: stamp(listEpoch: 1, hidden: [key("Filme")]), "Listengeneration")
    }

    @Test func sl3fAusblendungKommtHinzuDasErgebnisWirdVerworfen() {
        expectDiscarded(
            base: stamp(hidden: [key("Filme")]), changed: stamp(hidden: [key("Filme"), key("Kinder")]), "Ausblendung hinzu"
        )
        expectDiscarded(base: stamp(hidden: [key("Filme")]), changed: stamp(hidden: []), "Ausblendung entfällt")
        expectDiscarded(base: stamp(hidden: [key("Filme")]), changed: stamp(hidden: [key("Kinder")]), "Ausblendung getauscht")
    }

    @Test func sl3gAusblendungOhneGruppeZaehltAlsEigenerSchluessel() {
        expectDiscarded(base: stamp(hidden: [key("Filme")]), changed: stamp(hidden: [key("Filme"), key(nil)]), "„Ohne Gruppe“ hinzu")
        expectDiscarded(base: stamp(hidden: []), changed: stamp(hidden: [key(nil)]), "nur „Ohne Gruppe“")
    }

    @Test func sl3hLadelaufWechseltDasErgebnisWirdVerworfen() {
        expectDiscarded(base: stamp(hidden: [key("Filme")]), changed: stamp(hidden: [key("Filme")], loadRun: 1), "Ladelauf")
    }

    @Test func sl3OhneGruppeIstEinEigenerEintragUndDieReihenfolgeSpieltKeineRolle() {
        #expect(stamp(hidden: [key(nil)]) != stamp(hidden: []), "„Ohne Gruppe“ zählt als Ausblendung")
        #expect(stamp(hidden: [key(nil)]) != stamp(hidden: [key("")]), "kein Gruppentitel ist nicht dasselbe wie der leere")
        #expect(stamp(hidden: [key("A"), key(nil), key("B")]) == stamp(hidden: [key("B"), key("A"), key(nil)]))
        #expect(stamp(hidden: [key("A")]).hashValue == stamp(hidden: [key("A")]).hashValue)
    }

    @Test func sl4AbgebrochenIstNieErledigt() {
        var slot = TitleEpisodeSlot()
        let run = slot.begin(stamp())
        #expect(!write(&slot, run, stamp(), reading(), cancelled: true))
        #expect(!slot.isSettled(now: stamp()) && slot.reading(now: stamp()) == nil)
    }

    @Test func sl5FehlerIstErledigtOhneWert() {
        var slot = TitleEpisodeSlot()
        let run = slot.begin(stamp())
        #expect(write(&slot, run, stamp(), nil))
        #expect(slot.isSettled(now: stamp()) && slot.reading(now: stamp()) == nil)
    }

    @Test func sl6LesungUnterAnderemStempelLiefertNichts() {
        var slot = TitleEpisodeSlot()
        let run = slot.begin(stamp())
        #expect(write(&slot, run, stamp(), reading()))
        for other in [
            stamp(revision: 1), stamp(catalog: 1), stamp(gate: 1), stamp(listEpoch: 1), stamp(hidden: [key(nil)]), stamp(loadRun: 1)
        ] {
            #expect(slot.reading(now: other) == nil && !slot.isSettled(now: other))
        }
        #expect(slot.reading(now: stamp()) == reading(), "unter dem eigenen Stempel steht sie")
    }

    @Test func lesungOwnIstLeerUndWithheldAendertDenEigenenStandNicht() {
        #expect(TitleEpisodeStandReading.own.isOwn)
        #expect(TitleEpisodeStandReading(foreign: [:], withheld: ["a"]).isOwn, "ohne fremden Stand gilt der eigene")
        #expect(!reading().isOwn)
    }
}
