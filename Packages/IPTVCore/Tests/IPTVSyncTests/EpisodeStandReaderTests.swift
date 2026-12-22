import Testing
import Foundation
import SwiftData
import IPTVModels
@testable import IPTVSync

/// B-908 P5d-2 (Plan §29.29.4, ES1 bis ES5h, ES7, ES8, ES13 bis ES15, ES17): der Folgenstand-Leser für die **Xtream-Form**
/// ohne Belegregel (die Folgenlisten stehen in `EpisodeStandEvidenceTests`). Der Einstieg ist die Serie „a“; die Fassungen
/// „a“, „b“, „c“ tragen die Kennung „t:1“. Eigene Folgen heißen „a1“, „a2“, fremde „b1“, „b2“, „c1“ (Kennung = Serie + Nummer).
@MainActor
@Suite struct EpisodeStandReaderTests: EpisodeStandBed {
    let world: EpisodeStandWorld

    init() throws {
        world = try EpisodeStandWorld()
    }

    // MARK: - ES1 bis ES3: Tor, Schalter, Einstieg, alles gesperrt, eine Fassung

    @Test func es1TorSchalterUndFilmEinstiegGebenOwnOhneJedeAbfrage() async throws {
        threeVersions()
        foreignEpisode("b1", parent: "b")
        let tally = EpisodeStandTally()
        let probe = tally.probe(generation: world.generation)
        #expect(try await read(open: false, probe: probe) == .own)
        #expect(try await read(enabled: false, probe: probe) == .own)
        #expect(try await read(.film(sourceID: world.source, streamID: "a"), probe: probe) == .own)
        #expect(try await read(world.directoryEntry(), directoryTitleKey: nil, probe: probe) == .own)
        #expect(try await read(world.directoryEntry(), directoryTitleKey: "", probe: probe) == .own)
        #expect(tally.markers == 0 && tally.attempts == 0 && tally.progress == 0, "unterhalb der Fassade kein Zugriff")
        // Kontrolle: derselbe Aufbau mit offenem Tor liest.
        let reading = try await read(probe: probe)
        #expect(reading.foreign[pair(1, 1)]?.streamID == "b1")
        #expect(tally.attempts == 1 && tally.progress == 1)
    }

    @Test func es2AllesGesperrtGibtOwnOhneAbfrage() async throws {
        threeVersions()
        foreignEpisode("b1", parent: "b")
        let tally = EpisodeStandTally()
        #expect(try await read(locks: .lockEverything, probe: tally.probe(generation: world.generation)) == .own)
        #expect(tally.markers == 0 && tally.attempts == 0 && tally.progress == 0)
    }

    @Test func es3EineFassungIstSchnellwegOhneFortschrittsabruf() async throws {
        world.version("a", order: 1)
        foreignEpisode("b1", parent: "b")
        world.progress("a1", parent: "a", number: 1, position: 100, updated: 1)
        let tally = EpisodeStandTally()
        #expect(try await read(own: ["a1"], probe: tally.probe(generation: world.generation)) == .own)
        #expect(tally.attempts == 1, "ein Versuch der Klammer (das Deck wurde gelesen)")
        #expect(tally.progress == 0, "ohne zweite Fassung kein Fortschrittsabruf")
    }

    // MARK: - ES4: der jüngste fremde Stand je Paar

    @Test func es4JeFolgeGewinntDerJuengsteStandDerFremdenFassungen() async throws {
        threeVersions()
        foreignEpisode("b1", parent: "b", number: 1, position: 100, updated: 5)
        foreignEpisode("c1", parent: "c", number: 1, position: 200, updated: 9)
        foreignEpisode("b2", parent: "b", number: 2, position: 400, updated: 7)
        let reading = try await read()
        #expect(reading.foreign.count == 2)
        let first = try #require(reading.foreign[pair(1, 1)])
        #expect(first.streamID == "c1" && first.positionSeconds == 200 && first.durationSeconds == 2400 && !first.finished)
        #expect(first.updatedAt == Date(timeIntervalSince1970: 1_000_009))
        #expect(reading.foreign[pair(1, 2)]?.streamID == "b2")
        #expect(reading.withheld.isEmpty)
    }

