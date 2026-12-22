import Foundation
import Testing
import IPTVModels
@testable import IPTVSync

/// B-905 PR 6b, Plan §24.5 W-14 und §24.15 A-5: Was ein Zug in der Liste „Eigene Quellen“ bedeutet — rein, ohne Speicher.
@Suite struct EPGSourceReorderPlanTests {
    private func row(_ id: UUID = UUID(), kind: EPGSourceRow.Kind, playlist: UUID? = nil) -> EPGSourceRow {
        EPGSourceRow(
            id: id, kind: kind, playlistID: playlist, name: "", position: 0, isOn: true, isEffective: true,
            address: .local, note: nil, target: nil, lastRefreshAt: nil, storedFailure: nil
        )
    }

    private func list(own: Int, legacy: Int) -> [EPGSourceRow] {
        (0..<own).map { _ in row(kind: .own) } + (0..<legacy).map { _ in row(kind: .legacy, playlist: UUID()) }
    }

    @Test func ownRowsReorderAmongThemselvesAndLegacyRowsDoNotCount() {
        let rows = list(own: 3, legacy: 2)

        // Die erste eigene Quelle hinter die Altfeld-Zeilen ziehen: unter den eigenen ganz hinten.
        let toEnd = EPGSourceReorderPlan.move(rows: rows, from: IndexSet(integer: 0), to: 5)
        #expect(toEnd.plan == .reorder(entryIDs: [rows[1].id, rows[2].id, rows[0].id]))
        #expect(toEnd.displayOrder == [rows[1].id, rows[2].id, rows[3].id, rows[4].id, rows[0].id])

        // Die letzte eigene Quelle nach vorn.
        let toFront = EPGSourceReorderPlan.move(rows: rows, from: IndexSet(integer: 2), to: 0)
        #expect(toFront.plan == .reorder(entryIDs: [rows[2].id, rows[0].id, rows[1].id]))
    }

    @Test func aMoveWithoutAnEffectiveChangeIsNoAction() {
        let rows = list(own: 3, legacy: 2)
        // Auf die eigene Stelle, direkt dahinter und eine eigene Quelle hinter einer Altfeld-Zeile an derselben Folge.
        #expect(EPGSourceReorderPlan.move(rows: rows, from: IndexSet(integer: 1), to: 1).plan == .none)
        #expect(EPGSourceReorderPlan.move(rows: rows, from: IndexSet(integer: 1), to: 2).plan == .none)
        // Die letzte eigene Quelle hinter eine Altfeld-Zeile: die Folge der eigenen bleibt.
        #expect(EPGSourceReorderPlan.move(rows: rows, from: IndexSet(integer: 2), to: 4).plan == .none)
        // Mehr als eine Zeile, ungültige Stellen, leere Auswahl.
        #expect(EPGSourceReorderPlan.move(rows: rows, from: IndexSet([0, 1]), to: 4).plan == .none)
        #expect(EPGSourceReorderPlan.move(rows: rows, from: IndexSet(integer: 9), to: 0).plan == .none)
        #expect(EPGSourceReorderPlan.move(rows: rows, from: IndexSet(integer: 0), to: 9).plan == .none)
        #expect(EPGSourceReorderPlan.move(rows: rows, from: IndexSet(), to: 0).plan == .none)
    }

    @Test func aLegacyRowMovedIntoTheOwnRowsIsAdoptedAtThatPosition() throws {
        let rows = list(own: 2, legacy: 2)
        let playlist = try #require(rows[3].playlistID)

        let toFront = EPGSourceReorderPlan.move(rows: rows, from: IndexSet(integer: 3), to: 0)
        #expect(toFront.plan == .adoptLegacy(playlist: playlist, position: 0))
        let toMiddle = EPGSourceReorderPlan.move(rows: rows, from: IndexSet(integer: 3), to: 1)
        #expect(toMiddle.plan == .adoptLegacy(playlist: playlist, position: 1))
        let behindOwn = EPGSourceReorderPlan.move(rows: rows, from: IndexSet(integer: 3), to: 2)
        #expect(behindOwn.plan == .adoptLegacy(playlist: playlist, position: 2), "vor der anderen Altfeld-Zeile, hinter den eigenen")
        // Auf der eigenen Stelle gelassen: keine Handlung, keine Übernahme.
        #expect(EPGSourceReorderPlan.move(rows: rows, from: IndexSet(integer: 3), to: 3).plan == .none)
        #expect(EPGSourceReorderPlan.move(rows: rows, from: IndexSet(integer: 3), to: 4).plan == .none)
    }

