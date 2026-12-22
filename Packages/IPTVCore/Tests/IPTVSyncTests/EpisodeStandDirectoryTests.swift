import Testing
import Foundation
import SwiftData
import IPTVModels
@testable import IPTVSync

/// B-908 P5d-2 (Plan §29.29.4, ESM1 bis ESM11): der Folgenstand-Leser für die **M3U-Form**. Der Einstieg ist die
/// Verzeichnisidentität (`G`, `s-a`); die Fassungen `s-a`, `s-b` (Gruppe `G`) und `s-c` (Gruppe `H`) tragen die Kennung
/// „t:1“. Eine M3U-Folge hat keine Elternserie: Ihre Zeile steht im Katalog mit Serienschlüssel, Gruppe, Staffel und
/// Nummer, ihr Fortschritt mit Paar und (leerer oder gleicher) Kennung. Folgen heißen „m-<Fassung><Nummer>“.
@MainActor
@Suite struct EpisodeStandDirectoryTests: EpisodeStandBed {
    let world: EpisodeStandWorld

    init() throws {
        world = try EpisodeStandWorld()
    }

    private func readDirectory(
        own: [String] = [], locks: ContentLockSnapshot = .off, probe: ChannelCacheRepository.EpisodeStandProbe = .init()
    ) async throws -> TitleEpisodeStandReading {
        try await read(world.directoryEntry(), own: own, locks: locks, directoryTitleKey: EpisodeStandWorld.titleKey, probe: probe)
    }

    private func threeIdentities() {
        world.directory("s-a", group: "G", order: 1)
        world.directory("s-b", group: "G", order: 2)
        world.directory("s-c", group: "H", order: 3)
    }

    /// Eine M3U-Folge: Katalogzeile und Fortschritt (Paar, Kennung leer oder gleich).
    @discardableResult
    func m3uEpisode(
        _ id: String, seriesKey: String, group: String? = "G", season: Int = 1, number: Int = 1, position: Double = 300,
        updated: TimeInterval = 5, finished: Bool = false, key: String? = nil, catalog: Bool = true
    ) -> WatchProgress {
        if catalog { world.episodeRow(id, seriesKey: seriesKey, group: group, season: season, number: number) }
        return world.progress(
            id, parent: nil, season: season, number: number, key: key, position: position, updated: updated, finished: finished
        )
    }

    // MARK: - ESM1 bis ESM3

    @Test func esm1FolgeDerAnderenVerzeichniszeileErscheint() async throws {
        threeIdentities()
        m3uEpisode("m-b1", seriesKey: "s-b", number: 1, position: 400, updated: 5)
        m3uEpisode("m-c1", seriesKey: "s-c", group: "H", number: 1, position: 700, updated: 9, key: "t:1")
        m3uEpisode("m-c2", seriesKey: "s-c", group: "H", number: 2, position: 100, updated: 3, finished: true)
        let reading = try await readDirectory()
        #expect(reading.foreign[pair(1, 1)]?.streamID == "m-c1", "je Paar der jüngste fremde Stand")
        #expect(reading.foreign[pair(1, 1)]?.positionSeconds == 700)
        #expect(reading.foreign[pair(1, 2)]?.finished == true)
        #expect(reading.foreign.count == 2)
    }

    @Test func esm2aGesperrteGruppeHatKeineFolgenImStandUndKehrtMitFreigabeZurueck() async throws {
        threeIdentities()
        world.directory("s-x", group: "Gesperrt", order: 4)
        m3uEpisode("m-b1", seriesKey: "s-b", number: 1, position: 400, updated: 5)
        m3uEpisode("m-x1", seriesKey: "s-x", group: "Gesperrt", number: 1, position: 900, updated: 20)
        #expect(try await readDirectory(locks: world.enforced(locked: ["Gesperrt"])).foreign[pair(1, 1)]?.streamID == "m-b1")
        #expect(try await readDirectory(locks: world.enforced()).foreign[pair(1, 1)]?.streamID == "m-x1", "entsperrt: wieder da")
        #expect(try await readDirectory(locks: .unlocked).foreign[pair(1, 1)]?.streamID == "m-x1")
    }