    // MARK: - ES5a bis ES5e: Sperre und Ausblendung

    private func lockedWorld() {
        threeVersions()
        world.version("x", group: "Gesperrt", order: 4)
        foreignEpisode("b1", parent: "b", position: 100, updated: 5)
        foreignEpisode("x1", parent: "x", position: 900, updated: 20)
    }

    @Test func es5aFassungInGesperrterKategorieHatKeineFolgenImStand() async throws {
        lockedWorld()
        let locked = try await read(locks: world.enforced(locked: ["Gesperrt"]))
        #expect(locked.foreign[pair(1, 1)]?.streamID == "b1", "die freie Fassung steht (positiv)")
        #expect(locked.foreign[pair(1, 1)]?.positionSeconds == 100)
    }

    @Test func es5bOhneGreifendeSperreOderMitAusnahmeKehrtDieFassungZurueck() async throws {
        threeVersions()
        world.version("x", group: "Spezial", order: 4)
        world.groupRow("Spezial", count: 10, adult: 8)
        foreignEpisode("b1", parent: "b", position: 100, updated: 5)
        foreignEpisode("x1", parent: "x", position: 900, updated: 20)
        #expect(try await read(locks: world.enforced()).foreign[pair(1, 1)]?.streamID == "b1", "erkannt und gesperrt: weg")
        #expect(try await read(locks: world.enforced(exempt: ["Spezial"])).foreign[pair(1, 1)]?.streamID == "x1")
        #expect(try await read(locks: .unlocked).foreign[pair(1, 1)]?.streamID == "x1")
        #expect(try await read(locks: .off).foreign[pair(1, 1)]?.streamID == "x1")
    }

    @Test func es5cEinzelnGesperrteSerieHatKeineFolgenImStand() async throws {
        lockedWorld()
        #expect(try await read(locks: world.enforced(channels: ["x"])).foreign[pair(1, 1)]?.streamID == "b1")
        #expect(try await read(locks: .off).foreign[pair(1, 1)]?.streamID == "x1", "ohne Sperre sichtbar")
    }

    @Test func es5dDubletteDerSerieInGesperrterKategorieIstStrengFrei() async throws {
        threeVersions()
        world.version("y", group: "Frei", order: 4)
        world.version("y", group: "Gesperrt", order: 5)
        foreignEpisode("b1", parent: "b", position: 100, updated: 5)
        foreignEpisode("y1", parent: "y", position: 900, updated: 20)
        #expect(try await read(locks: world.enforced(locked: ["Gesperrt"])).foreign[pair(1, 1)]?.streamID == "b1")
        #expect(try await read(locks: .off).foreign[pair(1, 1)]?.streamID == "y1")
    }

    @Test func es5eAusgeblendeteKategorieHatKeineFolgenImStand() async throws {
        threeVersions()
        world.version("z", group: "Versteckt", order: 4)
        foreignEpisode("b1", parent: "b", position: 100, updated: 5)
        foreignEpisode("z1", parent: "z", position: 900, updated: 20)
        world.hide("Versteckt")
        #expect(try await read().foreign[pair(1, 1)]?.streamID == "b1", "die Ausblendung gilt auch ohne Sperre")
    }

    // MARK: - ES5f bis ES5h: Einzelsperre der Folge (F1)

    @Test func es5fEinzelnGesperrteFolgeFehltObwohlDieElternserieFreiIst() async throws {
        threeVersions()
        foreignEpisode("b1", parent: "b", number: 1, position: 100, updated: 5)
        foreignEpisode("b2", parent: "b", number: 2, position: 400, updated: 7)
        let reading = try await read(locks: world.enforced(channels: ["b1"]))
        #expect(reading.foreign[pair(1, 1)] == nil, "die gesperrte Folge steht nicht im Stand")
    }

