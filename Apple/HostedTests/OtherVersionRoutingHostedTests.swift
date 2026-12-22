import Foundation
import Testing
import IPTVModels
import IPTVSync
@testable import IPTVPlayer_iOS

#if DEBUG
/// B-908 P4e-2 (Plan §28.4 S-E1, §28.17 A5 und A7): die reine Prüfung der Fehleransicht-Wahl, Zeile für Zeile — jede Bedingung
/// einzeln, damit keine von einer zweiten Mauer (S2, Schließen des Dialogs) verdeckt wird.
@Suite @MainActor struct OtherVersionRoutingHostedTests {
    private let sourceID = UUID()

    private func stamp(_ revision: Int = 0, epoch: Int = 0, gate: Int = 0) -> TitleDeckStamp {
        TitleDeckStamp(entry: .film(sourceID: sourceID, streamID: "a"), revision: revision, catalogEpoch: epoch, gateGeneration: gate)
    }

    private func token(run: Int = 1, stamp: TitleDeckStamp? = nil) -> DetailVersionToken {
        DetailVersionToken(visit: 0, run: run, stamp: stamp ?? self.stamp())
    }

    private func presentation(_ ids: [String], token: DetailVersionToken? = nil) -> DetailVersionPresentation {
        DetailVersionPresentation(
            options: ids.enumerated().map { index, id in
                .init(id: id, title: "Titel \(id)", subtitle: "Gruppe \(id)", isSelected: index == 0)
            },
            activeTitle: "Titel \(ids[0])", token: token ?? self.token()
        )
    }

    private func ticket(token: DetailVersionToken? = nil, gate: ParentalContentGate = .open) -> OtherVersionTicket {
        OtherVersionTicket(OtherVersionBinding(presentation: UUID(), token: token ?? self.token(), gate: gate), failed: nil)
    }

    private func decide(
        _ ticket: OtherVersionTicket?, _ presentation: DetailVersionPresentation?, gate: ParentalContentGate = .open,
        gateOpen: Bool = true, visit: Bool = true
    ) -> OtherVersionRouting.Outcome {
        OtherVersionRouting.decide(ticket: ticket, presentation: presentation, gate: gate, gateOpen: gateOpen, visitIsCurrent: visit)
    }

    @Test func tabelleDerEntscheidung() {
        let two = presentation(["a", "b"])
        let three = presentation(["a", "b", "c"])
        #expect(decide(ticket(), two) == .direct("b"), "genau eine weitere Fassung: direkt")
        #expect(decide(ticket(), three) == .dialog, "mehrere: Dialog")
        #expect(decide(nil, two) == .none, "kein Ticket")
        #expect(decide(ticket(), nil) == .none, "keine Darstellung")
        #expect(decide(ticket(), presentation(["a"])) == .none, "keine weitere Fassung")
        #expect(decide(ticket(), presentation(["a", "b"], token: token(run: 2))) == .none, "anderer Deck-Lauf")
        #expect(decide(ticket(), presentation(["a", "b"], token: token(stamp: stamp(1)))) == .none, "Sperrzähler")
        #expect(decide(ticket(), presentation(["a", "b"], token: token(stamp: stamp(epoch: 1)))) == .none, "Katalogzähler")
        #expect(decide(ticket(), presentation(["a", "b"], token: token(stamp: stamp(gate: 1)))) == .none, "Tor-Generation")
        #expect(decide(ticket(gate: .lookup), two) == .none, "Zustand des Jugendschutz-Tors beim Druck war ein anderer")
        #expect(decide(ticket(), two, gate: .lookup) == .none, "Zustand des Jugendschutz-Tors jetzt")
        #expect(decide(ticket(), two, gateOpen: false) == .none, "Lese-Tor zu")
        #expect(decide(ticket(), two, visit: false) == .none, "Besuch ersetzt")
    }

