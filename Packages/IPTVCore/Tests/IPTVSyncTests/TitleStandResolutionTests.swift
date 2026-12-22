import Testing
import Foundation
import IPTVModels
@testable import IPTVSync

/// B-908 P4b (Plan §25.6): die reinen Entscheidungen D1 bis D6 (Sprung, Rückfall, Anzeige) und das Fach S1 bis S5.
@Suite struct TitleStandResolutionTests {
    private let source = UUID()

    private func snapshot(
        _ stream: String, position: Double = 2400, duration: Double = 6000, finished: Bool = false
    ) -> WatchProgressSnapshot {
        WatchProgressSnapshot(
            streamID: stream, sourceID: source, kind: .vod, positionSeconds: position, durationSeconds: duration,
            updatedAt: Date(timeIntervalSince1970: 1_000_000), finished: finished, displayTitle: nil, episodeSeriesTitle: nil, containerExtension: nil
        )
    }

    private func foreign(_ position: Double = 2400, duration: Double = 6000) -> TitleStandReading {
        TitleStandReading(title: .foreign(snapshot("b", position: position, duration: duration)), ownSnapshot: snapshot("a", position: 300))
    }

    // MARK: - D1 bis D6: Sprung und Rückfall

    @Test func d1EigenerStandUndGesehenSpringenNie() {
        #expect(TitleStandResolution.start(.own, playingStreamID: "a", targetDuration: 6000) == .baseRead)
        let seen = TitleStandReading(title: .seen, ownSnapshot: snapshot("a"))
        #expect(TitleStandResolution.start(seen, playingStreamID: "a", targetDuration: 6000) == .noResume)
    }

    @Test func d2GleicheLaengeSpringtAufDieUhrzeit() {
        #expect(TitleStandResolution.start(foreign(), playingStreamID: "a", targetDuration: 6300) == .jump(seconds: 2400))
    }

    @Test func d3LaengeUm10ProzentUndMehrAbweichendFaelltAufEigenenStandZurueck() {
        let own = snapshot("a", position: 300)
        // B-908 P5e (K13, D5): bekannte Zieldauer und Position vor dem Ende liefern `.offer` mit eigenem Stand.
        #expect(TitleStandResolution.start(foreign(), playingStreamID: "a", targetDuration: 7000) == .offer(own: own, atSeconds: 2400))
        #expect(TitleStandResolution.start(foreign(), playingStreamID: "a", targetDuration: 5000) == .offer(own: own, atSeconds: 2400))
        // Position am oder hinter dem Zielende liefert kein Angebot, nur den eigenen Stand.
        #expect(TitleStandResolution.start(foreign(), playingStreamID: "a", targetDuration: 2400) == .ownStand(own))
        #expect(TitleStandResolution.start(foreign(), playingStreamID: "a", targetDuration: 2000) == .ownStand(own))
    }

    @Test func d4UnbekannteZieldauerSpringtNie() {
        let own = snapshot("a", position: 300)
        for unknown in [nil, 0, .nan, .infinity, -5] as [Double?] {
            #expect(TitleStandResolution.start(foreign(), playingStreamID: "a", targetDuration: unknown) == .ownStand(own))
        }
    }

    @Test func d5PositionAmOderHinterDemZielendeSpringtNie() {
        let own = snapshot("a", position: 300)
        // Fremde Fassung mit 6000 s und Stand bei 5600 s; die Ziele liegen innerhalb von 10 %.
        let reading = foreign(5_600)
        #expect(TitleStandResolution.start(reading, playingStreamID: "a", targetDuration: 5_500) == .ownStand(own), "hinter dem Ende")
        #expect(TitleStandResolution.start(reading, playingStreamID: "a", targetDuration: 5_600) == .ownStand(own), "am Ende")
        #expect(TitleStandResolution.start(reading, playingStreamID: "a", targetDuration: 6_000) == .jump(seconds: 5_600))
    }

    @Test func d6ZuKurzOderFertigerFremdstandIstKeinFortsetzpunkt() {
        #expect(TitleStandResolution.start(foreign(5), playingStreamID: "a", targetDuration: 6000) == .noResume)
        #expect(TitleStandResolution.start(foreign(5_900), playingStreamID: "a", targetDuration: 6000) == .noResume)
    }

