import Testing
import IPTVModels
@testable import IPTVEPG

/// Woran die Oberfläche einen Sender für den Programmführer festmacht (B-707).
///
/// **Der Schlüssel ist keine Formsache.** Unter ihm liegt der Zwischenspeicher, aus dem alle
/// Bildschirme lesen. Wer zwei verschiedene Sender auf denselben Schlüssel abbildet, zeigt dem
/// zweiten das Programm des ersten — und ein falsches Programm ist genau das, was dieser Punkt
/// vermeiden soll.
///
/// Der Schlüssel ist der Typ selbst; die Tests vergleichen deshalb `ChannelLookup`
/// direkt statt einer daraus gebauten Zeichenkette.
@Suite struct ChannelLookupTests {

    /// **Der erste Fund:** Zwei Sender teilen sich eine unbrauchbare Kennung, tragen aber
    /// verschiedene Namen. Bei der betroffenen Quelle tragen 3.010 Sender nur 1.673 verschiedene
    /// Kennungen — das ist kein Randfall, sondern der Normalfall dort.
    @Test func twoChannelsSharingABrokenIdentifierGetDifferentKeys() {
        let ersterSender = LiveProgrammeLayout.channelLookup(tvgID: "dieselbe", name: "Sport One", shiftSeconds: nil)
        let zweiterSender = LiveProgrammeLayout.channelLookup(tvgID: "dieselbe", name: "Doku Plus", shiftSeconds: nil)
        #expect(ersterSender != zweiterSender)
    }

    /// Derselbe Sender bleibt derselbe — sonst fragte jede Zeile einzeln nach.
    @Test func theSameChannelKeepsOneKey() {
        let einmal = LiveProgrammeLayout.channelLookup(tvgID: "sport-1", name: "Sport One", shiftSeconds: nil)
        let nochmal = LiveProgrammeLayout.channelLookup(tvgID: "sport-1", name: "Sport One", shiftSeconds: nil)
        #expect(einmal == nochmal)
    }

    /// **Ein Sender ohne Kennung bekommt trotzdem einen Schlüssel.** Vorher fragte er gar nicht
    /// erst nach einem Programm — bei einer der Quellen betrifft das die Mehrheit.
    @Test func aChannelWithoutAnIdentifierStillGetsAKey() {
        let ohneKennung = LiveProgrammeLayout.channelLookup(tvgID: nil, name: "Sport One", shiftSeconds: nil)
        #expect(ohneKennung != nil)
        #expect(ohneKennung?.queryTVGID == nil)
        #expect(ohneKennung?.channelName == "Sport One")
    }

    /// Ohne Kennung UND ohne Namen gibt es nichts nachzuschlagen.
    @Test func withoutAnythingThereIsNoLookup() {
        #expect(LiveProgrammeLayout.channelLookup(tvgID: nil, name: "   ", shiftSeconds: nil) == nil)
        #expect(LiveProgrammeLayout.channelLookup(tvgID: "", name: "", shiftSeconds: nil) == nil)
    }

    /// Zwei Sender mit demselben Namen, aber verschiedenen Kennungen, bleiben getrennt — die
    /// Kennung hat Vorrang, und sie unterscheidet sie.
    @Test func twoChannelsSharingANameKeepTheirIdentifiersApart() {
        let einer = LiveProgrammeLayout.channelLookup(tvgID: "kennung-a", name: "Sport One", shiftSeconds: nil)
        let anderer = LiveProgrammeLayout.channelLookup(tvgID: "kennung-b", name: "Sport One", shiftSeconds: nil)
        #expect(einer != anderer)
    }

    /// Randleerraum am Namen ändert den Schlüssel nicht — sonst hätte dieselbe Zeile je nach
    /// Schreibweise des Anbieters zwei Einträge.
    @Test func surroundingWhitespaceDoesNotSplitTheKey() {
        let mit = LiveProgrammeLayout.channelLookup(tvgID: nil, name: "  Sport One  ", shiftSeconds: nil)
        let ohne = LiveProgrammeLayout.channelLookup(tvgID: nil, name: "Sport One", shiftSeconds: nil)
        #expect(mit == ohne)
    }

    /// **Der zweite Fund.** Der Vorgänger setzte den Schlüssel aus Kennung und Name mit einem
    /// senkrechten Strich zusammen — und dieses Zeichen darf in beiden Werten vorkommen. `("a|b",
    /// "c")` und `("a", "b|c")` ergaben denselben Schlüssel, also wieder zwei Sender auf einem
    /// Eintrag. Genau die Werte aus dem Fund, damit die Klasse nicht ein drittes Mal zurückkommt.
    @Test func aSeparatorInsideTheValuesDoesNotMergeTwoChannels() {
        let einer = LiveProgrammeLayout.channelLookup(tvgID: "a|b", name: "c", shiftSeconds: nil)
        let anderer = LiveProgrammeLayout.channelLookup(tvgID: "a", name: "b|c", shiftSeconds: nil)
        #expect(einer != anderer)
    }

