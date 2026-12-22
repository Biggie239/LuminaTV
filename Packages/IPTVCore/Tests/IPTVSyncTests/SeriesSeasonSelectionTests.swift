import Testing
import Foundation
@testable import IPTVSync

/// B-908 P5d-1 (Plan §29.29.4, SG1 bis SG8; Entscheid E14): die Staffelwahl mit Herkunft.
@Suite struct SeriesSeasonSelectionTests {
    private typealias Selection = SeriesSeasonSelection

    /// Eine Wahl mit der eigenen Startstaffel „Staffel 1“.
    private func settled(_ label: String? = "Staffel 1") -> Selection {
        var selection = Selection()
        selection.settleOwn(label)
        return selection
    }

    @Test func sg1SettleOwnMitNeuerStaffelSetztHerkunftAutomatic() {
        var selection = Selection()
        #expect(selection.label == nil && selection.origin == .automatic)
        selection.settleOwn("Staffel 1")
        #expect(selection.label == "Staffel 1" && selection.origin == .automatic)

        // Gleiche Auflösung ändert die Herkunft nicht (eine angetippte Staffel bleibt angetippt).
        selection.setUser("Staffel 2")
        selection.settleOwn("Staffel 2")
        #expect(selection.origin == .user && selection.label == "Staffel 2")
        // Eine andere eigene Auflösung (Liste geändert) ersetzt die Wahl, die Herkunft ist wieder automatisch.
        selection.settleOwn("Staffel 3")
        #expect(selection.label == "Staffel 3" && selection.origin == .automatic)
    }

    @Test func sg2AdoptAusAutomaticMerktDenEigenenRueckfall() {
        var selection = settled("Staffel 1")
        selection.adoptTitleStand("Staffel 3")
        #expect(selection.origin == .titleStand(ownFallback: "Staffel 1"))
        #expect(selection.label == "Staffel 3")
        // Aus .titleStand lässt sich die Titel-Staffel erneuern; der Rückfall bleibt.
        selection.adoptTitleStand("Staffel 2")
        #expect(selection.origin == .titleStand(ownFallback: "Staffel 1") && selection.label == "Staffel 2")
        // Ohne eigene Staffel: Der Rückfall ist `nil` und wird gemerkt.
        var empty = Selection()
        empty.adoptTitleStand("Staffel 2")
        #expect(empty.origin == .titleStand(ownFallback: nil) && empty.label == "Staffel 2")
    }

    @Test func sg3ShownLiefertBeiUngueltigemStandDenRueckfall() {
        var selection = settled("Staffel 1")
        selection.adoptTitleStand("Staffel 3")
        #expect(selection.shown(titleStandValid: true) == "Staffel 3")
        #expect(selection.shown(titleStandValid: false) == "Staffel 1", "im selben Zeichnen zurück")
        // Ohne Titelstand ist die Gültigkeit ohne Wirkung.
        let own = settled("Staffel 2")
        #expect(own.shown(titleStandValid: true) == "Staffel 2" && own.shown(titleStandValid: false) == "Staffel 2")
        var user = settled("Staffel 1")
        user.setUser("Staffel 4")
        #expect(user.shown(titleStandValid: false) == "Staffel 4")
        // Rückfall `nil`.
        var empty = Selection()
        empty.adoptTitleStand("Staffel 2")
        #expect(empty.shown(titleStandValid: false) == nil)
    }

    @Test func sg4SetUserBleibtUndAdoptIstWirkungslos() {
        var selection = settled("Staffel 1")
        selection.adoptTitleStand("Staffel 3")
        selection.setUser("Staffel 2")
        #expect(selection.origin == .user && selection.label == "Staffel 2")
        selection.adoptTitleStand("Staffel 3")
        #expect(selection.origin == .user && selection.label == "Staffel 2", "ein Tipp wird nie überschrieben")
        selection.dropTitleStand()
        #expect(selection.origin == .user && selection.label == "Staffel 2", "Drop trifft nur .titleStand")
        #expect(selection.shown(titleStandValid: false) == "Staffel 2", "auch bei ungültigem Stand")
    }

    @Test func sg5VorauswahlUndUebernahmeSindFuerAdoptUnantastbar() {
        var preferred = settled("Staffel 1")
        preferred.setPreferred("Staffel 2")
        preferred.adoptTitleStand("Staffel 3")
        #expect(preferred.origin == .preferred && preferred.label == "Staffel 2")

        var carried = settled("Staffel 1")
        carried.setCarried("Staffel 2")
        carried.adoptTitleStand("Staffel 3")
        #expect(carried.origin == .carried && carried.label == "Staffel 2")
    }

    @Test func sg6DropMachtDenRueckfallZurWahl() {
        var selection = settled("Staffel 1")
        selection.adoptTitleStand("Staffel 3")
        selection.dropTitleStand()
        #expect(selection.label == "Staffel 1" && selection.origin == .automatic)
        #expect(selection.ownLabel == "Staffel 1")
        // Ohne Titelstand wirkungslos.
        var plain = settled("Staffel 2")
        plain.dropTitleStand()
        #expect(plain.label == "Staffel 2" && plain.origin == .automatic)
    }

    @Test func sg7OwnLabelBeiTitleStandIstDerRueckfall() {
        var selection = settled("Staffel 1")
        selection.adoptTitleStand("Staffel 3")
        #expect(selection.label == "Staffel 3")
        #expect(selection.ownLabel == "Staffel 1", "der Resolver der Seite löst auf dem Rückfall auf, nie auf der Titel-Staffel")
        // Löst die eigene Seite neu auf, ändert sich nur der Rückfall; die Titel-Staffel bleibt bis zur Entscheidung.
        selection.settleOwn("Staffel 2")
        #expect(selection.origin == .titleStand(ownFallback: "Staffel 2") && selection.label == "Staffel 3")
        selection.dropTitleStand()
        #expect(selection.label == "Staffel 2")
        // Bei allen anderen Herkünften ist die eigene Wahl das Etikett.
        var user = settled("Staffel 1")
        user.setUser("Staffel 4")
        #expect(user.ownLabel == "Staffel 4")
    }

    @Test func sg8ResetSetztAllesZurueck() {
        var selection = settled("Staffel 1")
        selection.adoptTitleStand("Staffel 3")
        selection.reset()
        #expect(selection == Selection())
        selection.setUser("Staffel 2")
        selection.reset()
        #expect(selection.label == nil && selection.origin == .automatic)
    }

    @Test func adoptMitDerEigenenStaffelOderOhneStaffelIstKeinFremderStand() {
        var same = settled("Staffel 1")
        same.adoptTitleStand("Staffel 1")
        #expect(same.origin == .automatic && same.label == "Staffel 1", "nichts Fremdes zu merken")
        var none = settled("Staffel 1")
        none.adoptTitleStand(nil)
        #expect(none.origin == .automatic && none.label == "Staffel 1")
        // Fällt ein bestehender Titelstand weg (Titel-Staffel nil), kehrt die Wahl zum Rückfall zurück.
        var held = settled("Staffel 1")
        held.adoptTitleStand("Staffel 3")
        held.adoptTitleStand(nil)
        #expect(held.origin == .automatic && held.label == "Staffel 1")
    }
}