    // MARK: - Anzeige: derselbe zulässige Stand

    @Test func dieSeiteZeigtDenFremdstandNurWoDerPlayerSpringenKoennte() {
        let own = snapshot("a", position: 300)
        #expect(TitleStandResolution.shown(.own, own: own) == own)
        #expect(TitleStandResolution.shown(TitleStandReading(title: .seen, ownSnapshot: nil), own: own) == nil)
        #expect(TitleStandResolution.shown(foreign(), own: nil)?.streamID == "b", "ohne eigene Dauer: der Fremdstand")
        #expect(TitleStandResolution.shown(foreign(), own: own)?.streamID == "b", "gleiche Länge")
        let longer = snapshot("a", position: 300, duration: 9000)
        #expect(TitleStandResolution.shown(foreign(), own: longer) == longer, "bekannte, abweichende Länge: eigener Stand")
        #expect(TitleStandResolution.shown(foreign(5), own: own) == nil, "kein Fortsetzpunkt: „Abspielen“")
    }

    // MARK: - S1 bis S5: das Fach

    private func stamp(_ revision: Int = 0, gate: Int = 0) -> TitleDeckStamp {
        TitleDeckStamp(entry: .film(sourceID: source, streamID: "a"), revision: revision, catalogEpoch: 0, gateGeneration: gate)
    }

    /// `finish` verändert den Wert; im `#expect` darf nichts mutiert werden, daher dieser Umweg.
    private func write(
        _ slot: inout TitleStandSlot, _ run: Int, _ now: TitleDeckStamp, _ result: TitleStandReading?, cancelled: Bool
    ) -> Bool {
        slot.finish(run: run, now: now, result: result, isCancelled: cancelled)
    }

    @Test func s1BeginZaehltHochLeertUndMachtUnerledigt() {
        var slot = TitleStandSlot()
        let first = slot.begin(stamp())
        #expect(write(&slot, first, stamp(), foreign(), cancelled: false))
        #expect(slot.reading(now: stamp()) != nil && slot.isSettled(now: stamp()))
        let second = slot.begin(stamp())
        #expect(second == first + 1 && slot.reading(now: stamp()) == nil && !slot.isSettled(now: stamp()))
    }

    @Test func s2AelteresErgebnisNachJuengeremLaufSchreibtNichts() {
        var slot = TitleStandSlot()
        let old = slot.begin(stamp())
        let young = slot.begin(stamp())
        #expect(!write(&slot, old, stamp(), foreign(), cancelled: false))
        #expect(!write(&slot, old, stamp(), nil, cancelled: false), "auch ein alter Fehler erledigt nichts")
        #expect(!slot.isSettled(now: stamp()))
        #expect(write(&slot, young, stamp(), .own, cancelled: false))
        #expect(slot.isSettled(now: stamp()))
    }

    @Test func s3StempelwechselEntwertetStandUndErledigung() {
        var slot = TitleStandSlot()
        let run = slot.begin(stamp(0))
        #expect(!write(&slot, run, stamp(1), foreign(), cancelled: false), "Sperrzähler gestiegen")
        #expect(!write(&slot, run, stamp(0, gate: 1), foreign(), cancelled: false), "Tor-Generation gestiegen")
        #expect(write(&slot, run, stamp(0), foreign(), cancelled: false))
        #expect(slot.reading(now: stamp(1)) == nil && !slot.isSettled(now: stamp(1)), "unter neuem Stempel synchron weg")
        #expect(slot.reading(now: stamp(0, gate: 1)) == nil, "Tor zu und wieder auf ohne Zwischenlesung")
    }

    @Test func s4LesefehlerIstErledigtOhneWert() {
        var slot = TitleStandSlot()
        let run = slot.begin(stamp())
        #expect(write(&slot, run, stamp(), nil, cancelled: false))
        #expect(slot.isSettled(now: stamp()) && slot.reading(now: stamp()) == nil)
    }

    @Test func s5AbbruchErledigtNichts() {
        var slot = TitleStandSlot()
        let run = slot.begin(stamp())
        #expect(!write(&slot, run, stamp(), foreign(), cancelled: true))
        #expect(!slot.isSettled(now: stamp()) && slot.reading(now: stamp()) == nil)
    }
}