    @Test func esm2bEinzelnGesperrterFolgenStreamFehltDieGeschwisterfolgeSteht() async throws {
        threeIdentities()
        m3uEpisode("m-b1", seriesKey: "s-b", number: 1, position: 400, updated: 5)
        m3uEpisode("m-b2", seriesKey: "s-b", number: 2, position: 500, updated: 6)
        let reading = try await readDirectory(locks: world.enforced(channels: ["m-b1"]))
        #expect(reading.foreign[pair(1, 1)] == nil, "der Stream ist einzeln gesperrt")
        #expect(reading.foreign[pair(1, 2)]?.streamID == "m-b2", "Gegenprobe")
    }

    @Test func esm2cAusgeblendeteGruppeHatKeineFolgenImStand() async throws {
        threeIdentities()
        world.directory("s-y", group: "Versteckt", order: 4)
        world.hide("Versteckt")
        m3uEpisode("m-b1", seriesKey: "s-b", number: 1, position: 400, updated: 5)
        m3uEpisode("m-y1", seriesKey: "s-y", group: "Versteckt", number: 1, position: 900, updated: 20)
        #expect(try await readDirectory().foreign[pair(1, 1)]?.streamID == "m-b1")
    }

    @Test func esm3KatalognummernUngleichDemGespeichertenPaarFehlen() async throws {
        threeIdentities()
        m3uEpisode("m-b1", seriesKey: "s-b", number: 1, position: 400, updated: 5)
        world.episodeRow("m-b9", seriesKey: "s-b", group: "G", season: 1, number: 8)      // Katalog sagt (1, 8)
        world.progress("m-b9", parent: nil, season: 1, number: 9, key: nil, updated: 6)   // Fortschritt sagt (1, 9)
        let reading = try await readDirectory()
        #expect(reading.foreign.keys.sorted { $0.episode < $1.episode } == [pair(1, 1)])
    }

    // MARK: - ESM4 bis ESM6

    @Test func esm4StreamInZweiVerzeichnisidentitaetenFehlt() async throws {
        threeIdentities()
        m3uEpisode("m-b1", seriesKey: "s-b", number: 1, position: 400, updated: 5)
        m3uEpisode("m-d1", seriesKey: "s-b", number: 2, position: 500, updated: 6)
        world.episodeRow("m-d1", seriesKey: "s-c", group: "H", season: 1, number: 2)       // dieselbe Kennung in s-c
        let reading = try await readDirectory()
        #expect(reading.foreign[pair(1, 2)] == nil, "nicht eindeutig: keine erste Zeile genommen")
        #expect(reading.foreign[pair(1, 1)]?.streamID == "m-b1")
    }

    @Test func esm5FehlendeKatalogzeileFehlt() async throws {
        threeIdentities()
        m3uEpisode("m-b1", seriesKey: "s-b", number: 1, position: 400, updated: 5)
        m3uEpisode("m-b2", seriesKey: "s-b", number: 2, position: 500, updated: 6, catalog: false)
        let reading = try await readDirectory()
        #expect(reading.foreign.keys.sorted { $0.episode < $1.episode } == [pair(1, 1)])
    }

    @Test func esm6DieFormenSindGetrennt() async throws {
        threeIdentities()
        threeVersions()
        // M3U-Entry: Eine Zeile MIT Elternserie (Xtream-Form), auch mit passender Katalogzeile, ist keine M3U-Folge.
        m3uEpisode("m-b1", seriesKey: "s-b", number: 1, position: 400, updated: 5)
        world.episodeRow("x-b2", seriesKey: "s-b", group: "G", season: 1, number: 2)
        world.progress("x-b2", parent: "b", season: 1, number: 2, key: "t:1", position: 500, updated: 6)
        #expect(try await readDirectory().foreign.keys.sorted { $0.episode < $1.episode } == [pair(1, 1)])
        // Xtream-Entry: Eine Zeile OHNE Elternserie (M3U-Form) ist keine Xtream-Folge.
        let xtream = try await read()
        #expect(xtream.foreign.keys.sorted { $0.episode < $1.episode } == [pair(1, 2)], "nur die Zeile mit Elternserie")
        #expect(xtream.foreign[pair(1, 2)]?.streamID == "x-b2")
    }

