import Foundation
import Testing
import IPTVModels
@testable import IPTVSync

/// B-905 PR 6b, Plan §24.15 A-1 und §24.5 W-20: Freigabe und Reset-Epoche werden an der Schreibstelle **nach dem Warten**
/// frisch geprüft — Änderungszeile und Schlüsselbund bleiben unberührt.
@Suite struct EPGSourceActionsGuardTests {
    // MARK: - A-1: Freigabe und Reset an der Schreibstelle

    @Test func aWriteWaitingWhileParentalLockClosesWritesNothing() async throws {
        let ctx = try ActionsFixture()
        let playlist = ctx.fx.playlist.id
        let open = ActionFlag(true)
        // Erst die Sperre halten, dann die Handlung starten und abwarten, bis sie nachweislich auf die Sperre wartet
        // (die Prüfung beim Auslösen ist da schon gelaufen); erst dann fällt das Tor „Quellen“ zu.
        let write = try await SourceWriteGate.withExclusiveAccess(sourceID: playlist, on: .syncedUserData) {
            let write = Task {
                try await ctx.actions.setEnabled(
                    entryID: ctx.fx.entryID, enabled: false, legacyPlaylist: playlist, adoptionName: "X",
                    proceed: { open.isOn }
                )
            }
            #expect(await ctx.waitForWaiter(playlist), "die Handlung wartet auf die Sperre")
            open.set(false)
            return write
        }

        await #expect(throws: EPGSourceActionError.parentalLocked) { try await write.value }
        #expect(try await ctx.rows().isEmpty, "keine Änderungszeile")
        #expect(try ctx.fx.versionCount(of: ctx.fx.entryID) == 0, "keine Fassung im Schlüsselbund")
        #expect(ctx.fx.device.backend.count == 0, "kein Konto")
    }

    @Test func aWriteWaitingAcrossAResetWritesNothing() async throws {
        let ctx = try ActionsFixture()
        let playlist = ctx.fx.playlist.id
        let quiesce = ActivityQuiesce()
        try await ActivityQuiesce.$current.withValue(quiesce) {
            // Erst die Sperre halten, dann starten und abwarten, bis die Handlung wartet (ihre Epoche ist dann erfasst);
            // erst danach beginnt und endet ein Reset: Die Epoche ist gestiegen, die Sperre wieder frei.
            let write = try await SourceWriteGate.withExclusiveAccess(sourceID: playlist, on: .syncedUserData) {
                let write = Task {
                    try await ctx.actions.setProviderEnabled(
                        playlist: playlist, enabled: false, adoptionName: "X", proceed: ActionsFixture.allow
                    )
                }
                #expect(await ctx.waitForWaiter(playlist), "die Handlung wartet auf die Sperre")
                quiesce.engage()
                quiesce.release()
                return write
            }
            await #expect(throws: EPGSourceActionError.interrupted) { try await write.value }
        }
        #expect(try await ctx.rows().isEmpty, "keine Änderungszeile")
        #expect(try ctx.fx.versionCount(of: ctx.fx.entryID) == 0, "keine Fassung im Schlüsselbund")
        #expect(ctx.fx.device.backend.count == 0)
    }

    @Test func aWriteDuringAResetLeavesNoRowAndNoVersion() async throws {
        let ctx = try ActionsFixture()
        let quiesce = ActivityQuiesce()
        // Ein Reset beginnt genau zwischen dem Schreiben der Fassung und dem Einfügen der Zeile.
        await ctx.repository.setBeforeRowInsert { quiesce.engage() }

        await ActivityQuiesce.$current.withValue(quiesce) {
            await #expect(throws: ActivityQuiesced.self) {
                try await ctx.actions.setEnabled(
                    entryID: ctx.fx.entryID, enabled: false, legacyPlaylist: ctx.fx.playlist.id,
                    adoptionName: "X", proceed: ActionsFixture.allow
                )
            }
        }

        #expect(try await ctx.rows().isEmpty)
        #expect(try ctx.fx.versionCount(of: ctx.fx.entryID) == 0, "die eben geschriebene Fassung ist zurückgenommen")
        quiesce.release()
    }

    @Test func aWriteWhileTheParentalLockIsClosedOnEntryWritesNothing() async throws {
        let ctx = try ActionsFixture()
        let id = try await ctx.addOwn("Eins")
        let before = try await ctx.rows().count

        await #expect(throws: EPGSourceActionError.parentalLocked) {
            try await ctx.actions.setEnabled(
                entryID: id, enabled: false, legacyPlaylist: nil, adoptionName: "", proceed: { false }
            )
        }
        await #expect(throws: EPGSourceActionError.parentalLocked) {
            try await ctx.actions.reorder(.reorder(entryIDs: [id]), adoptionName: "", proceed: { false })
        }
        #expect(try await ctx.rows().count == before)
    }
}
