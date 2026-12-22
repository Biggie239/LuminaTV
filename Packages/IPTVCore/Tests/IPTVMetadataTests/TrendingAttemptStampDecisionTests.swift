import Foundation
import Testing
@testable import IPTVMetadata

/// B-902 PR 6 (Form von B-828 übernommen) — die Entscheidungstabelle des Abrufstempels, mit der Frage „liegt eine anzeigbare
/// Liste vor?". Reine Funktion, ohne Netz.
@Suite("TrendingAttemptStamp.decision")
struct TrendingAttemptStampDecisionTests {
    let stempel = Date(timeIntervalSince1970: 1_792_000_000) // 2026-10-14 17:46 UTC
    let pause = TMDBTrendingListLoader.retryPause
    var utc: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .gmt
        return calendar
    }

    private func entscheidung(
        erfolg: Bool, nach sekunden: TimeInterval, liste: Bool
    ) -> TrendingAttemptStamp.Decision {
        TrendingAttemptStamp.decision(
            after: TrendingAttemptStamp(at: stempel, succeeded: erfolg),
            now: stempel.addingTimeInterval(sekunden), retryPause: pause, calendar: utc,
            hasDisplayableList: liste
        )
    }

    @Test func ohneStempelLaeuftEinLaufMitUndOhneListe() {
        for liste in [true, false] {
            #expect(TrendingAttemptStamp.decision(
                after: nil, now: stempel, retryPause: pause, calendar: utc, hasDisplayableList: liste
            ) == .run)
        }
    }

    @Test func erfolgHeuteMitListeUeberspringtBisZumNaechstenTag() {
        #expect(entscheidung(erfolg: true, nach: 3600, liste: true) == .skip)
        #expect(entscheidung(erfolg: true, nach: 5 * 3600 + 3000, liste: true) == .skip)
        #expect(entscheidung(erfolg: true, nach: 8 * 3600, liste: true) == .run, "nächster Kalendertag")
    }

    @Test func erfolgHeuteOhneListeLaeuftSofortAlsWiederherstellung() {
        #expect(entscheidung(erfolg: true, nach: 0, liste: false) == .runRecovery)
        #expect(entscheidung(erfolg: true, nach: 3600, liste: false) == .runRecovery)
        #expect(entscheidung(erfolg: true, nach: pause + 60, liste: false) == .runRecovery)
    }

    private func konto(
        runs: Int, successes: Int, recoveries: Int = 0, at: Date? = nil, succeeded: Bool = false
    ) -> TrendingAttemptStamp {
        TrendingAttemptStamp(
            at: at ?? stempel, succeeded: succeeded, day: utc.startOfDay(for: stempel), runs: runs,
            successes: successes, recoveries: recoveries
        )
    }

    private func entscheidung(_ stamp: TrendingAttemptStamp, nach sekunden: TimeInterval, liste: Bool) -> TrendingAttemptStamp.Decision {
        TrendingAttemptStamp.decision(
            after: stamp, now: stempel.addingTimeInterval(sekunden), retryPause: pause, calendar: utc,
            hasDisplayableList: liste
        )
    }

    /// Der Wiederherstellungslauf gilt je Kalendertag einmal — aus dem Tageskonto, nicht aus
    /// einem Zeitabstand.
    @Test func einBereitsGenutzterWiederherstellungslaufGiltFuerDenGanzenTag() {
        let genutzt = konto(runs: 2, successes: 1, recoveries: 1, succeeded: true)
        let abstaende: [TimeInterval] = [0, 60, pause - 1, pause, pause + 60]
        for sekunden in abstaende {
            #expect(entscheidung(genutzt, nach: sekunden, liste: false) == .skip, "nach \(sekunden) s")
        }
        #expect(entscheidung(konto(runs: 1, successes: 1, succeeded: true), nach: 60, liste: false) == .runRecovery)
    }

    @Test func einKontoVonGesternZaehltHeuteNichtUndAmFolgetagGiltWiederEinGewoehnlicherLauf() {
        let gestern = TrendingAttemptStamp(
            at: stempel.addingTimeInterval(-24 * 3600), succeeded: true,
            day: utc.startOfDay(for: stempel.addingTimeInterval(-24 * 3600)), runs: 5, successes: 2, recoveries: 1
        )
        #expect(entscheidung(gestern, nach: 0, liste: false) == .run)
        let genutzt = konto(runs: 2, successes: 1, recoveries: 1, succeeded: true)
        #expect(entscheidung(genutzt, nach: 8 * 3600, liste: false) == .run, "nächster Kalendertag")
    }

    /// Die Tageshöchstzahlen (zwei Erfolge, fünf Läufe) gelten vor der Fehlerpause.
    @Test func dieTageshoechstzahlenSperrenVorJederPausenregel() {
        #expect(entscheidung(konto(runs: 2, successes: 2, succeeded: true), nach: 60, liste: false) == .skip)
        #expect(entscheidung(konto(runs: 5, successes: 0), nach: pause + 60, liste: true) == .skip, "fünf Läufe")
        #expect(entscheidung(konto(runs: 4, successes: 0), nach: pause + 60, liste: true) == .run)
    }

    /// Eine zurückgestellte Uhr ändert nur den Zeitanker; das Konto bleibt, auch nach dem Neuverankern.
    @Test func eineZurueckgestellteUhrOeffnetKeinFrischesKonto() {
        let zweiErfolge = konto(runs: 2, successes: 2, at: stempel, succeeded: true)
        #expect(entscheidung(zweiErfolge, nach: -60, liste: false) == .skipAndReanchor)
        let neuVerankert = zweiErfolge.reanchored(at: stempel.addingTimeInterval(-60), calendar: utc)
        #expect(neuVerankert.succeeded == false, "als Fehlschlag verankert")
        #expect(neuVerankert.successes == 2 && neuVerankert.runs == 2)
        // Sechs Stunden später: die Fehlerpause ist um, das Konto sperrt trotzdem.
        #expect(TrendingAttemptStamp.decision(
            after: neuVerankert, now: stempel.addingTimeInterval(-60 + pause + 60), retryPause: pause, calendar: utc,
            hasDisplayableList: false
        ) == .skip)
    }

    @Test func eineUhrVonVorGesternLaesstDasKontoDesSpaeterenTagesGelten() {
        // Das Konto gehört zum Tag des Stempels; „jetzt" liegt Tage davor und wird nie zum frischen Konto.
        let voll = konto(runs: 5, successes: 0)
        let zurueck = TrendingAttemptStamp(at: stempel.addingTimeInterval(-3 * 24 * 3600), succeeded: false, day: voll.day, runs: 5)
        #expect(zurueck.account(on: stempel.addingTimeInterval(-3 * 24 * 3600), calendar: utc).runs == 5)
    }

    @Test func derStempelSpeichertDasTageskontoGetrenntVomZeitanker() throws {
        let name = "TrendingAttemptStampDecisionTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let stamp = konto(runs: 3, successes: 1, recoveries: 1, succeeded: true)
        stamp.write(to: defaults, key: "k")
        #expect(TrendingAttemptStamp.read(from: defaults, key: "k") == stamp)
    }

    @Test func eineBuchungErhoehtNurDasKontoUndVerankertAlsFehlschlag() {
        let vorher = konto(runs: 1, successes: 1, succeeded: true)
        let gebucht = TrendingAttemptStamp.booking(
            after: vorher, now: stempel.addingTimeInterval(60), recovery: true, calendar: utc
        )
        #expect(gebucht.runs == 2 && gebucht.successes == 1 && gebucht.recoveries == 1)
        #expect(gebucht.succeeded == false)
        #expect(gebucht.at == stempel.addingTimeInterval(60))
    }

    @Test func nachDemWiederherstellungslaufGiltDieGewoehnlichePauseNachFehlschlag() {
        // Der Lauf hat den Stempel als Fehlversuch verbucht: ohne Liste < 6 h skip, ab 6 h run.
        #expect(entscheidung(erfolg: false, nach: pause - 1, liste: false) == .skip)
        #expect(entscheidung(erfolg: false, nach: pause, liste: false) == .run)
    }

    @Test func erfolgAmVortagLaeuftOhneListeAlsGewoehnlicherLauf() {
        // Stempel 23:50 UTC, jetzt 00:10 am Folgetag: nicht „heute", also wie bisher ein Lauf.
        let spaet = stempel.addingTimeInterval(6 * 3600 + 4 * 60) // 23:50
        #expect(TrendingAttemptStamp.decision(
            after: TrendingAttemptStamp(at: spaet, succeeded: true),
            now: spaet.addingTimeInterval(20 * 60), retryPause: pause, calendar: utc,
            hasDisplayableList: false
        ) == .run)
    }

    @Test func fehlschlagBleibtUnveraendertUnabhaengigVonDerListe() {
        for liste in [true, false] {
            #expect(entscheidung(erfolg: false, nach: pause - 1, liste: liste) == .skip)
            #expect(entscheidung(erfolg: false, nach: pause, liste: liste) == .run)
        }
    }

    @Test func uhrRueckstellungBleibtUnveraendertUnabhaengigVonDerListe() {
        for liste in [true, false] {
            for erfolg in [true, false] {
                #expect(entscheidung(erfolg: erfolg, nach: -60, liste: liste) == .skipAndReanchor)
            }
        }
    }

    @Test func ohneAngabeGiltDieListeAlsVorhanden() {
        #expect(TrendingAttemptStamp.decision(
            after: TrendingAttemptStamp(at: stempel, succeeded: true),
            now: stempel.addingTimeInterval(3600), retryPause: pause, calendar: utc
        ) == .skip)
    }
}