    @Test func theLastOwnRowBeforeLegacyRowsOffersNoMoveDown() {
        // Eigene Quellen vor Altfeld-Zeilen: Hinter die letzte eigene Quelle zu ziehen ändert die Folge der eigenen nicht.
        let rows = list(own: 2, legacy: 2)

        #expect(EPGSourceReorderPlan.canMoveDown(rows: rows, id: rows[1].id) == false)
        #expect(EPGSourceReorderPlan.canMoveUp(rows: rows, id: rows[0].id) == false)
        #expect(EPGSourceReorderPlan.canMoveDown(rows: rows, id: rows[0].id))
        #expect(EPGSourceReorderPlan.canMoveUp(rows: rows, id: rows[1].id))
        // Eine Altfeld-Zeile kann nach oben (Übernahme) und, solange eine Altfeld-Zeile folgt, nach unten.
        #expect(EPGSourceReorderPlan.canMoveUp(rows: rows, id: rows[2].id))
        #expect(EPGSourceReorderPlan.canMoveDown(rows: rows, id: rows[2].id))
        #expect(EPGSourceReorderPlan.canMoveDown(rows: rows, id: rows[3].id) == false, "unten gibt es kein „Nach unten“")
    }

    @Test func aLegacyRowCountsOnlyTheOwnRowsAheadOfIt() throws {
        // Nach einem vorläufigen Zug kann eine Altfeld-Zeile zwischen eigenen Quellen stehen.
        let rows = [row(kind: .own), row(kind: .legacy, playlist: UUID()), row(kind: .own), row(kind: .legacy, playlist: UUID())]
        let playlist = try #require(rows[3].playlistID)

        let move = EPGSourceReorderPlan.move(rows: rows, from: IndexSet(integer: 3), to: 2)

        #expect(move.plan == .adoptLegacy(playlist: playlist, position: 1), "vor ihr steht eine eigene Quelle und eine Altfeld-Zeile")
        #expect(move.displayOrder == [rows[0].id, rows[1].id, rows[3].id, rows[2].id])
    }

    @Test func edgeRowsOfferOnlyTheValidMove() {
        let rows = list(own: 2, legacy: 1)

        #expect(EPGSourceReorderPlan.moveUp(rows: rows, id: rows[0].id).plan == .none, "oben gibt es kein „Nach oben“")
        #expect(EPGSourceReorderPlan.moveDown(rows: rows, id: rows[2].id).plan == .none, "unten gibt es kein „Nach unten“")
        #expect(EPGSourceReorderPlan.moveDown(rows: rows, id: rows[0].id).plan == .reorder(entryIDs: [rows[1].id, rows[0].id]))
        #expect(EPGSourceReorderPlan.moveUp(rows: rows, id: rows[1].id).plan == .reorder(entryIDs: [rows[1].id, rows[0].id]))
        // Eine Altfeld-Zeile nach oben: übernommen an der letzten eigenen Stelle.
        let legacyUp = EPGSourceReorderPlan.moveUp(rows: rows, id: rows[2].id)
        #expect(legacyUp.plan == .adoptLegacy(playlist: rows[2].playlistID ?? UUID(), position: 1))
        // Unbekannte Kennung.
        #expect(EPGSourceReorderPlan.moveUp(rows: rows, id: UUID()).plan == .none)
    }

    @Test func thePendingOrderPutsKnownRowsFirstAndKeepsNewcomersAtTheEnd() {
        let rows = list(own: 3, legacy: 0)
        let gone = UUID()

        let shown = EPGSourceReorderPlan.applying(pending: [rows[2].id, gone, rows[0].id], to: rows)

        #expect(shown.map(\.id) == [rows[2].id, rows[0].id, rows[1].id], "Fremdes entfällt, Neues folgt hinten")
        #expect(EPGSourceReorderPlan.applying(pending: nil, to: rows) == rows)
    }
}
