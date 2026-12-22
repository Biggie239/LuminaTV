import Testing
import Foundation
@testable import IPTVSync

/// B-908 P5b-2a (Plan §29.17.3, Korrektur B3): Die Runden der Stern-Geste. `accept` ist der verbindliche Annahmepunkt.
@Suite struct TitleFavoriteRoundsTests {
    @Test func eineNeueRundeIstDieJuengsteUndEineAeltereNicht() {
        let rounds = TitleFavoriteRounds()
        let first = rounds.begin()
        #expect(rounds.isCurrent(first))
        let second = rounds.begin()
        #expect(rounds.isCurrent(second))
        #expect(!rounds.isCurrent(first), "ein neuerer Tipp entwertet ältere Runden")
    }

    @Test func einFassungswechselZiehtAlleBisherigenRundenZurueckUndEineNeueGiltWieder() {
        let rounds = TitleFavoriteRounds()
        let before = rounds.begin()
        rounds.retire()
        #expect(!rounds.isCurrent(before))
        let after = rounds.begin()
        #expect(rounds.isCurrent(after), "eine nach dem Wechsel begonnene Runde gilt")
        #expect(!rounds.isCurrent(before))
    }

    @Test func acceptNimmtGenauEinmalAnUndMerktDieAnnahme() {
        let rounds = TitleFavoriteRounds()
        let round = rounds.begin()
        #expect(!rounds.wasAccepted(round))
        #expect(rounds.accept(round))
        #expect(rounds.wasAccepted(round))
        #expect(!rounds.accept(round), "dieselbe Runde wird nicht zweimal angenommen")
    }

    @Test func einWechselVorDerAnnahmeLehntAb() {
        let rounds = TitleFavoriteRounds()
        let superseded = rounds.begin()
        _ = rounds.begin()
        #expect(!rounds.accept(superseded))
        #expect(!rounds.wasAccepted(superseded))

        let retired = rounds.begin()
        rounds.retire()
        #expect(!rounds.accept(retired))
        #expect(!rounds.wasAccepted(retired))
    }

    @Test func einWechselNachDerAnnahmeNimmtSieNichtZurueck() {
        let rounds = TitleFavoriteRounds()
        let round = rounds.begin()
        #expect(rounds.accept(round))
        rounds.retire()
        _ = rounds.begin()
        #expect(rounds.wasAccepted(round), "ein angenommener Schreibvorgang darf abschließen")
        #expect(!rounds.isCurrent(round))
    }

    @Test func eineRundeEinerFremdenZelleWirdAbgelehntDieEigeneBleibtAnnehmbar() {
        let own = TitleFavoriteRounds()
        let foreign = TitleFavoriteRounds()
        let ownRound = own.begin()
        let foreignRound = foreign.begin()
        // Gleiche Rundennummer (jeweils die erste), verschiedene Zellen.
        #expect(!own.isCurrent(foreignRound))
        #expect(!own.accept(foreignRound), "die fremde Runde wird nicht angenommen")
        #expect(!own.wasAccepted(foreignRound))
        #expect(own.isCurrent(ownRound), "die eigene Runde gilt weiter")
        #expect(own.accept(ownRound), "und ist danach noch annehmbar")
        #expect(!foreign.wasAccepted(foreignRound), "die fremde Zelle hat nichts angenommen")
        #expect(foreign.accept(foreignRound))
    }
}