    /// Dieselbe Klasse, nur mit dem Strich am Rand der Felder — dort, wo eine Verkettung besonders
    /// leicht zusammenfällt.
    @Test func aSeparatorAtTheFieldBoundaryDoesNotMergeTwoChannels() {
        let einer = LiveProgrammeLayout.channelLookup(tvgID: "sender", name: "|Doku", shiftSeconds: nil)
        let anderer = LiveProgrammeLayout.channelLookup(tvgID: "sender|", name: "Doku", shiftSeconds: nil)
        #expect(einer != anderer)
    }

    /// Und ein Sender ohne Kennung, dessen Name mit dem Trennzeichen beginnt, fällt nicht mit
    /// einem Sender zusammen, der eine leere Kennung und denselben Rest trägt.
    @Test func anUnidentifiedChannelDoesNotCollideWithASeparatorPrefixedName() {
        let ohneKennung = LiveProgrammeLayout.channelLookup(tvgID: nil, name: "|Sport One", shiftSeconds: nil)
        let mitKennung = LiveProgrammeLayout.channelLookup(tvgID: "|Sport", name: "One", shiftSeconds: nil)
        #expect(ohneKennung != mitKennung)
    }

    /// **Der Schlüssel taugt als Wörterbuch-Schlüssel.** Der Zwischenspeicher steht und fällt
    /// damit, dass gleiche Sender auf denselben Eimer fallen und verschiedene nicht.
    @Test func lookupsWorkAsDictionaryKeys() {
        var eimer: [LiveProgrammeLayout.ChannelLookup: String] = [:]
        let ersterSender = LiveProgrammeLayout.channelLookup(tvgID: "a|b", name: "c", shiftSeconds: nil)!
        let zweiterSender = LiveProgrammeLayout.channelLookup(tvgID: "a", name: "b|c", shiftSeconds: nil)!
        eimer[ersterSender] = "Programm A"
        eimer[zweiterSender] = "Programm B"
        #expect(eimer.count == 2)
        #expect(eimer[ersterSender] == "Programm A")
        let nochmalErster = LiveProgrammeLayout.channelLookup(tvgID: "a|b", name: "c", shiftSeconds: nil)!
        #expect(eimer[nochmalErster] == "Programm A")
    }

    /// **Der Programmführer-Name der Playlist hat Vorrang vor dem Anzeigenamen** (B-707).
    /// Playlisten schmücken ihren Anzeigenamen; `tvg-name` trägt den nackten
    /// Sendernamen, und genau der steht im XMLTV-Feed.
    @Test func theEPGNameIsTriedBeforeTheDisplayName() {
        let sender = LiveProgrammeLayout.channelLookup(
            tvgID: nil, name: "UK: BBC One HD", epgName: "BBC One",
            shiftSeconds: nil
        )
        #expect(sender?.channelNames == ["BBC One", "UK: BBC One HD"])
        #expect(sender?.channelName == "BBC One")
    }

    /// Ohne das Feld bleibt es beim Anzeigenamen — der Normalfall bei Anbietern, die es nicht
    /// setzen.
    @Test func withoutAnEPGNameOnlyTheDisplayNameRemains() {
        let sender = LiveProgrammeLayout.channelLookup(tvgID: nil, name: "Sport One", shiftSeconds: nil)
        #expect(sender?.channelNames == ["Sport One"])
    }

    /// Sind beide gleich, wird der Name nicht zweimal gefragt.
    @Test func anIdenticalEPGNameIsNotAskedTwice() {
        let sender = LiveProgrammeLayout.channelLookup(
            tvgID: nil, name: "Sport One", epgName: "Sport One",
            shiftSeconds: nil
        )
        #expect(sender?.channelNames == ["Sport One"])
    }

    /// Ein leeres Feld zählt nicht — manche Playlisten setzen `tvg-name=""`.
    @Test func anEmptyEPGNameIsIgnored() {
        let sender = LiveProgrammeLayout.channelLookup(
            tvgID: nil, name: "Sport One", epgName: "   ",
            shiftSeconds: nil
        )
        #expect(sender?.channelNames == ["Sport One"])
    }

    /// **Der Programmführer-Name gehört in den Schlüssel.** Zwei Sender mit demselben
    /// Anzeigenamen, aber verschiedenen Programmführer-Namen sind verschiedene Sender — sie dürfen
    /// sich keinen Zwischenspeicher-Eintrag teilen.
    @Test func twoChannelsDifferingOnlyInTheEPGNameStayApart() {
        let einer = LiveProgrammeLayout.channelLookup(
            tvgID: nil, name: "Sport", epgName: "Sport One",
            shiftSeconds: nil
        )
        let anderer = LiveProgrammeLayout.channelLookup(
            tvgID: nil, name: "Sport", epgName: "Sport Two",
            shiftSeconds: nil
        )
        #expect(einer != anderer)
    }

    /// Und ein Sender ganz ohne Namen, aber mit Programmführer-Namen, bekommt trotzdem einen
    /// Schlüssel.
    @Test func anEPGNameAloneIsEnoughForALookup() {
        let sender = LiveProgrammeLayout.channelLookup(
            tvgID: nil, name: "   ", epgName: "BBC One",
            shiftSeconds: nil
        )
        #expect(sender?.channelNames == ["BBC One"])
    }
}
