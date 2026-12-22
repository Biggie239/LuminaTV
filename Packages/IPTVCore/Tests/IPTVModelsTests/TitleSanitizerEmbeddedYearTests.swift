import Testing
@testable import IPTVModels

/// B-760: Hinter dem Klammer-Jahr endet der Werktitel. Alle Beispiele stammen aus der
/// Auszählung vom 2026-09-02 an den echten Playlists der beiden Testquellen.
struct TitleSanitizerEmbeddedYearTests {
    @Test func suchtitelEndetAmEingebettetenJahr() {
        #expect(TitleSanitizer.cleaned("The Hunted (2003) BENICIO DEL TORO") == "The Hunted")
        #expect(TitleSanitizer.cleaned("Up 4K (2009) PIXAR") == "Up")
        #expect(TitleSanitizer.cleaned("Pamfir (2022) (UKRAINIAN ENG-SUB)") == "Pamfir")
        #expect(TitleSanitizer.cleaned("Idiots Deluxe (1945) (Color) THREE STOOGES") == "Idiots Deluxe")
        #expect(TitleSanitizer.cleaned("Big Eyes (2014) - TIM BURTON") == "Big Eyes")
        #expect(TitleSanitizer.cleaned("The Living Daylights 4K (1987) JAMES BOND 16") == "The Living Daylights")
    }

    @Test func dasJahrKommtAusDerMitteStattVerlorenZuGehen() {
        #expect(TitleSanitizer.yearHint("The Hunted (2003) BENICIO DEL TORO") == 2003)
        #expect(TitleSanitizer.yearHint("Up 4K (2009) PIXAR") == 2009)
        #expect(TitleSanitizer.yearHint("Pamfir (2022) (UKRAINIAN ENG-SUB)") == 2022)
        #expect(TitleSanitizer.yearHint("Idiots Deluxe (1945) (Color) THREE STOOGES") == 1945)
    }

    /// Der Anhang ist Anbieter-Innenleben — dieselbe Klasse wie die Präfixe aus B-716.
    /// Qualität und Jahr bleiben stehen, weil die Kachel sonst Fassungen vermengt.
    @Test func sichtbarerTitelEndetHinterDemJahr() {
        #expect(TitleSanitizer.displayTitle("The Hunted (2003) BENICIO DEL TORO") == "The Hunted (2003)")
        #expect(TitleSanitizer.displayTitle("Up 4K (2009) PIXAR") == "Up 4K (2009)")
        #expect(TitleSanitizer.displayTitle("EN - Big Eyes (2014) - TIM BURTON") == "Big Eyes (2014)")
        #expect(TitleSanitizer.displayTitle("4K-DE - Proud (2026) (PL)") == "Proud 4K (2026)")
    }

    /// Ein Jahr am Titelende ist die bekannte Form aus B-724/B-725 und bleibt unberührt.
    @Test func jahrAmEndeBleibtWieBisher() {
        #expect(TitleSanitizer.cleaned("Cinderella (2021)") == "Cinderella")
        #expect(TitleSanitizer.cleaned("Elle (CA) (2026)") == "Elle (CA)")
        #expect(TitleSanitizer.displayTitle("The Office (US) (2005)") == "The Office (US) (2005)")
        #expect(TitleSanitizer.displayTitle("Elle (2026) (CA)") == "Elle (2026)")
    }

    /// **Die Folgennummer wiegt schwerer als das Plakat.** Eine Episodenzeile im
    /// Download-Regal zeigt `S01 E01` hinter dem Jahr; ein Schnitt am Jahr nähme ihr genau
    /// die Angabe, für die sie da ist. Der Serienweg braucht die Regel ohnehin nicht — er
    /// trennt den Serientitel schon vorher am Marker ab (`SeriesGrouping.derive`).
    @Test func vorEinerFolgennummerWirdNichtGeschnitten() {
        #expect(TitleSanitizer.displayTitle("Proud (2026) (PL) S01 E01") == "Proud (2026) (PL) S01 E01")
        #expect(TitleSanitizer.cleaned("Proud (2026) (PL) S01 E01") == "Proud (2026) (PL) S01 E01")
        #expect(TitleSanitizer.displayTitle("Ride or Die (2026) S2E10") == "Ride or Die (2026) S2E10")
    }

