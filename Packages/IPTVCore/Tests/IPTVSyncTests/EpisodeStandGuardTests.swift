import Testing
import Foundation
import Synchronization
import SwiftData
import IPTVModels
@testable import IPTVSync

/// B-908 P5d-2 (Plan §29.29.4, ES10, ES16, ES18): die letzte Stempel-Lesung, der Deckel der Kandidaten und `withheld`.
/// Dieselbe Bühne wie `EpisodeStandReaderTests` (Xtream) und `EpisodeStandDirectoryTests` (M3U).
@MainActor
@Suite struct EpisodeStandGuardTests: EpisodeStandBed {
    let world: EpisodeStandWorld

    init() throws {
        world = try EpisodeStandWorld()
    }

    // MARK: - ES10: Stempel, Generation, Marker

    @Test func es10StempelWechseltNachDenBelegenGibtOwnXtream() async throws {
        threeVersions()
        foreignEpisode("b1", parent: "b", position: 640)
        #expect(try await read().foreign[pair(1, 1)]?.positionSeconds == 640, "Kontrolle: ohne Wechsel steht der Stand")
        let (container, source) = (world.container, world.source)
        let tally = EpisodeStandTally()
        let probe = tally.probe(generation: world.generation, afterEvidence: {
            EpisodeStandWorld.unstampSeries(container: container, source: source)
        })
        #expect(try await read(probe: probe) == .own, "der Stempel der Kennung wich nach den Belegen ab")
    }

    @Test func es10GenerationswechselWiederholtMitEinemFortschrittsabruf() async throws {
        threeVersions()
        foreignEpisode("b1", parent: "b", position: 640)
        let (fixed, other) = (world.generation, UUID())
        let calls = Mutex(0)
        // Vor Versuch 1: Katalog-Generation. Nach Versuch 1: eine andere (Wechsel). Danach stabil.
        let reader: ChannelFetch.GenerationReader = { _, _ in
            calls.withLock { value -> UUID in
                value += 1
                return value == 2 ? other : fixed
            }
        }
        let tally = EpisodeStandTally()
        let reading = try await read(probe: tally.probe(generationReader: reader))
        #expect(reading.foreign[pair(1, 1)]?.positionSeconds == 640, "das Ergebnis des stabilen Folgeversuchs gilt")
        #expect(tally.attempts == 2, "zwei Versuche der Klammer")
        #expect(tally.progress == 1, "der Fortschrittsabruf wird über die Wiederholung gehalten")
    }

    /// Ein echter Katalogwechsel: Unter Bestand A gehört die Serien-Kennung „b“ zu einem **anderen**, gesperrten Titel
    /// („t:9“), unter Bestand B wird sie als freie Fassung des geöffneten Titels wiederverwendet. Die gehaltene Fortschrittszeile
    /// der Folge von „b“ trägt die Kennung jenes anderen Titels; „c“ ist ein eindeutig zurechenbarer freier Spender.
    private func catalogChangeWorld() -> (old: UUID, new: UUID) {
        let (old, new) = (UUID(), UUID())
        world.version("a", order: 1, generation: old)
        world.version("c", order: 3, generation: old)
        world.version("b", group: "Gesperrt", order: 2, key: "t:9", generation: old)
        world.version("a", order: 1, generation: new)
        world.version("b", order: 2, generation: new)
        world.version("c", order: 3, generation: new)
        world.progress("x1", parent: "b", season: 1, number: 1, key: "t:9", position: 900, updated: 9)
        foreignEpisode("c1", parent: "c", number: 2, position: 640, updated: 5)
        return (old, new)
    }

    private func changingReader(_ old: UUID, _ new: UUID) -> ChannelFetch.GenerationReader {
        let calls = Mutex(0)
        // Vor Versuch 1: A. Nach Versuch 1: B (echter Wechsel). Danach B.
        return { _, _ in calls.withLock { value -> UUID in value += 1; return value == 1 ? old : new } }
    }

    @Test func es10bEchterKatalogwechselRechnetDieFremdKennzeichneteZeileNichtZu() async throws {
        let (old, new) = catalogChangeWorld()
        let tally = EpisodeStandTally()
        let reading = try await read(
            locks: world.enforced(locked: ["Gesperrt"]), probe: tally.probe(generationReader: changingReader(old, new))
        )
        #expect(tally.attempts == 2 && tally.progress == 1, "zwei Versuche, ein Fortschrittsabruf")
        #expect(reading.foreign[pair(1, 1)] == nil, "die Zeile trägt die Kennung des anderen Titels: nie zugerechnet")
        #expect(reading.foreign[pair(1, 2)]?.streamID == "c1", "Gegenprobe: der freie Spender mit passender Kennung bleibt")
        #expect(reading.foreign[pair(1, 2)]?.positionSeconds == 640)
    }

    @Test func es10cWiederholungUndDirekteLesungUnterDemNeuenBestandGebenDasselbe() async throws {
        let (old, new) = catalogChangeWorld()
        let locks = world.enforced(locked: ["Gesperrt"])
        let retried = try await read(locks: locks, probe: EpisodeStandTally().probe(generationReader: changingReader(old, new)))
        let direct = try await read(locks: locks, probe: EpisodeStandTally().probe(generationReader: { _, _ in new }))
        #expect(retried == direct)
        #expect(direct.foreign[pair(1, 2)]?.streamID == "c1", "nicht trivial gleich")
    }

