import Testing
import Foundation
import SwiftData
import IPTVModels
@testable import IPTVSync

/// B-908 P5d-2 (Plan §29.29.4 und §29.29.7, ES-G1 und ES-G2): die zwei Messwelten des Folgenstand-Lesers — **berichtet,
/// ohne Zeitgrenze**. Harte Grenzen sind die Zähler (Fortschrittsabruf, Listen, Zurechnungen, Katalogbündel).
///
/// Beide Welten teilen den Bestand: 24 Fassungen (der Einstieg „a“ und 23 fremde Serien „b0“ bis „b22“), 5.000 gestempelte
/// Fortschrittszeilen und 23 Folgenlisten zu je 600 Folgen. Nur die Zahl der Kandidaten unterscheidet sich:
/// - **ES-G1 „aktiv“:** 920 Kandidaten (40 je fremder Serie) — die Überlagerung ist aktiv.
/// - **ES-G2 „Rückfall“:** 1.012 Kandidaten (44 je fremder Serie) über dem Deckel — das Ergebnis ist `.own` vor jeder Liste.
@MainActor
@Suite(.serialized) struct EpisodeStandMeasureTests: EpisodeStandBed {
    let world: EpisodeStandWorld
    private static let parents = 23
    private static let listSize = 600
    private static let totalRows = 5_000

    init() throws {
        world = try EpisodeStandWorld()
    }

    private func parentID(_ index: Int) -> String { "b\(index)" }

    /// Die Folge `number` der fremden Serie `index`: numerische Kennung, in der Liste der Serie genannt.
    private func episodeID(_ index: Int, _ number: Int) -> String { String((index + 1) * 10_000 + number) }

    private func listJSON(_ index: Int) -> String {
        let items = (1...Self.listSize).map { #"{"id":\#(episodeID(index, $0)),"episodeNum":\#($0),"season":1}"# }
        return #"{"seasons":[{"number":1,"episodes":[\#(items.joined(separator: ","))]}]}"#
    }

    private func buildWorld(candidatesPerParent: Int) {
        world.version("a", order: 0)
        for index in 0..<Self.parents {
            world.version(parentID(index), order: index + 1)
            world.list(parentID(index), [], json: listJSON(index))
            for number in 1...candidatesPerParent {
                world.progress(
                    episodeID(index, number), parent: parentID(index), season: 1, number: number,
                    position: Double(number), updated: Double(index)
                )
            }
        }
        let candidates = Self.parents * candidatesPerParent
        for number in 1...600 { world.progress("o\(number)", parent: "a", season: 1, number: number) }
        for number in 1...(Self.totalRows - candidates - 600) {
            world.progress("r\(number)", parent: "q", season: 1 + number / 500, number: 1 + number % 500, key: "t:9")
        }
    }

    private func median(_ values: [Double]) -> Double {
        let sorted = values.sorted()
        return sorted[sorted.count / 2]
    }

    private func report(_ line: String) {
        print("MESSUNG \(line)")
        Issue.record(Comment(rawValue: "MESSUNG \(line)"), severity: .warning)
    }

    private func milliseconds(_ duration: Duration) -> Double {
        Double(duration.components.seconds) * 1_000 + Double(duration.components.attoseconds) / 1e15
    }

    @Test func esG1MesswaltAktivDerLeserLiefertDieUeberlagerung() async throws {
        buildWorld(candidatesPerParent: 40)
        let first = EpisodeStandTally()
        let reading = try await read(probe: first.probe(generation: world.generation))
        #expect(reading.foreign.count == 40, "nicht leer: 40 Paare")
        #expect(first.listCount == Self.parents, "eine Liste je fremder Elternserie")
        #expect(first.progress == 1)
        #expect(first.members == Self.parents * 40, "die Zurechnung wird je Stream einmal gefragt (920 Kandidaten)")
        var times: [Double] = []
        let clock = ContinuousClock()
        for _ in 0..<10 {
            let duration = try await clock.measure { _ = try await read() }
            times.append(milliseconds(duration))
        }
        // Die volle Dekodierung je Liste (Befund F7), gemessen an einer Liste dieser Welt.
        let payload = Data(listJSON(0).utf8)
        var decodes: [Double] = []
        for _ in 0..<10 {
            let duration = clock.measure {
                _ = EpisodeListEvidence.stored(EpisodeListEvidence.Row(fetchedAt: Date(), payloadVersion: 1, payload: payload))
            }
            decodes.append(milliseconds(duration))
        }
        report("ES-G1 aktiv: Median \(median(times)) ms aus 10 Läufen; Spanne \(times.min() ?? 0) bis \(times.max() ?? 0) ms; "
            + "Dekodierung je Liste (600 Folgen) Median \(median(decodes)) ms; 920 Kandidaten, 23 Listen, 5.000 Zeilen")
    }

    @Test func esG2MesswaltRueckfallAmDeckel() async throws {
        buildWorld(candidatesPerParent: 44)
        let first = EpisodeStandTally()
        let reading = try await read(probe: first.probe(generation: world.generation))
        #expect(reading == .own, "1.012 Kandidaten liegen über dem Deckel")
        #expect(first.listCount == 0 && first.chunks.isEmpty && first.members == 0)
        #expect(first.progress == 1)
        var times: [Double] = []
        let clock = ContinuousClock()
        for _ in 0..<10 {
            let duration = try await clock.measure { _ = try await read() }
            times.append(milliseconds(duration))
        }
        report("ES-G2 Rückfall: Median \(median(times)) ms aus 10 Läufen; Spanne \(times.min() ?? 0) bis \(times.max() ?? 0) ms; "
            + "1.012 Kandidaten über dem Deckel, 5.000 Zeilen")
    }
}
