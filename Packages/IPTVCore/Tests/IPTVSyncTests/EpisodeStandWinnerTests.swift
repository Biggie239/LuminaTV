import Testing
import Foundation
import Synchronization
import SwiftData
import IPTVModels
@testable import IPTVSync

/// B-908 P5d-2 (ES20 und ES21): **Der ausgegebene Wert trägt seine Identität selbst.** Der Gewinner
/// eines Streams ist die jüngste Zeile über alle Duplikate; Kennung, Elternserie und Paar sind über alle gefaltet. Liefert
/// ein älteres, gestempeltes Duplikat die Identität einer jüngeren, ungestempelten Zeile, fällt der ganze Stream heraus.
/// Jeder Fall läuft zweimal: mit Wiederholung (Bestand A, dann B) und als Direktlesung unter B.
@MainActor
@Suite struct EpisodeStandWinnerTests: EpisodeStandBed {
    let world: EpisodeStandWorld

    init() throws {
        world = try EpisodeStandWorld()
    }

    private func changingReader(_ old: UUID, _ new: UUID) -> ChannelFetch.GenerationReader {
        let calls = Mutex(0)
        return { _, _ in calls.withLock { value -> UUID in value += 1; return value == 1 ? old : new } }
    }

    /// Beide Lesungen derselben Welt: nach A→B mit Wiederholung und direkt unter B.
    private func readBoth(
        _ entry: TitleEntryRef? = nil, old: UUID, new: UUID, locks: ContentLockSnapshot, directoryTitleKey: String? = nil
    ) async throws -> (retried: TitleEpisodeStandReading, direct: TitleEpisodeStandReading) {
        let retried = try await read(
            entry, locks: locks, directoryTitleKey: directoryTitleKey,
            probe: EpisodeStandTally().probe(generationReader: changingReader(old, new))
        )
        let direct = try await read(
            entry, locks: locks, directoryTitleKey: directoryTitleKey,
            probe: EpisodeStandTally().probe(generationReader: { _, _ in new })
        )
        return (retried, direct)
    }

    // MARK: - ES20: Xtream

    /// Unter A ist „b“ eine gesperrte fremde Serie, unter B eine freie Fassung des Titels. Die Folge „x1“ hat zwei Zeilen:
    /// die jüngere ist ungestempelt (sie stammt aus A), die ältere trägt Kennung, Elternserie „b“ und Paar. „c1“ ist der
    /// freie Kontrollspender.
    private func xtreamWorld() -> (old: UUID, new: UUID) {
        let (old, new) = (UUID(), UUID())
        world.version("a", order: 1, generation: old)
        world.version("c", order: 3, generation: old)
        world.version("b", group: "Gesperrt", order: 2, key: "t:9", generation: old)
        world.version("a", order: 1, generation: new)
        world.version("b", order: 2, generation: new)
        world.version("c", order: 3, generation: new)
        world.progress("x1", parent: "b", season: 1, number: 1, key: "t:1", position: 100, updated: 1)
        world.progress("x1", parent: nil, season: nil, number: nil, key: nil, position: 900, updated: 9)
        foreignEpisode("c1", parent: "c", number: 2, position: 640, updated: 5)
        return (old, new)
    }

    @Test func es20XtreamJuengererUngestempelterGewinnerLaesstDieGanzeFolgeFallen() async throws {
        let (old, new) = xtreamWorld()
        let both = try await readBoth(old: old, new: new, locks: world.enforced(locked: ["Gesperrt"]))
        for (name, reading) in [("Wiederholung", both.retried), ("Direktlesung", both.direct)] {
            #expect(reading.foreign[pair(1, 1)] == nil, "\(name): der ausgegebene Wert trüge die Identität nicht selbst")
            #expect(reading.foreign[pair(1, 2)]?.streamID == "c1", "\(name): der freie Kontrollspender bleibt")
            #expect(reading.foreign[pair(1, 2)]?.positionSeconds == 640)
        }
        #expect(both.retried == both.direct)
    }

    // MARK: - ES20: M3U

    @Test func es20M3UJuengererUngestempelterGewinnerLaesstDieGanzeFolgeFallen() async throws {
        let (old, new) = (UUID(), world.generation)
        // Bestand A kennt s-b nicht; Bestand B führt es als freie Fassung.
        world.directory("s-a", order: 1, generation: old)
        world.directory("s-c", group: "H", order: 3, generation: old)
        world.directory("s-a", order: 1)
        world.directory("s-b", order: 2)
        world.directory("s-c", group: "H", order: 3)
        world.episodeRow("m-x1", seriesKey: "s-b", group: "G", season: 1, number: 1)
        world.episodeRow("m-c1", seriesKey: "s-c", group: "H", season: 1, number: 2)
        world.progress("m-x1", parent: nil, season: 1, number: 1, key: "t:1", position: 100, updated: 1)
        world.progress("m-x1", parent: nil, season: nil, number: nil, key: nil, position: 900, updated: 9)
        world.progress("m-c1", parent: nil, season: 1, number: 2, key: nil, position: 640, updated: 5)
        let both = try await readBoth(
            world.directoryEntry(), old: old, new: new, locks: .off, directoryTitleKey: EpisodeStandWorld.titleKey
        )
        for (name, reading) in [("Wiederholung", both.retried), ("Direktlesung", both.direct)] {
            #expect(reading.foreign[pair(1, 1)] == nil, "\(name): der ausgegebene Wert trüge die Identität nicht selbst")
            #expect(reading.foreign[pair(1, 2)]?.streamID == "m-c1", "\(name): der freie Kontrollspender bleibt")
        }
        #expect(both.retried == both.direct)
    }

    // MARK: - ES21: bewusst zugelassen

    /// Vertrag, **ohne Wächter:** Behält eine wiederverwendete Elternkennung dieselbe Titelkennung, aber bezeichnet eine
    /// andere Fassung, unterscheiden die Xtream-Felder das ohne Listenbeleg nicht. Der Stand wird getragen (V2 a).
    @Test func es21GleicheTitelkennungBeiWiederverwendeterElternkennungWirdGetragen() async throws {
        let (old, new) = (UUID(), UUID())
        for generation in [old, new] {
            world.version("a", order: 1, generation: generation)
            world.version("b", order: 2, generation: generation)   // dieselbe Kennung „t:1“, in A eine andere Fassung
            world.version("c", order: 3, generation: generation)
        }
        world.progress("x1", parent: "b", season: 1, number: 1, key: "t:1", position: 700, updated: 5)
        let both = try await readBoth(old: old, new: new, locks: .off)
        #expect(both.retried.foreign[pair(1, 1)]?.positionSeconds == 700, "bewusst zugelassen")
        #expect(both.retried == both.direct)
    }
}
