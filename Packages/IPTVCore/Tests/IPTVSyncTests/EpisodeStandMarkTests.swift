import Testing
import Foundation
import SwiftData
import IPTVModels
@testable import IPTVSync

/// B-908 P5d-3b: Der Leser gibt die Ausblendungsmarke seines Versuchs mit dem Ergebnis zurück — die Menge
/// `HiddenGroupKey` der Quelle (Art Serie), die der Versuch selbst gelesen hat, in derselben Form wie der Stempel der Seite.
@MainActor
@Suite struct EpisodeStandMarkTests: EpisodeStandBed {
    let world: EpisodeStandWorld

    init() throws {
        world = try EpisodeStandWorld()
    }

    private func directoryStand() async throws -> TitleEpisodeStandReading {
        world.directory("s-a", group: "G", order: 1)
        world.directory("s-b", group: "H", order: 2)
        world.episodeRow("m-b1", seriesKey: "s-b", group: "H", season: 1, number: 1)
        world.progress("m-b1", parent: nil, season: 1, number: 1, position: 400, updated: 5)
        return try await read(world.directoryEntry(), directoryTitleKey: EpisodeStandWorld.titleKey)
    }

    @Test func markeLeerOhneAusblendung() async throws {
        let reading = try await directoryStand()
        #expect(reading.foreign.count == 1, "der Stand der freien Fassung steht")
        #expect(reading.hiddenGroups == [], "die Marke des Versuchs ist die leere Menge")
    }

    @Test func markeEnthaeltDieAusgeblendeteGruppeAuchOhneGruppe() async throws {
        world.hide("X")
        world.hide(nil)
        let reading = try await directoryStand()
        #expect(reading.hiddenGroups == [world.groupKey("X"), world.groupKey(nil)], "dieselbe Schlüsselart wie der Stempel, mit „Ohne Gruppe“")
        #expect(reading.foreign.count == 1, "die ausgeblendete Gruppe X gehört nicht zum Deck; H steht")
    }

    @Test func markeGehoertZumVersuchNichtZurGleichheit() async throws {
        let reading = try await directoryStand()
        let plain = TitleEpisodeStandReading(foreign: reading.foreign, withheld: reading.withheld)
        #expect(reading == plain, "die Marke zählt nicht zur Gleichheit zweier Lesungen")
        #expect(reading.hiddenGroups != nil && plain.hiddenGroups == nil)
    }
}
