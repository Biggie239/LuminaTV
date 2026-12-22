import Testing
@testable import IPTVModels

/// Führende Anbieter-Präfixe (B-716, zweiter Anlauf).
///
/// Die Fälle stammen **nicht aus der Fantasie**, sondern aus einer Auszählung an 460.557 echten
/// Titeln eines realen Anbieters. Die Häufigkeiten stehen jeweils dabei, damit später erkennbar
/// ist, welcher Fall wie viel wiegt.
@Suite struct TitleSanitizerLeadingPrefixTests {

    // MARK: - Klasse 3: Sprachcodes, die nur in der Liste fehlten (~4.400 Titel)

    /// `ITA` war seit jeher enthalten, `IT` nicht — 1.113 Titel blieben deshalb stehen.
    @Test func fehlendeSprachcodesFallenJetztFuehrend() {
        #expect(TitleSanitizer.displayTitle("IT - La Grande Bellezza (2013)") == "La Grande Bellezza (2013)")
        #expect(TitleSanitizer.displayTitle("ALB - Titel") == "Titel")
        #expect(TitleSanitizer.displayTitle("RS - Titel") == "Titel")
        #expect(TitleSanitizer.displayTitle("SWE - Titel") == "Titel")
        #expect(TitleSanitizer.displayTitle("IS | Titel") == "Titel")
    }

    /// Auch der Suchschlüssel muss sie loswerden — sonst findet die Bilddatenbank nichts und das
    /// Poster fehlt. Genau das war der sichtbare Schaden.
    @Test func fehlendeSprachcodesFallenAuchImSuchtitel() {
        #expect(TitleSanitizer.cleaned("IT - La Grande Bellezza (2013)") == "La Grande Bellezza")
    }

    // MARK: - Klasse 1: Anbieter-Kürzel (~34.500 Titel, der größte Brocken)

    /// `NF - ` allein trifft 27.520 Titel. Die Qualität steht dort **schon** hinten — der
    /// Anbieter schreibt die Zielform selbst, es ist nichts umzustellen.
    @Test func anbieterKuerzelFallenAmTitelanfang() {
        #expect(TitleSanitizer.displayTitle("NF - Under Paris 4K (2024)") == "Under Paris 4K (2024)")
        #expect(TitleSanitizer.displayTitle("D+ - Christopher Robin (2018)") == "Christopher Robin (2018)")
        #expect(TitleSanitizer.displayTitle("A+ - Titel (2020)") == "Titel (2020)")
        #expect(TitleSanitizer.displayTitle("PRIME - Titel") == "Titel")
        #expect(TitleSanitizer.displayTitle("IN-PREM - Titel") == "Titel")
    }

    /// Der eigentliche Zweck: Ohne das Kürzel findet die Bilddatenbank den Film wieder.
    @Test func anbieterKuerzelFallenAuchImSuchtitel() {
        #expect(TitleSanitizer.cleaned("NF - Under Paris 4K (2024)") == "Under Paris")
        #expect(TitleSanitizer.cleaned("D+ - Christopher Robin (2018)") == "Christopher Robin")
    }

    /// **Ohne Trenner ist es kein Präfix.** Sonst verlöre „GO Trabi GO" sein erstes Wort.
    @Test func anbieterKuerzelOhneTrennerBleiben() {
        #expect(TitleSanitizer.displayTitle("GO Trabi GO") == "GO Trabi GO")
        #expect(TitleSanitizer.displayTitle("PRIME SUSPECT") == "PRIME SUSPECT")
    }

    /// Kleingeschrieben ist es ein Titelwort, kein Tag.
    @Test func anbieterKuerzelKleingeschriebenBleiben() {
        #expect(TitleSanitizer.displayTitle("Prime - Der Anfang") == "Prime - Der Anfang")
    }

