import Foundation
import Testing
@testable import IPTVDesignSystem

/// B-753: Der Negativspeicher der Poster-Ersatzkette.
///
/// Die erste Fassung merkte sich Fehlschlaege in einem nackten, unbegrenzten `Set` — jeder
/// Aussetzer galt fuer immer, und die Menge wuchs im 50.000-Titel-Katalog ungebremst. Diese
/// Suite haelt beide Korrekturen fest sowie die Regel, die sie zusammenhaelt.
@Suite struct PosterFailureMemoTests {
    private let start = ContinuousClock().now
    private let adresse = "https://anbieter.example/cover.png"

    /// Eine Antwort, die kein Bild ergibt, ist ein Urteil ueber die Adresse — sie laeuft nicht ab.
    /// Ein Ablauf braechte hier nur eine Kachel, die alle paar Minuten kurz leer wird.
    @Test func einDefinitiverFehlschlagLaeuftNichtAb() {
        var memo = PosterFailureMemo(transientLifetime: .seconds(60))
        memo.record(adresse, kind: .definitive, now: start)

        #expect(memo.isUnavailable(adresse, now: start))
        #expect(memo.isUnavailable(adresse, now: start.advanced(by: .seconds(86_400))))
    }

    /// **Der Kern.** Ein einzelner Netzaussetzer darf ein intaktes
    /// Anbieter-Cover nicht bis zum App-Neustart verdraengen.
    @Test func einEinzelnerAussetzerLaeuftAb() {
        var memo = PosterFailureMemo(transientLifetime: .seconds(300))
        memo.record(adresse, kind: .transient, now: start)

        #expect(memo.isUnavailable(adresse, now: start.advanced(by: .seconds(299))))
        #expect(memo.isUnavailable(adresse, now: start.advanced(by: .seconds(301))) == false)
    }

    /// Nach dem Ablauf bekommt die Adresse wieder Vorrang — genau das ist die Rueckkehr zur
    /// Entscheidung „Anbieter zuerst".
    @Test func nachDemAblaufZaehltDieAdresseWieder() {
        var memo = PosterFailureMemo(transientLifetime: .seconds(60), strikesUntilDefinitive: 5)
        memo.record(adresse, kind: .transient, now: start)
        #expect(memo.isUnavailable(adresse, now: start.advanced(by: .seconds(90))) == false)

        // Und ein spaeterer Aussetzer sperrt erneut, gerechnet ab SEINEM Zeitpunkt.
        memo.record(adresse, kind: .transient, now: start.advanced(by: .seconds(90)))
        #expect(memo.isUnavailable(adresse, now: start.advanced(by: .seconds(120))))
    }

    /// **Ohne diese Eskalation flackerte die Kachel.** Eine Adresse, die dauerhaft gar nicht
    /// antwortet, wuerde sonst bei jedem Ablauf erneut probiert: Kachel leer, Frist, wieder
    /// Ersatz.
    @Test func wiederholteAussetzerWerdenDauerhaft() {
        var memo = PosterFailureMemo(transientLifetime: .seconds(60), strikesUntilDefinitive: 2)
        memo.record(adresse, kind: .transient, now: start)
        memo.record(adresse, kind: .transient, now: start.advanced(by: .seconds(90)))

        #expect(memo.isUnavailable(adresse, now: start.advanced(by: .seconds(86_400))))
    }

    /// Im Zielszenario koennen Zehntausende Adressen durchlaufen.
    @Test func derSpeicherIstGedeckelt() {
        var memo = PosterFailureMemo(capacity: 100)
        for index in 0..<1_000 {
            memo.record("https://anbieter.example/\(index).png", kind: .definitive, now: start)
        }

        #expect(memo.count <= 100)
        // Verdraengt wird der aelteste Eintrag, nicht der neueste.
        #expect(memo.isUnavailable("https://anbieter.example/0.png", now: start) == false)
        #expect(memo.isUnavailable("https://anbieter.example/999.png", now: start))
    }

