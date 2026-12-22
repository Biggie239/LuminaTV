import Testing
import Foundation
import IPTVModels
@testable import IPTVParsing

/// Der Abbruch mitten im Feed (B-612 PR 3).
///
/// **Warum der Parser das können muss:** Ein XMLTV-Feed kann mehrere hundert Megabyte haben. Ohne
/// diese Möglichkeit liest der Lauf ihn nach einem „Abbrechen" trotzdem vollständig zu Ende —
/// minutenlang, ohne dass irgendjemand das Ergebnis noch will.
///
/// **Warum das Modul dafür keine Nebenläufigkeit kennt:** `IPTVParsing` ist frei von I/O und von
/// Task-Annahmen (Modulgrenze). Der Parser weiß nicht, ob er in einer Task läuft; wer abbrechen
/// will, reicht sein Kriterium herein.
@Suite struct XMLTVParserAbortTests {
    private let feed = """
    <?xml version="1.0" encoding="UTF-8"?>
    <tv>
      <programme channel="das.de" start="20260801100000 +0000" stop="20260801110000 +0000">
        <title>Erste</title>
      </programme>
      <programme channel="das.de" start="20260801110000 +0000" stop="20260801120000 +0000">
        <title>Zweite</title>
      </programme>
      <programme channel="das.de" start="20260801120000 +0000" stop="20260801130000 +0000">
        <title>Dritte</title>
      </programme>
    </tv>
    """

