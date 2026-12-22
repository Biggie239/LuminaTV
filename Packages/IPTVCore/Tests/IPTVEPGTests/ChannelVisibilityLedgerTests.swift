import Testing
@testable import IPTVEPG

/// **Die Buchführung über sichtbare Senderzeilen** (B-707).
///
/// Der Fund war eine unausgeglichene An-/Abmeldung: Eine Zeile meldete sich unter einem Schlüssel
/// an und unter einem anderen ab, weil der Anbieter den Sender zwischendurch umbenannt hatte. Der
/// alte Eintrag blieb für immer als sichtbar stehen und wurde bei jeder Rückkehr mitgeladen.
///
/// Am SwiftUI-Baustein selbst ist dieses Zusammenspiel nicht prüfbar — die Buchführung darunter
/// schon, und sie trägt die eigentliche Zusage: **Jede Anmeldung wird genau einmal mit demselben
/// Schlüssel ausgeglichen.**
@Suite struct ChannelVisibilityLedgerTests {

    private func lookup(_ name: String, id: String? = nil) -> LiveProgrammeLayout.ChannelLookup {
        LiveProgrammeLayout.channelLookup(tvgID: id, name: name, shiftSeconds: nil)!
    }

    @Test func aRegisteredChannelIsVisible() {
        var buch = ChannelVisibilityLedger()
        let sender = lookup("Sport One")
        #expect(!buch.isVisible(sender))
        buch.register(sender)
        #expect(buch.isVisible(sender))
        #expect(buch.visible == [sender])
    }

    /// **Der Kernfall des Funds:** Dieselbe Zeile wechselt ihren Schlüssel. Danach darf genau der
    /// neue sichtbar sein — und der alte nicht mehr.
    @Test func rebookingMovesTheVisibilityToTheNewKey() {
        var buch = ChannelVisibilityLedger()
        let alt = lookup("Sport One")
        let neu = lookup("Sport Eins")
        buch.register(alt)
        let wurdeUnsichtbar = buch.rebook(from: alt, to: neu)
        #expect(wurdeUnsichtbar)
        #expect(!buch.isVisible(alt))
        #expect(buch.isVisible(neu))
        #expect(buch.visible == [neu])
    }

    /// **Beliebige Folgen enden bei null.** Das ist die Eigenschaft, an der es hing: Egal wie oft
    /// eine Zeile umgeschlüsselt wird — beim Verschwinden bleibt nichts stehen.
    @Test func anySequenceOfRebookingsEndsEmpty() {
        var buch = ChannelVisibilityLedger()
        let namen = ["Sport One", "Sport Eins", "Sport 1", "Sport One"]
        var aktuell: LiveProgrammeLayout.ChannelLookup?
        for name in namen {
            let naechster = lookup(name)
            buch.rebook(from: aktuell, to: naechster)
            aktuell = naechster
        }
        buch.unregister(aktuell!)
        #expect(buch.visible.isEmpty)
    }

    /// **Ein geteilter Schlüssel überlebt das Umschlüsseln einer einzelnen Zeile.** Duplikat-Sender
    /// in einer Playlist teilen sich einen Eintrag; das Verschwinden EINER Zeile darf die andere
    /// nicht blind machen.
    @Test func rebookingOneRowLeavesASharedKeyVisible() {
        var buch = ChannelVisibilityLedger()
        let geteilt = lookup("Sport One")
        let neu = lookup("Sport Eins")
        buch.register(geteilt)
        buch.register(geteilt)
        let wurdeUnsichtbar = buch.rebook(from: geteilt, to: neu)
        #expect(!wurdeUnsichtbar)
        #expect(buch.isVisible(geteilt))
        #expect(buch.isVisible(neu))
    }

    /// Abmelden ohne Anmeldung ist folgenlos — ein abgebrochener Erscheinungs-Task darf nichts
    /// beschädigen und schon gar nicht abstürzen.
    @Test func unregisteringAnUnknownKeyIsHarmless() {
        var buch = ChannelVisibilityLedger()
        let folgenlos = buch.unregister(lookup("Nie Gesehen"))
        #expect(!folgenlos)
        #expect(buch.visible.isEmpty)
    }

    /// Der erste Auftritt hat keinen Vorgänger — dann ist Umschlüsseln schlicht Anmelden.
    @Test func rebookingWithoutAPredecessorIsARegistration() {
        var buch = ChannelVisibilityLedger()
        let sender = lookup("Sport One")
        let ersteAnmeldung = buch.rebook(from: nil, to: sender)
        #expect(!ersteAnmeldung)
        #expect(buch.isVisible(sender))
    }

    /// Umschlüsseln auf denselben Schlüssel ändert nichts — sonst zählte ein wiederholter Lauf
    /// desselben Tasks die Sichtbarkeit hoch, und die Zeile bliebe nach dem Verschwinden stehen.
    @Test func rebookingToTheSameKeyChangesNothing() {
        var buch = ChannelVisibilityLedger()
        let sender = lookup("Sport One")
        buch.register(sender)
        let unveraendert = buch.rebook(from: sender, to: sender)
        #expect(!unveraendert)
        let letzteAbmeldung = buch.unregister(sender)
        #expect(letzteAbmeldung)
        #expect(buch.visible.isEmpty)
    }

    /// Zwei Zeilen, ein Schlüssel: Erst die zweite Abmeldung macht ihn unsichtbar.
    @Test func aSharedKeyNeedsBothRowsToLeave() {
        var buch = ChannelVisibilityLedger()
        let sender = lookup("Sport One")
        buch.register(sender)
        buch.register(sender)
        let ersteAbmeldung = buch.unregister(sender)
        #expect(!ersteAbmeldung)
        #expect(buch.isVisible(sender))
        let zweiteAbmeldung = buch.unregister(sender)
        #expect(zweiteAbmeldung)
        #expect(!buch.isVisible(sender))
    }
}
