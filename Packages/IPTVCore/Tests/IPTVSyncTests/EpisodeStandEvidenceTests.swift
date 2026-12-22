import Testing
import Foundation
import SwiftData
import IPTVModels
@testable import IPTVSync

/// B-908 P5d-2 (Plan §29.29.4, ES6a bis ES6d, ES9, ES12): die Belegregel der Folgenliste im Folgenstand-Leser (Xtream).
/// Die Folgen tragen hier **numerische** Stream-Kennungen („201“ …), weil die Liste sie so nennt; die Elternserien sind „b“,
/// „c“ und „d“ neben dem Einstieg „a“. Das Urteil selbst ist `EpisodeListEvidence` (BL1 bis BL12); hier wird belegt, dass der
/// Leser es **anwendet** und Listen nur dort liest, wo es etwas zu belegen gibt.
@MainActor
@Suite struct EpisodeStandEvidenceTests: EpisodeStandBed {
    let world: EpisodeStandWorld

    init() throws {
        world = try EpisodeStandWorld()
    }

    private typealias Listed = EpisodeStandWorld.ListedEpisode

    @Test func es6aBestaetigendeListeRechnetDieFolgeZuUndWirdEinmalGelesen() async throws {
        threeVersions()
        foreignEpisode("201", parent: "b", position: 640)
        world.list("b", [Listed(id: 201, season: 1, number: 1)])
        let tally = EpisodeStandTally()
        let reading = try await read(probe: tally.probe(generation: world.generation))
        #expect(reading.foreign[pair(1, 1)]?.streamID == "201")
        #expect(reading.foreign[pair(1, 1)]?.positionSeconds == 640)
        #expect(tally.lists == ["b"])
    }

    /// Dieselbe Vektortabelle wie die reine Regel (BL1 bis BL12): Der Leser rechnet genau dann zu, wenn die Regel mit der
    /// Leserpolitik (`.absentCounts`) erlaubt. Behauptet wird die Folge 501 als Staffel 2, Nummer 3.
    @Test(arguments: EvidenceVector.all)
    func es6bWiderspruchDerListeRechnetNieZuAllesAndereSchon(_ vector: EvidenceVector) async throws {
        threeVersions()
        let numbering = EvidenceVector.claimedEpisode
        world.progress(vector.streamID, parent: "b", season: numbering.season, number: numbering.number, position: 777, updated: 5)
        for stored in vector.stored {
            world.list("b", [], age: stored.age, json: stored.json, version: stored.version)
        }
        let reading = try await read()
        let expected = EpisodeListEvidence.allows(vector.expected, policy: EpisodeListEvidence.readPolicy)
        let stand = reading.foreign[pair(numbering.season, numbering.number)]
        #expect((stand != nil) == expected, "\(vector.id): erwartet \(expected ? "zugerechnet" : "nie zugerechnet")")
        if expected { #expect(stand?.positionSeconds == 777, "\(vector.id): der Stand ist der der fremden Folge") }
    }

    @Test func es6cKeineListeRechnetZuWieBeimSchreiber() async throws {
        threeVersions()
        foreignEpisode("201", parent: "b", position: 640)
        let tally = EpisodeStandTally()
        let reading = try await read(probe: tally.probe(generation: world.generation))
        #expect(reading.foreign[pair(1, 1)]?.positionSeconds == 640, "V2 (a): eine fehlende Liste ist kein Widerspruch")
        #expect(tally.lists == ["b"], "die fehlende Liste wurde gesucht")
    }

    @Test func es6dDasAlterDerListeSpieltKeineRolle() async throws {
        threeVersions()
        let old: TimeInterval = 40 * 24 * 3600
        // Eine über 30 Tage alte Liste, die widerspricht, verhindert die Zurechnung ebenso wie eine frische.
        foreignEpisode("201", parent: "b", number: 1, position: 111, updated: 9)   // jünger: gewänne, wenn sie zählte
        world.list("b", [Listed(id: 201, season: 1, number: 2)], age: old)
        // Eine ebenso alte, die bestätigt, trägt sie.
        foreignEpisode("301", parent: "c", number: 1, position: 222)
        world.list("c", [Listed(id: 301, season: 1, number: 1)], age: old)
        let reading = try await read()
        #expect(reading.foreign[pair(1, 1)]?.streamID == "301", "b widerspricht trotz Alter, c bestätigt trotz Alter")
        #expect(reading.foreign[pair(1, 1)]?.positionSeconds == 222)
        #expect(reading.foreign[pair(1, 2)] == nil)
    }

    // MARK: - ES9, ES12: wo Listen gelesen werden

    @Test func es9ListenNurFuerFreieFremdeElternserienMitKandidaten() async throws {
        threeVersions()
        world.version("x", group: "Gesperrt", order: 4)
        world.version("y", group: "Versteckt", order: 5)
        world.version("n", order: 6)                       // freie Fassung ohne jede Fortschrittszeile
        world.version("m", order: 7)                       // Fassung, deren Folge einzeln gesperrt ist
        world.hide("Versteckt")
        for parent in ["a", "x", "y", "n", "m", "q"] {
            world.list(parent, [Listed(id: 900, season: 1, number: 1)])
        }
        world.list("b", [Listed(id: 201, season: 1, number: 1)])
        foreignEpisode("201", parent: "b", number: 1)                       // zählt
        world.progress("101", parent: "a", number: 1, updated: 50)           // die eigene Serie
        foreignEpisode("401", parent: "x", number: 1)                        // gesperrte Kategorie
        foreignEpisode("501", parent: "y", number: 1)                        // ausgeblendete Kategorie
        foreignEpisode("601", parent: "q", number: 1)                        // nicht im Deck
        foreignEpisode("701", parent: "m", number: 1)                        // einzeln gesperrt
        world.progress("801", parent: "c", season: 1, number: 1, key: "t:9") // fremde gespeicherte Kennung
        let tally = EpisodeStandTally()
        _ = try await read(
            own: ["101"], locks: world.enforced(locked: ["Gesperrt"], channels: ["701"]),
            probe: tally.probe(generation: world.generation)
        )
        #expect(tally.lists == ["b"], "nur die Liste der einen zugerechneten fremden Elternserie")
    }

    @Test func es12EinFortschrittsabrufUndEineListeJeFremderElternserieMitKandidaten() async throws {
        threeVersions()
        world.version("d", order: 4)
        world.version("e", order: 5)                       // keine Kandidaten
        for (parent, base) in [("b", 200), ("c", 300), ("d", 400)] {
            for number in 1...4 {
                foreignEpisode("\(base + number)", parent: parent, number: number, updated: Double(number))
            }
            world.list(parent, (1...4).map { Listed(id: base + $0, season: 1, number: $0) })
        }
        world.list("e", [Listed(id: 999, season: 1, number: 1)])
        let tally = EpisodeStandTally()
        let reading = try await read(probe: tally.probe(generation: world.generation))
        #expect(tally.progress == 1, "ein Fortschrittsabruf, nicht je Fassung")
        #expect(tally.lists.sorted() == ["b", "c", "d"], "eine Liste je fremder Elternserie mit Kandidaten, jede einmal")
        #expect(tally.members <= 12, "die Zurechnung wird je Stream höchstens einmal gefragt")
        #expect(reading.foreign.count == 4)
    }
}