    @Test func es10StempelWechseltNachDenBelegenGibtOwnM3U() async throws {
        world.directory("s-a", order: 1)
        world.directory("s-b", order: 2)
        world.episodeRow("m-b1", seriesKey: "s-b", group: "G", season: 1, number: 1)
        world.progress("m-b1", parent: nil, season: 1, number: 1, key: nil)
        let (container, source) = (world.container, world.source)
        let entry = world.directoryEntry()
        #expect(try await read(entry, directoryTitleKey: EpisodeStandWorld.titleKey).foreign[pair(1, 1)] != nil)
        let probe = EpisodeStandTally().probe(generation: world.generation, afterEvidence: {
            EpisodeStandWorld.unstampDirectory(container: container, source: source)
        })
        #expect(try await read(entry, directoryTitleKey: EpisodeStandWorld.titleKey, probe: probe) == .own)
    }

    // MARK: - ES16: Deckel der Kandidaten

    /// 1.000 gültige fremde Folgen (Staffel 1, Nummern 1 bis 1.000) der Serie „b“ — dazu Zeilen, die die Definition der
    /// Kandidaten **nicht** erfüllen und deshalb nicht zählen.
    private func cappedWorld(valid: Int) {
        threeVersions()
        for number in 1...valid {
            world.progress("b\(number)", parent: "b", season: 1, number: number, updated: 5)
        }
        for number in 1...600 {
            world.progress("n\(number)", parent: nil, season: 1, number: number)                 // keine Elternserie (M3U-Form)
        }
        for number in 1...5 { world.progress("o\(number)", parent: "a", season: 1, number: number) }  // eigene Serie
        for number in 1...3 { world.progress("z\(number)", parent: "b", season: 0, number: number) } // ungültiges Paar
        world.progress("p1", parent: "q", season: 1, number: 1)                                       // Serie nicht im Deck
        world.progress("w1", parent: "b", season: 1, number: 1, key: "t:1")
        world.progress("w1", parent: "b", season: 1, number: 2, key: "t:1")                           // offenes Paar
    }

    @Test func es16TausendKandidatenWerdenGelesenTausendUndEinerGibtOwnVorJederListe() async throws {
        cappedWorld(valid: 1_000)
        let atCap = EpisodeStandTally()
        let reading = try await read(probe: atCap.probe(generation: world.generation))
        #expect(reading.foreign.count == 1_000 && atCap.lists == ["b"], "1.000 Kandidaten: gelesen; Zeilen außerhalb der Definition zählen nicht")
        world.progress("b1001", parent: "b", season: 1, number: 1_001, updated: 5)
        let over = EpisodeStandTally()
        #expect(try await read(probe: over.probe(generation: world.generation)) == .own)
        #expect(over.listCount == 0 && over.chunks.isEmpty, "der Deckel steht vor jeder Listen- und Kataloglesung")
        #expect(over.progress == 1, "der Fortschrittsabruf lief (der Deckel ist danach)")
    }

    // MARK: - ES18: withheld

    @Test func es18WithheldNennenGenauDieUebergebenenEigenenFolgenMitEinzelsperre() async throws {
        threeVersions()
        foreignEpisode("b1", parent: "b", number: 1, position: 640)
        foreignEpisode("b2", parent: "b", number: 2, position: 650)
        let own = ["a1", "a2", "a3"]
        // Gesperrt: eine eigene Folge, eine fremde, eine unbekannte.
        let locks = world.enforced(channels: ["a2", "b2", "unbekannt"])
        let reading = try await read(own: own, locks: locks)
        #expect(reading.withheld == ["a2"], "nur übergebene eigene Folgen; fremde und unbekannte Kennungen nie")
        #expect(reading.foreign[pair(1, 1)]?.streamID == "b1" && reading.foreign[pair(1, 2)] == nil, "die gesperrte fremde Folge fehlt")
        #expect(try await read(own: ["a1", "a3"], locks: locks).withheld.isEmpty, "nicht übergeben heißt nicht aufgeführt")
        // Ohne greifende Sperrliste oder mit der Sperre einer anderen Art: leer.
        #expect(try await read(own: own, locks: .off).withheld.isEmpty)
        #expect(try await read(own: own, locks: .unlocked).withheld.isEmpty)
        #expect(try await read(own: own, locks: world.enforced(channels: ["a2"], channelKind: .vod)).withheld.isEmpty)
    }

    @Test func es18WithheldAuchInDerM3UForm() async throws {
        world.directory("s-a", order: 1)
        world.directory("s-b", order: 2)
        world.episodeRow("m-b1", seriesKey: "s-b", group: "G", season: 1, number: 1)
        world.progress("m-b1", parent: nil, season: 1, number: 1, key: nil, position: 640)
        let entry = world.directoryEntry()
        let locks = world.enforced(channels: ["m-a2", "m-b9"])
        let reading = try await read(
            entry, own: ["m-a1", "m-a2"], locks: locks, directoryTitleKey: EpisodeStandWorld.titleKey
        )
        #expect(reading.withheld == ["m-a2"])
        #expect(reading.foreign[pair(1, 1)]?.positionSeconds == 640)
        let free = try await read(entry, own: ["m-a1", "m-a2"], directoryTitleKey: EpisodeStandWorld.titleKey)
        #expect(free.withheld.isEmpty)
    }
}