    /// Der Schnitt braucht einen Titel VOR dem Jahr und eine plausible Jahreszahl.
    /// Ohne beides bliebe entweder nichts übrig oder es fiele ein echter Titelbestandteil.
    @Test func schnittNurMitTitelDavorUndPlausiblemJahr() {
        #expect(TitleSanitizer.cleaned("(2003) BENICIO DEL TORO") == "(2003) BENICIO DEL TORO")
        #expect(TitleSanitizer.cleaned("Zimmer (1234) im Hotel") == "Zimmer (1234) im Hotel")
        #expect(TitleSanitizer.cleaned("Apollo (13) Mission") == "Apollo (13) Mission")
        #expect(TitleSanitizer.displayTitle("(2003) BENICIO DEL TORO") == "(2003) BENICIO DEL TORO")
        // Nur eine Qualitätsangabe vor dem Jahr ist kein Titel — ein leerer Suchschlüssel
        // hieße „gar nicht nachschlagen", nicht „ohne Jahr suchen".
        #expect(TitleSanitizer.cleaned(" 4K (2006) JAMES BOND 22") == "(2006) JAMES BOND 22")
    }

    /// Die Zusage aus B-716 gilt weiter: Zwei Fassungen desselben Films dürfen nicht denselben
    /// Namen bekommen. Steht die Qualität hinter dem Jahr, wandert sie davor — statt zu fallen.
    @Test func qualitaetAusDemAnhangWirdGerettet() {
        #expect(TitleSanitizer.displayTitle("The Pitt (2025) 4K") == "The Pitt 4K (2025)")
        #expect(TitleSanitizer.displayTitle("Run Away (2026) (GB) 4K") == "Run Away 4K (2026)")
        #expect(TitleSanitizer.displayTitle("Magazine Dreams (2025) (4K)") == "Magazine Dreams 4K (2025)")
        #expect(
            TitleSanitizer.displayTitle("Shaun The Sheep (2007) (GB) (FHD HEVC)")
                == "Shaun The Sheep FHD HEVC (2007)"
        )
        // Der Suchschlüssel wirft Qualität ohnehin weg — daran ändert die Rettung nichts.
        #expect(TitleSanitizer.cleaned("The Pitt (2025) 4K") == "The Pitt")
    }

    /// `(MULTI SUB)` ist ein Sprachhinweis, keine Fassungsangabe — auch wenn sein erstes Wort
    /// in der Qualitätsliste steht. Ein Bruchstück zurückzuschreiben ergäbe `The Dink MULTI`.
    @Test func gemischteKlammergruppeWirdNichtGerettet() {
        #expect(TitleSanitizer.displayTitle("The Dink (2026) (MULTI SUB)") == "The Dink (2026)")
        #expect(TitleSanitizer.displayTitle("Passenger (2026) (MULTI SUB)") == "Passenger (2026)")
    }

    /// Gegenprobe an der zweiten Testquelle: Dort kommt die Form gemessen nicht vor
    /// (0 von 16.695 eindeutigen Suchnamen), und echte Untertitel dürfen nicht fallen.
    @Test func echteUntertitelBleibenUnberuehrt() {
        #expect(TitleSanitizer.cleaned("Rush - Alles für den Sieg (2013)") == "Rush - Alles für den Sieg")
        #expect(
            TitleSanitizer.displayTitle("Das Parfum - Die Geschichte eines Mörders (2006)")
                == "Das Parfum - Die Geschichte eines Mörders (2006)"
        )
        #expect(TitleSanitizer.cleaned("Mortal Kombat: The Journey Begins (1995)") == "Mortal Kombat: The Journey Begins")
    }
}