    // MARK: - ESM7 bis ESM9

    @Test func esm7KeineListeUndKatalogbuendelHoechstensEinFuenfzigstel() async throws {
        threeIdentities()
        for number in 1...120 {
            m3uEpisode("m-b\(number)", seriesKey: "s-b", number: number, position: Double(number), updated: 5)
        }
        let tally = EpisodeStandTally()
        let reading = try await readDirectory(probe: tally.probe(generation: world.generation))
        #expect(reading.foreign.count == 120)
        #expect(tally.listCount == 0, "eine M3U-Seite liest nie eine Folgenliste")
        #expect(tally.chunks == [50, 50, 20], "Bündel zu 50: ⌈120/50⌉ Abrufe")
        #expect(tally.progress == 1)
        #expect(tally.identities == 2, "die Einstiegsidentität und die eine fremde Identität mit Kandidaten")
    }

    @Test func esm8VerzeichnisStempelWechseltInDerKlammerGibtOwn() async throws {
        threeIdentities()
        m3uEpisode("m-b1", seriesKey: "s-b", number: 1, position: 400, updated: 5)
        let (container, source) = (world.container, world.source)
        let tally = EpisodeStandTally()
        let probe = tally.probe(generation: world.generation, afterEvidence: {
            EpisodeStandWorld.unstampDirectory(container: container, source: source)
        })
        #expect(try await readDirectory(probe: probe) == .own, "ein Stempel, der in der Lesung abweicht, belegt nichts")
    }

    @Test func esm9EigeneVerzeichniszeileIstAusgeschlossen() async throws {
        threeIdentities()
        m3uEpisode("m-a1", seriesKey: "s-a", number: 1, position: 123, updated: 99)
        m3uEpisode("m-a2", seriesKey: "s-a", number: 2, position: 321, updated: 98)
        #expect(try await readDirectory(own: ["m-a1", "m-a2"]) == .own, "nur eigene Folgen: kein Fremdstand")
        m3uEpisode("m-b1", seriesKey: "s-b", number: 1, position: 400, updated: 5)
        let reading = try await readDirectory(own: ["m-a1", "m-a2"])
        #expect(reading.foreign.keys.sorted { $0.episode < $1.episode } == [pair(1, 1)])
        #expect(reading.foreign[pair(1, 1)]?.streamID == "m-b1", "auch der jüngere eigene Stand steht nie im Fremdstand")
    }

    // MARK: - ESM10, ESM11: alle Zeilen der Identität (F8)

    @Test(arguments: [nil, "t:1"] as [String?])
    func esm10ZweiteZeileDerFremdenIdentitaetMitAnderemTitelschluesselMachtDieFassungUnzaehlbar(storedKey: String?) async throws {
        threeIdentities()
        world.directory("s-b", group: "G", order: 8, key: "t:9")        // dieselbe Identität, anderer Titelschlüssel
        m3uEpisode("m-b1", seriesKey: "s-b", number: 1, position: 400, updated: 5, key: storedKey)
        m3uEpisode("m-c1", seriesKey: "s-c", group: "H", number: 2, position: 500, updated: 6, key: storedKey)
        let reading = try await readDirectory()
        #expect(reading.foreign[pair(1, 1)] == nil, "die Fassung zählt nicht")
        #expect(reading.foreign[pair(1, 2)]?.streamID == "m-c1", "die andere Fassung steht (positiv)")
    }

    @Test func esm11DasselbeAnDerEinstiegsidentitaetGibtOwn() async throws {
        threeIdentities()
        m3uEpisode("m-b1", seriesKey: "s-b", number: 1, position: 400, updated: 5)
        #expect(try await readDirectory().foreign[pair(1, 1)]?.streamID == "m-b1", "Kontrolle ohne zweite Zeile")
        world.directory("s-a", group: "G", order: 9, key: "t:9")        // der Einstieg trägt noch eine fremde Kennung
        #expect(try await readDirectory() == .own)
    }
}