    /// Nachgestellt gilt das Anbieter-Kürzel nicht — derselbe Grundsatz wie bei den Sprachcodes.
    @Test func anbieterKuerzelWirkenNichtNachgestellt() {
        #expect(TitleSanitizer.displayTitle("Der Film NF") == "Der Film NF")
    }

    // MARK: - Klasse 2: Zusammengesetzte Kürzel, Qualität wandert nach hinten (~5.500 Titel)

    /// Der gemeldete Ausgangsfall. Die Qualität steckt im Präfix und muss hinter den Namen —
    /// **vor** ein Klammer-Jahr, genau wie der Anbieter es bei anderen Titeln selbst schreibt.
    @Test func zusammengesetzteKuerzelFallenUndQualitaetWandert() {
        #expect(TitleSanitizer.displayTitle("4K-DE - Proud (2026)") == "Proud 4K (2026)")
        #expect(TitleSanitizer.displayTitle("4K-DE - Avatar") == "Avatar 4K")
        #expect(TitleSanitizer.displayTitle("DE-BLURAY-DV - Low Winter Sun (2013)")
                == "Low Winter Sun BLURAY DV (2013)")
    }

    /// **Die Leitplanke.** 1.585 Titelpaare unterscheiden sich nur in der Qualität — sie dürfen
    /// nicht zu identisch benannten Karten werden.
    @Test func qualitaetsfassungenBleibenUnterscheidbar() {
        let bluray = TitleSanitizer.displayTitle("BLURAY-DE - Woodwalkers 2 (2026)")
        let normal = TitleSanitizer.displayTitle("DE - Woodwalkers 2 (2026)")
        #expect(bluray != normal)
        #expect(normal == "Woodwalkers 2 (2026)")

        #expect(TitleSanitizer.displayTitle("4K-DE - Avatar") != TitleSanitizer.displayTitle("HD-DE - Avatar"))
    }

    /// Im Suchtitel fällt die Qualität wie eh und je — dort stört sie die Bilddatenbank.
    @Test func zusammengesetzteKuerzelImSuchtitelOhneQualitaet() {
        #expect(TitleSanitizer.cleaned("4K-DE - Proud (2026)") == "Proud")
        #expect(TitleSanitizer.cleaned("DE-BLURAY-DV - Low Winter Sun (2013)") == "Low Winter Sun")
    }

    /// **Echte Titel mit Bindestrich dürfen nicht zerfallen.** Ein einziges unbekanntes Teilstück
    /// genügt, um das Token in Ruhe zu lassen; Ziffern sind nie Tags.
    @Test func echteBindestrichTitelBleibenUnangetastet() {
        #expect(TitleSanitizer.displayTitle("X-MEN - Apocalypse") == "X-MEN - Apocalypse")
        #expect(TitleSanitizer.displayTitle("K-19 - Showdown") == "K-19 - Showdown")
        #expect(TitleSanitizer.displayTitle("WALL-E - Der Letzte") == "WALL-E - Der Letzte")
        #expect(TitleSanitizer.displayTitle("Spider-Man") == "Spider-Man")
    }

    /// Ohne Anker — also ohne Sprache oder Qualität — fällt gar nichts.
    @Test func kompositumOhneAnkerBleibt() {
        #expect(TitleSanitizer.displayTitle("BLU-RAY - Der Film") == "BLU-RAY - Der Film")
    }

    /// Trägt der Titel die Qualität schon, wird sie nicht verdoppelt.
    @Test func qualitaetWirdNichtVerdoppelt() {
        #expect(TitleSanitizer.displayTitle("4K-DE - Under Paris 4K (2024)") == "Under Paris 4K (2024)")
    }

    /// Idempotenz mit Umzug: Der wiedereingefügte Tag darf beim zweiten Lauf nicht wandern.
    @Test func idempotentMitQualitaetsUmzug() {
        for roh in ["4K-DE - Proud (2026)", "DE-BLURAY-DV - Low Winter Sun (2013)", "4K-DE - Avatar"] {
            let einmal = TitleSanitizer.displayTitle(roh)
            #expect(TitleSanitizer.displayTitle(einmal) == einmal)
        }
    }

    // MARK: - Der dritte Verbraucher: die Jahresableitung

    /// `yearHint` läuft über **denselben** führenden Pfad und speist die Metadatensuche — sie
    /// bildet zusammen mit dem Suchtitel den Cache-Schlüssel. Ohne diese Fälle wäre der dritte
    /// geänderte Verbrauchspfad ungetestet und könnte sich später still entkoppeln.
    @Test func jahresableitungKenntDieNeuenPraefixe() {
        #expect(TitleSanitizer.yearHint("NF - Under Paris 4K (2024)") == 2024)
        #expect(TitleSanitizer.yearHint("4K-DE - Proud (2026)") == 2026)
        #expect(TitleSanitizer.yearHint("IT - La Grande Bellezza (2013)") == 2013)
        #expect(TitleSanitizer.yearHint("DE-BLURAY-DV - Low Winter Sun (2013)") == 2013)
    }

    /// Ohne Klammer-Jahr bleibt es bei `nil` — das Präfix darf keine Zahl vortäuschen.
    @Test func jahresableitungOhneJahrBleibtLeer() {
        #expect(TitleSanitizer.yearHint("NF - Under Paris") == nil)
        #expect(TitleSanitizer.yearHint("4K-DE - Avatar") == nil)
    }

    // MARK: - Die Gegenprobe: Der Zusatz wirkt NUR führend

    /// **Der Kern des Entwurfs.** Die neuen Kürzel dürfen nachgestellt und in Klammern nicht
    /// greifen — sonst würde aus „Inside IS" plötzlich „Inside".
    @Test func zusatzCodesWirkenNichtNachgestellt() {
        #expect(TitleSanitizer.displayTitle("Inside IS") == "Inside IS")
        #expect(TitleSanitizer.displayTitle("Sport CA") == "Sport CA")
    }

    /// Ebenso wenig in einer Klammer mitten im oder am Ende des Titels.
    @Test func zusatzCodesWirkenNichtInKlammern() {
        #expect(TitleSanitizer.displayTitle("Der Film (IT) Teil 2") == "Der Film (IT) Teil 2")
    }

    // MARK: - Schutzfälle, die unverändert gelten müssen

    /// Ein voll versaler Titel ohne Evidenz bleibt unangetastet — die Regel, an der schon zweimal
    /// Fehler hingen. `IS` und `US` stecken hier mitten im Titel.
    @Test func vollVersaleTitelBleibenUnberuehrt() {
        #expect(TitleSanitizer.displayTitle("THIS IS US") == "THIS IS US")
        #expect(TitleSanitizer.displayTitle("THE LAST OF US") == "THE LAST OF US")
    }

    /// Ohne Trenner ist es kein Präfix, sondern ein Titelanfang.
    @Test func ohneTrennerKeinPraefix() {
        #expect(TitleSanitizer.displayTitle("IT Chapter Two") == "IT Chapter Two")
        #expect(TitleSanitizer.displayTitle("IS Genesis") == "IS Genesis")
    }

    /// Kleingeschrieben ist es kein Anbieter-Tag.
    @Test func kleingeschriebenKeinPraefix() {
        #expect(TitleSanitizer.displayTitle("it - Chapter Two") == "it - Chapter Two")
    }

    @Test func idempotentMitZusatzCodes() {
        let einmal = TitleSanitizer.displayTitle("IT - La Grande Bellezza (2013)")
        #expect(TitleSanitizer.displayTitle(einmal) == einmal)
    }

    /// Nie bis zur Leere — ein Eintrag, der nur aus einem Tag besteht, ist bei Anbietern nicht
    /// selten.
    @Test func niemalsBisZurLeereMitZusatzCodes() {
        #expect(TitleSanitizer.displayTitle("IT") == "IT")
    }
}
