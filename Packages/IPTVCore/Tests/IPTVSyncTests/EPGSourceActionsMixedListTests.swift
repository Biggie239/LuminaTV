import Foundation
import SwiftData
import Testing
import IPTVModels
@testable import IPTVSync

/// B-905 PR 6b, Plan §24.15 A-5: Umsortieren in einer gemischten Liste aus eigenen Quellen und mehreren Altfeld-Zeilen.
@Suite struct EPGSourceActionsMixedListTests {
    @Test func adoptingALegacyRowBehindTheOtherKeepsTheRowIDsButChangesTheSignature() async throws {
        let ctx = try ActionsFixture()
        let ownA = try await ctx.addOwn("A")
        let ownB = try await ctx.addOwn("B")
        _ = try ctx.addLegacyPlaylists(count: 1)
        func list() throws -> EPGSourceListState {
            let context = ModelContext(ctx.fx.container)
            return EPGSourceListState.build(
                sources: try context.fetch(FetchDescriptor<Source>()),
                changes: try context.fetch(FetchDescriptor<EPGSourceChange>()), metas: [], addresses: nil
            )
        }
        let before = try list()
        #expect(before.ownRows.map(\.kind) == [.own, .own, .legacy, .legacy])
        // Die erste Altfeld-Zeile hinter die zweite ziehen: Sie wird an die Stelle hinter den eigenen Quellen übernommen,
        // die zweite bleibt Altfeld — die Kennungsfolge der Liste ist danach dieselbe wie vorher.
        let move = EPGSourceReorderPlan.move(rows: before.ownRows, from: IndexSet(integer: 2), to: 4)
        #expect(move.plan != .none)

        #expect(try await ctx.actions.reorder(move.plan, adoptionName: "Name", proceed: ActionsFixture.allow) == .changed)

        let after = try list()
        #expect(after.ownRows.map(\.kind) == [.own, .own, .own, .legacy])
        #expect(after.rowIDs == before.rowIDs, "dieselben Kennungen in derselben Folge")
        #expect(after.ownRowSignature != before.ownRowSignature, "aber die Art der Zeile wechselte")
        #expect(after.ownRows.prefix(2).map(\.id) == [ownA, ownB])
    }

    @Test func aMixedListWithSeveralLegacyRowsReordersCorrectly() async throws {
        let ctx = try ActionsFixture()
        let ownA = try await ctx.addOwn("A")
        let ownB = try await ctx.addOwn("B")
        // Zwei weitere Playlists mit Marker-Altfeld neben der des Gerüsts.
        let legacy = [ctx.fx.playlist.id] + (try ctx.addLegacyPlaylists(count: 2))

        func list() throws -> [EPGSourceRow] {
            let context = ModelContext(ctx.fx.container)
            return EPGSourceListState.build(
                sources: try context.fetch(FetchDescriptor<Source>()),
                changes: try context.fetch(FetchDescriptor<EPGSourceChange>()), metas: [], addresses: nil
            ).ownRows
        }

        // 1. Die letzte Altfeld-Zeile an den Anfang ziehen: Sie wird übernommen und steht an Stelle 0.
        var rows = try list()
        #expect(rows.map(\.kind) == [.own, .own, .legacy, .legacy, .legacy])
        let last = rows.count - 1
        let move1 = EPGSourceReorderPlan.move(rows: rows, from: IndexSet(integer: last), to: 0)
        #expect(move1.plan == .adoptLegacy(playlist: try #require(rows[last].playlistID), position: 0))
        #expect(try await ctx.actions.reorder(move1.plan, adoptionName: "Name", proceed: ActionsFixture.allow) == .changed)
        let adoptedFirst = rows[last].id
        rows = try list()
        #expect(rows.map(\.id).prefix(3) == [adoptedFirst, ownA, ownB])
        #expect(rows.suffix(2).allSatisfy { $0.kind == .legacy })

        // 2. Eine eigene Quelle hinter die Altfeld-Zeilen ziehen: Sie steht danach unter den eigenen ganz hinten,
        //    die Altfeld-Zeilen bleiben unberührt.
        let move2 = EPGSourceReorderPlan.move(rows: rows, from: IndexSet(integer: 1), to: rows.count)
        #expect(move2.plan == .reorder(entryIDs: [adoptedFirst, ownB, ownA]))
        #expect(try await ctx.actions.reorder(move2.plan, adoptionName: "Name", proceed: ActionsFixture.allow) == .changed)
        rows = try list()
        #expect(rows.prefix(3).map(\.id) == [adoptedFirst, ownB, ownA])
        #expect(rows.suffix(2).map(\.kind) == [.legacy, .legacy])

        // 3. Die zweite Altfeld-Zeile nach oben auf Stelle 1: übernommen, an Stelle 1 unter den eigenen.
        let secondLegacy = rows[4]
        let move3 = EPGSourceReorderPlan.move(rows: rows, from: IndexSet(integer: 4), to: 1)
        #expect(move3.plan == .adoptLegacy(playlist: try #require(secondLegacy.playlistID), position: 1))
        _ = try await ctx.actions.reorder(move3.plan, adoptionName: "Name", proceed: ActionsFixture.allow)
        rows = try list()
        #expect(rows.prefix(4).map(\.id) == [adoptedFirst, secondLegacy.id, ownB, ownA])
        #expect(rows.last?.kind == .legacy)
        #expect(Set(rows.compactMap(\.playlistID)) == Set(legacy), "alle drei Playlists bleiben in der Liste")
    }
}