    /// Der Kern: Nach dem Abbruch kommt nichts mehr — und der Fehler sagt „abgebrochen", nicht
    /// „kaputter Feed".
    @Test func einAbbruchHaeltAnUndMeldetSichAlsAbbruch() throws {
        var titel: [String] = []
        #expect(throws: XMLTVParseError.aborted) {
            try XMLTVParser().parse(
                Data(feed.utf8),
                onProgramme: { titel.append($0.title) },
                shouldAbort: { titel.count >= 2 }
            )
        }
        #expect(titel == ["Erste", "Zweite"])
    }

    /// **Die wichtigste Unterscheidung dieser Erweiterung.** Ein Abbruch darf nicht als
    /// `malformed` zurückkommen — sonst sähe ein abgebrochener Import aus wie ein kaputter Feed
    /// des Anbieters, und die Oberfläche meldete einen Fehler, den es nicht gibt.
    @Test func einAbbruchIstKeinFeedFehler() throws {
        var gefangen: Error?
        do {
            try XMLTVParser().parse(Data(feed.utf8), onProgramme: { _ in }, shouldAbort: { true })
        } catch {
            gefangen = error
        }
        #expect(gefangen as? XMLTVParseError == .aborted)
        #expect(gefangen as? XMLTVParseError != .malformed)
    }

    /// Das gelieferte Element gehört noch dem Aufrufer: Gefragt wird NACH dem Ausliefern, sonst
    /// hinge die Entscheidung an einem Programm, das er noch gar nicht gesehen hat.
    @Test func dasAusloesendeProgrammWirdNochGeliefert() throws {
        var titel: [String] = []
        #expect(throws: XMLTVParseError.aborted) {
            try XMLTVParser().parse(
                Data(feed.utf8),
                onProgramme: { titel.append($0.title) },
                shouldAbort: { titel.last == "Erste" }
            )
        }
        #expect(titel == ["Erste"])
    }

    /// **Der Abbruch darf nicht an der Datenqualität des Anbieters hängen**.
    /// Sendungen ohne verwertbare Startzeit werden verworfen — und der verwerfende Zweig
    /// fragte das Kriterium früher gar nicht. Ein Feed mit unlesbarem Datumsformat lief nach dem
    /// Abbruch also vollständig durch und meldete Erfolg.
    @Test func auchVerworfeneSendungenBrechenAb() throws {
        let kaputt = """
        <?xml version="1.0" encoding="UTF-8"?>
        <tv>
          <programme channel="das.de" start="voelliger unsinn"><title>Eins</title></programme>
          <programme channel="das.de" start="auch unsinn"><title>Zwei</title></programme>
          <programme channel="das.de" start="und noch mehr"><title>Drei</title></programme>
        </tv>
        """
        // `onSkippedProgramme` ist `@Sendable`, deshalb ein Zähler-Objekt statt einer lokalen
        // Variablen — der Parse-Lauf selbst bleibt synchron.
        final class Zaehler: @unchecked Sendable { var wert = 0 }
        let verworfen = Zaehler()
        #expect(throws: XMLTVParseError.aborted) {
            try XMLTVParser().parse(
                Data(kaputt.utf8),
                onProgramme: { _ in },
                onSkippedProgramme: { verworfen.wert += 1 },
                shouldAbort: { verworfen.wert >= 1 }
            )
        }
        #expect(verworfen.wert == 1, "nach der ersten verworfenen Sendung ist Schluss")
    }

    /// **Ein Feed ohne einzige Sendung muss trotzdem abbrechen können**.
    ///
    /// XMLTV-Feeds beginnen typischerweise mit Tausenden `<channel>`-Definitionen, bevor die erste
    /// Sendung kommt — und manche haben überhaupt keine Sendungen. Fragte nur der Programm-Zweig
    /// nach dem Abbruch, liefe er dort ins Leere, und der Parser äße sich durch hunderte Megabyte,
    /// die niemand mehr will.
    @Test func auchOhneJedeSendungBrichtDerParserAb() throws {
        let nurKanaele = """
        <?xml version="1.0" encoding="UTF-8"?>
        <tv>
          <channel id="a"><display-name>Eins</display-name></channel>
          <channel id="b"><display-name>Zwei</display-name></channel>
          <channel id="c"><display-name>Drei</display-name></channel>
        </tv>
        """
        final class Zaehler: @unchecked Sendable { var wert = 0 }
        let elemente = Zaehler()
        #expect(throws: XMLTVParseError.aborted) {
            try XMLTVParser().parse(
                Data(nurKanaele.utf8),
                onProgramme: { _ in },
                shouldAbort: {
                    elemente.wert += 1
                    return elemente.wert >= 2
                }
            )
        }
        #expect(elemente.wert == 2, "nach dem zweiten Element ist Schluss")
    }

    /// **Auch innerhalb eines sehr großen Textelements wird gefragt**.
    /// Ein aufgeblähtes `<desc>` erreicht lange kein Element-Ende — die Abfrage dort
    /// allein griffe erst, wenn der ganze Text gelesen ist.
    ///
    /// **Die Größe ist gemessen, nicht geraten:** `XMLParser` liefert 200 000 Zeichen in EINEM
    /// Aufruf; erst bei mehreren Megabyte zerlegt er sie (bei 5 MB in zehn Brocken). Ein kleinerer
    /// Testtext könnte deshalb gar nicht unterscheiden — die erste Fassung dieses Tests blieb aus
    /// genau diesem Grund grün, als die Textabfrage testweise entfernt wurde.
    ///
    /// Geprüft wird deshalb die **Zahl der Abfragen**: Ohne Textabfrage gäbe es genau drei (die
    /// drei Element-Enden), mit ihr deutlich mehr.
    @Test func auchInnerhalbEinesGrossenTextelementsWirdGefragt() throws {
        let riesigerText = String(repeating: "x", count: 5_000_000)
        let feed = """
        <?xml version="1.0" encoding="UTF-8"?>
        <tv><programme channel="das.de" start="20260801100000 +0000"><desc>\(riesigerText)</desc>\
        </programme></tv>
        """
        final class Zaehler: @unchecked Sendable { var wert = 0 }
        let abfragen = Zaehler()
        var gelieferte = 0
        try XMLTVParser().parse(
            Data(feed.utf8),
            onProgramme: { _ in gelieferte += 1 },
            shouldAbort: {
                abfragen.wert += 1
                return false
            }
        )
        #expect(gelieferte == 1, "ohne Abbruch läuft der Feed normal durch")
        #expect(
            abfragen.wert > 3,
            "mehr Abfragen als Element-Enden — also wird auch beim Textsammeln gefragt"
        )
    }

    /// Gegenprobe: Ohne Abbruch-Kriterium (der Bestandsfall) ändert sich nichts.
    @Test func ohneKriteriumLaeuftDerFeedVollstaendigDurch() throws {
        var titel: [String] = []
        try XMLTVParser().parse(Data(feed.utf8), onProgramme: { titel.append($0.title) })
        #expect(titel == ["Erste", "Zweite", "Dritte"])
    }

    /// Und ein Kriterium, das nie zutrifft, verhält sich wie gar keins — der Rückruf allein
    /// bricht nichts ab.
    @Test func einNieZutreffendesKriteriumAendertNichts() throws {
        var titel: [String] = []
        try XMLTVParser().parse(
            Data(feed.utf8), onProgramme: { titel.append($0.title) }, shouldAbort: { false }
        )
        #expect(titel == ["Erste", "Zweite", "Dritte"])
    }
}