    /// Ein erneuter Vermerk darf einen Eintrag nicht nach hinten ruecken — sonst setzte sich eine
    /// dauerhaft sichtbare kaputte Kachel gegen alle anderen fest.
    @Test func einErneuterVermerkRuecktNichtNachHinten() {
        var memo = PosterFailureMemo(capacity: 2)
        memo.record("a", kind: .definitive, now: start)
        memo.record("b", kind: .definitive, now: start)
        memo.record("a", kind: .definitive, now: start)
        memo.record("c", kind: .definitive, now: start)

        #expect(memo.isUnavailable("a", now: start) == false, "a war zuerst da und geht zuerst.")
        #expect(memo.isUnavailable("c", now: start))
    }

    /// Der Wecker braucht die frueheste ausstehende Frist. Dauerhafte Eintraege haben keine,
    /// bereits abgelaufene zaehlen nicht mehr mit.
    @Test func diefruehesteAusstehendeFristWirdGemeldet() {
        var memo = PosterFailureMemo(transientLifetime: .seconds(300), strikesUntilDefinitive: 9)
        #expect(memo.nextExpiry(after: start) == nil, "Leer heisst: nichts zu wecken.")

        memo.record("spaet", kind: .transient, now: start.advanced(by: .seconds(100)))
        memo.record("frueh", kind: .transient, now: start)
        memo.record("dauerhaft", kind: .definitive, now: start)

        #expect(memo.nextExpiry(after: start) == start.advanced(by: .seconds(300)))
        // Ist die fruehe Frist durch, uebernimmt die spaete.
        #expect(
            memo.nextExpiry(after: start.advanced(by: .seconds(301)))
                == start.advanced(by: .seconds(400))
        )
        // Sind alle durch, bleibt nur der dauerhafte Eintrag — und der weckt niemanden.
        #expect(memo.nextExpiry(after: start.advanced(by: .seconds(500))) == nil)
    }

    /// `record` nennt die Frist des Eintrags, damit der Aufrufer den Wecker stellen kann, ohne
    /// den ganzen Speicher zu durchsuchen. Ein eskalierter oder definitiver Eintrag nennt `nil`.
    @Test func recordNenntDieFristDesEintrags() {
        var memo = PosterFailureMemo(transientLifetime: .seconds(300), strikesUntilDefinitive: 2)

        #expect(memo.record(adresse, kind: .transient, now: start) == start.advanced(by: .seconds(300)))
        #expect(memo.record(adresse, kind: .transient, now: start) == nil, "Eskaliert, also dauerhaft.")
        #expect(memo.record("anderes", kind: .definitive, now: start) == nil)
        #expect(memo.record("", kind: .transient, now: start) == nil)
    }

    /// Die leere Zeichenkette ist keine Adresse — sonst verwandelte ein Anbieter mit leerem
    /// Bildfeld jeden Titel ohne Bild in einen Eintrag.
    @Test func eineLeereAdresseWirdNichtVermerkt() {
        var memo = PosterFailureMemo()
        memo.record("", kind: .definitive, now: start)

        #expect(memo.count == 0)
        #expect(memo.isUnavailable("", now: start) == false)
        #expect(memo.isUnavailable(nil, now: start) == false)
    }

    /// Eine Schwelle unter eins wuerde die Unterscheidung sinnlos machen; ein Deckel unter eins
    /// ergaebe einen Speicher, der nichts behaelt, aber so tut.
    @Test func unsinnigeGrenzenWerdenAbgefangen() {
        var memo = PosterFailureMemo(capacity: 0, transientLifetime: .seconds(60), strikesUntilDefinitive: 0)
        memo.record(adresse, kind: .transient, now: start)

        #expect(memo.count == 1)
        #expect(memo.isUnavailable(adresse, now: start.advanced(by: .seconds(86_400))))
    }
}