    @Test func es5gGeschwisterfolgeDerFreienElternserieStehtUndDieArtGiltNurFuerDieSerie() async throws {
        threeVersions()
        foreignEpisode("b1", parent: "b", number: 1, position: 100, updated: 5)
        foreignEpisode("b2", parent: "b", number: 2, position: 400, updated: 7)
        let sibling = try await read(locks: world.enforced(channels: ["b1"]))
        #expect(sibling.foreign[pair(1, 2)]?.streamID == "b2", "Gegenprobe: die freie Geschwisterfolge steht")
        #expect(sibling.foreign[pair(1, 2)]?.positionSeconds == 400)
        // Dieselbe Kennung als Film gesperrt ist ein anderes Ziel (Sperren gelten je Art).
        let otherKind = try await read(locks: world.enforced(channels: ["b1"], channelKind: .vod))
        #expect(otherKind.foreign[pair(1, 1)]?.streamID == "b1")
        // Ohne greifende Sperrliste gilt die Einzelsperre nicht.
        #expect(try await read(locks: .unlocked).foreign[pair(1, 1)]?.streamID == "b1")
    }

    @Test func es5hXtreamFormFragtKeinenKatalogUnterDerFolgenKennungUndEineFremdeSerieAendertNichts() async throws {
        threeVersions()
        foreignEpisode("b1", parent: "b", number: 1, position: 100, updated: 5)
        foreignEpisode("b2", parent: "b", number: 2, position: 400, updated: 7)
        // Eine fremde Katalogserie trägt zufällig dieselbe Zahl wie die Folge b1 — einmal frei, einmal gesperrt.
        world.version("b1", group: "Gesperrt", order: 9, key: "t:99")
        let tally = EpisodeStandTally()
        let gesperrteSerie = try await read(
            locks: world.enforced(locked: ["Gesperrt"]), probe: tally.probe(generation: world.generation)
        )
        #expect(gesperrteSerie.foreign[pair(1, 1)]?.streamID == "b1", "die Zahl der Folge hat keine Serie nachgeschlagen")
        #expect(tally.chunks.isEmpty, "keine Katalogabfrage unter Folgen-Kennungen")
        // Gegenrichtung: eine freie Fremdserie macht die einzeln gesperrte Folge nicht frei.
        let freieSerie = try await read(locks: world.enforced(locked: [], channels: ["b1"]))
        #expect(freieSerie.foreign[pair(1, 1)] == nil)
        #expect(freieSerie.foreign[pair(1, 2)]?.streamID == "b2")
    }

    // MARK: - ES7, ES8: offene Werte, Elternserie, Kennung

    @Test func es7OffenesPaarInDuplikatenFehltEineFaltungDerGleichenNicht() async throws {
        threeVersions()
        foreignEpisode("b1", parent: "b", number: 1, position: 100, updated: 5)
        foreignEpisode("b1", parent: "b", number: 2, position: 100, updated: 6)   // widerspricht: Paar offen
        foreignEpisode("c1", parent: "c", number: 3, position: 100, updated: 5)
        foreignEpisode("c1", parent: "c", number: 3, position: 500, updated: 8)   // gleiches Paar: gefaltet
        let reading = try await read()
        #expect(reading.foreign[pair(1, 1)] == nil && reading.foreign[pair(1, 2)] == nil, "offen statt falsch")
        #expect(reading.foreign[pair(1, 3)]?.positionSeconds == 500, "der jüngere der gleichen Duplikate gewinnt")
    }