    @Test func druckGiltNurUnterDerGebundenenIdentitaet() {
        let id = UUID()
        let bound = OtherVersionBinding(presentation: id, token: token(), gate: .open)
        func may(
            open: UUID? = id, _ presentation: DetailVersionPresentation? = nil, gate: ParentalContentGate = .open, gateOpen: Bool = true
        ) -> Bool {
            OtherVersionRouting.mayPress(
                bound, openPresentation: open, presentation: presentation ?? self.presentation(["a", "b"]), gate: gate, gateOpen: gateOpen
            )
        }
        #expect(may())
        #expect(!may(open: nil), "Präsentation nicht mehr offen")
        #expect(!may(open: UUID()), "andere Präsentation offen")
        #expect(!may(presentation(["a", "b"], token: token(run: 2))), "anderer Deck-Lauf (W1)")
        #expect(!may(presentation(["a", "b"], token: token(stamp: stamp(1)))), "Sperrzähler")
        #expect(!may(presentation(["a", "b"], token: token(stamp: stamp(epoch: 1)))), "Katalogzähler")
        #expect(!may(gate: .lookup), "Zustand des Jugendschutz-Tors")
        #expect(!may(gateOpen: false), "Lese-Tor zu")
        #expect(!OtherVersionRouting.mayPress(
            bound, openPresentation: id, presentation: nil, gate: .open, gateOpen: true
        ), "keine Darstellung")
    }

    @Test func bildInBildRueckkehrBekommtNieEinAngebot() {
        let offer = PlayerVersionOffer { _ in }
        #expect(PlayerOfferRule.carried(offer, isRestoringFromPiP: false) != nil, "ein frischer Start trägt es")
        #expect(PlayerOfferRule.carried(offer, isRestoringFromPiP: true) == nil, "die Rückkehr aus Bild-in-Bild nie")
        #expect(PlayerOfferRule.carried(nil, isRestoringFromPiP: false) == nil, "Vorgabe nil bleibt nil")
    }

    @Test func ticketWirdNurVomAbschlussSeinerPraesentationVerbraucht() {
        let mine = ticket()
        #expect(OtherVersionRouting.consumes(mine, closed: mine.presentation))
        #expect(!OtherVersionRouting.consumes(mine, closed: UUID()), "fremder Abschluss (W3)")
        #expect(!OtherVersionRouting.consumes(mine, closed: nil), "unbekannter Abschluss")
        #expect(!OtherVersionRouting.consumes(nil, closed: UUID()), "kein Ticket")
    }

    @Test func fehleraktionGiltNurUnterDerFehleridentitaet() {
        let gate = PlayerErrorActionGate()
        let episode = EpisodeNumbering(season: 1, episode: 2)
        let bound = gate.bind(itemID: "e2", episode: episode)
        #expect(gate.resolve(bound, isFailed: true, currentItemID: "e2") == .init(episode: episode), "die gebundenen Nummern")
        #expect(gate.resolve(bound, isFailed: false, currentItemID: "e2") == nil, "Fehlerphase vorbei")
        #expect(gate.resolve(bound, isFailed: true, currentItemID: "e3") == nil, "Inhaltswechsel (Autoplay)")
        gate.setCovered(true)
        #expect(gate.resolve(bound, isFailed: true, currentItemID: "e2") == nil, "abgedeckt")
        gate.setCovered(false)
        gate.retried()
        #expect(gate.resolve(bound, isFailed: true, currentItemID: "e2") == nil, "Retry macht die alte Aktion sofort ungültig")
        let fresh = gate.bind(itemID: "e2", episode: episode)
        #expect(gate.resolve(fresh, isFailed: true, currentItemID: "e2") != nil, "die neue Fehleransicht bindet neu")
    }

    @Test func inhaltDesDialogsKommtNurAusTicketUndDarstellungVonJetzt() {
        let three = presentation(["a", "b", "c"])
        let dialog = OtherVersionDialog(ticket: ticket())
        func entries(
            _ dialog: OtherVersionDialog? = dialog, _ presentation: DetailVersionPresentation? = three,
            gate: ParentalContentGate = .open, gateOpen: Bool = true
        ) -> [OtherVersionEntry]? {
            OtherVersionRouting.entries(dialog, presentation: presentation, gate: gate, gateOpen: gateOpen)
        }
        #expect(entries()?.map(\.id) == ["b", "c"], "ohne die gezeigte Fassung")
        #expect(entries()?.map(\.label) == ["Titel b · Gruppe b", "Titel c · Gruppe c"], "Kurzform und Kategorie")
        #expect(entries(nil) == nil, "kein Dialog")
        #expect(entries(dialog, nil) == nil, "keine Darstellung")
        #expect(entries(dialog, presentation(["a", "b"])) == nil, "nur noch eine weitere Fassung: kein Dialog")
        #expect(entries(dialog, presentation(["a", "b", "c"], token: token(run: 2))) == nil, "anderer Lauf")
        #expect(entries(dialog, presentation(["a", "b", "c"], token: token(stamp: stamp(1)))) == nil, "Sperrzähler")
        #expect(entries(dialog, presentation(["a", "b", "c"], token: token(stamp: stamp(epoch: 1)))) == nil, "Katalogzähler")
        #expect(entries(gate: .lookup) == nil, "Zustand des Jugendschutz-Tors")
        #expect(entries(gateOpen: false) == nil, "Lese-Tor zu")
    }

    @Test func autostartGiltNurBeiGleichenZaehlernTorUndStandlauf() {
        let wish = {
            var value = DetailAutostart(stamp: stamp(1, epoch: 2, gate: 3), gate: .open)
            value.standRun = 1
            return value
        }()
        #expect(wish.holds(stamp: stamp(1, epoch: 2, gate: 3), gate: .open, standRun: 1))
        #expect(!wish.holds(stamp: stamp(2, epoch: 2, gate: 3), gate: .open, standRun: 1), "Sperrzähler")
        #expect(!wish.holds(stamp: stamp(1, epoch: 3, gate: 3), gate: .open, standRun: 1), "Katalogzähler")
        #expect(!wish.holds(stamp: stamp(1, epoch: 2, gate: 4), gate: .open, standRun: 1), "Tor-Generation")
        #expect(!wish.holds(stamp: stamp(1, epoch: 2, gate: 3), gate: .lookup, standRun: 1), "Zustand des Tors")
        #expect(!wish.holds(stamp: stamp(1, epoch: 2, gate: 3), gate: .open, standRun: 2), "erneuerter Standlauf")
        #expect(!DetailAutostart(stamp: stamp(1, epoch: 2, gate: 3), gate: .open).holds(
            stamp: stamp(1, epoch: 2, gate: 3), gate: .open, standRun: 1
        ), "ohne festgehaltenen Standlauf")
    }
}
#endif