    @Test func es8ElternserieKennungUndDeckBestimmenDieZurechnung() async throws {
        threeVersions()
        foreignEpisode("c1", parent: "c", number: 5, position: 777, updated: 5)
        // Widersprüchliche Elternserie in Duplikaten: offen.
        foreignEpisode("b1", parent: "b", number: 1, updated: 5)
        foreignEpisode("b1", parent: "c", number: 1, updated: 6)
        // Elternserie nicht im Deck.
        foreignEpisode("q1", parent: "q", number: 2, updated: 5)
        // Fremde gespeicherte Kennung.
        world.progress("b3", parent: "b", season: 1, number: 3, key: "t:9", updated: 5)
        // Gespeicherte Kennung leer: Eine Xtream-Folge ohne gesetzte Kennung ist kein Kandidat (ES19).
        world.progress("b4", parent: "b", season: 1, number: 4, key: nil, position: 640, updated: 5)
        // Offene Kennung in Duplikaten.
        world.progress("b6", parent: "b", season: 1, number: 6, key: "t:1", updated: 5)
        world.progress("b6", parent: "b", season: 1, number: 6, key: "t:9", updated: 6)
        let reading = try await read()
        #expect(reading.foreign.keys.sorted { $0.episode < $1.episode } == [pair(1, 5)])
        #expect(reading.foreign[pair(1, 5)]?.positionSeconds == 777)
    }

    // MARK: - ES13 bis ES15

    @Test func es13FolgenDerEigenenFassungStehenNieImFremdstand() async throws {
        threeVersions()
        world.progress("a1", parent: "a", number: 1, position: 123, updated: 99)
        foreignEpisode("b1", parent: "b", number: 1, position: 456, updated: 5)
        let reading = try await read(own: ["a1"])
        #expect(reading.foreign[pair(1, 1)]?.streamID == "b1", "der jüngere eigene Stand ist nicht Sache des Lesers")
        #expect(!reading.foreign.values.contains { $0.streamID == "a1" })
        world.progress("a2", parent: "a", number: 2, position: 321, updated: 50)
        #expect(try await read(own: ["a1", "a2"]).foreign[pair(1, 2)] == nil, "nur eigene Folgen: kein Fremdstand")
    }

    @Test func es14AndereQuelleUndAndereArtZaehlenNicht() async throws {
        threeVersions()
        world.progress("b1", parent: "b", number: 1, updated: 5, sourceID: UUID())
        world.progress("c1", parent: "c", number: 2, updated: 5, kind: .vod)
        foreignEpisode("c3", parent: "c", number: 3, position: 640, updated: 5)
        let reading = try await read()
        #expect(reading.foreign.keys.sorted { $0.episode < $1.episode } == [pair(1, 3)])
        #expect(reading.foreign[pair(1, 3)]?.positionSeconds == 640)
    }

    @Test func es15FremdeFertigeFolgeIstEinStandMitFertigmarke() async throws {
        threeVersions()
        foreignEpisode("b1", parent: "b", number: 1, position: 2400, updated: 5, finished: true)
        let stand = try #require(try await read().foreign[pair(1, 1)])
        #expect(stand.finished && stand.streamID == "b1")
    }

    @Test func es19XtreamFolgeBrauchtEineGesetzteTitelkennung() async throws {
        threeVersions()
        // Elternserie und Paar, aber keine Titelkennung: kein Kandidat (die Serien-Kennung könnte wiederverwendet sein).
        world.progress("b1", parent: "b", season: 1, number: 1, key: nil, position: 111, updated: 9)
        foreignEpisode("c1", parent: "c", number: 2, position: 222, updated: 5)
        let reading = try await read()
        #expect(reading.foreign[pair(1, 1)] == nil)
        #expect(reading.foreign[pair(1, 2)]?.positionSeconds == 222, "Gegenprobe: mit Kennung steht der Stand")
    }

    // MARK: - ES17: Fehler werfen

    @Test func es17UnsteterMarkerWirftWieBeimDeckLeser() async throws {
        threeVersions()
        foreignEpisode("b1", parent: "b")
        let unstable: ChannelFetch.GenerationReader = { _, _ in UUID() }
        let tally = EpisodeStandTally()
        do {
            _ = try await read(probe: tally.probe(generationReader: unstable))
            Issue.record("erwartet: der Marker bleibt unstet, der Leser wirft")
        } catch let error as ChannelCacheError {
            #expect(error == .inconsistentRead)
        }
        #expect(tally.attempts == 3, "drei Versuche der Klammer, dann Aufgabe")
        #expect(tally.progress == 0, "ohne stabiles Deck (jede Lesung eine andere Generation) kein Fortschrittsabruf")
    }
}
