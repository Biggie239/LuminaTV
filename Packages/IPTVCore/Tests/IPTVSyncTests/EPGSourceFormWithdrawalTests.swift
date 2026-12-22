import Foundation
import SwiftData
import Testing
import IPTVModels
@testable import IPTVSync

/// B-905 PR 6c, Klasse S (Plan §24.17/§24.18 AS-5, AS-6): Eine abgewiesene, wirkungslose oder gescheiterte
/// Handlung hinterlässt keine Spur — weder eine entwertete Auftragskennung noch einen abgebrochenen Lauf.
@Suite struct EPGSourceFormWithdrawalTests {
    // MARK: - Klasse S (PR #900, §24.17/§24.18): eine Handlung ohne Wirkung hinterlässt keine Spur

    /// Ein laufender Abruf einer eigenen Quelle, gehalten am Riegel, mit der Kennung seines Auftrags.
    private struct HeldRun {
        let ctx: FormsFixture
        let id: UUID
        let latch: CoordinatorLatch
        let run: Task<EPGRunResult?, Never>
        let attempt: UUID?
    }

    private func heldRun() async throws -> HeldRun {
        let latch = CoordinatorLatch()
        let ctx = try FormsFixture(latch: latch)
        let id = try await ctx.addOwn()
        let target = EPGRefreshTarget.external(entryID: id)
        let coordinator = ctx.coordinator
        let run = Task { await coordinator.syncNow(target) }
        #expect(await coordinatorAwaitRunning(ctx.coordinator, target))
        #expect(await ctx.waitForDownloads(1))
        let attempt = try ctx.world.attempt(of: id).id
        #expect(attempt != nil)
        return HeldRun(ctx: ctx, id: id, latch: latch, run: run, attempt: attempt)
    }

    /// S-1: Die erste Prüfung (unter dem Tor, vor der frischen Kennung) lässt zu, die zweite (vor dem Schreiben) weist ab.
    @Test func aRefusalBetweenTheTwoChecksKeepsTheRunningOrderValid() async throws {
        let held = try await heldRun()
        let ctx = held.ctx
        let rowsBefore = try await ctx.rows().count
        let versionsBefore = try ctx.versionCount(held.id)
        let checks = FirstCheckOnly()

        await #expect(throws: EPGSourceActionError.parentalLocked) {
            try await ctx.actions.setAddress(
                entryID: held.id, address: "https://x.example.test/g.xml", legacyPlaylist: nil, adoptionName: "",
                proceed: { checks.next() }
            )
        }

        #expect(checks.calls == 2, "beide Prüfstellen wurden befragt")
        #expect(try ctx.world.attempt(of: held.id).id == held.attempt, "die Kennung des laufenden Abrufs ist wieder die alte")
        held.latch.openUp()
        guard case .updated = await held.run.value else {
            Issue.record("der laufende Abruf wurde von der abgewiesenen Handlung entwertet")
            return
        }
        #expect(try await ctx.rows().count == rowsBefore, "keine Zeile")
        #expect(try ctx.versionCount(held.id) == versionsBefore, "keine Fassung")
    }

    /// AS-5: Gab es noch keine Statuszeile, hinterlässt die zurückgenommene Handlung auch keine.
    @Test func aWithdrawnChangeLeavesNoStatusRowWhenThereWasNone() async throws {
        let ctx = try FormsFixture()
        let id = try await ctx.addOwn()
        let container = ctx.world.container
        func statusRow() throws -> CachedSourceMeta? {
            try SourceMetaSelection.selectMetaRow(for: .programme, sourceID: id, in: ModelContext(container))
        }
        #expect(try statusRow() == nil, "Ausgangslage: noch nie abgerufen, keine Statuszeile")
        let checks = FirstCheckOnly()

        await #expect(throws: EPGSourceActionError.parentalLocked) {
            try await ctx.actions.setAddress(
                entryID: id, address: "https://x.example.test/g.xml", legacyPlaylist: nil, adoptionName: "",
                proceed: { checks.next() }
            )
        }

        #expect(try statusRow() == nil, "kein Zwischenzustand: keine Statuszeile, keine Kennung")
    }

    /// S-3: Ein abgewiesenes Löschen bricht den Lauf nie ab (§24.18 AS-6, Nutzerentscheid).
    @Test func aRefusedDeleteNeverCancelsTheRun() async throws {
        let held = try await heldRun()

        await #expect(throws: EPGSourceActionError.parentalLocked) {
            try await held.ctx.actions.delete(entryID: held.id, legacyPlaylist: nil, adoptionName: "", proceed: { false })
        }

        held.latch.openUp()
        guard case .updated = await held.run.value else {
            Issue.record("das abgewiesene Löschen hat den Lauf abgebrochen")
            return
        }
        #expect(try await held.ctx.state().entry(held.id)?.isDeleted == false)
    }

    /// S-3, Fehlerpfad: Scheitert die Löschzeile (die Quelle ist schon gelöscht), bricht die Handlung den Lauf nie ab.
    @Test func aFailedDeleteNeverCancelsTheRun() async throws {
        let held = try await heldRun()
        try await held.ctx.repository.delete(entryID: held.id)

        await #expect(throws: EPGSourceError.unknownSource) {
            try await held.ctx.actions.delete(
                entryID: held.id, legacyPlaylist: nil, adoptionName: "", proceed: FormsFixture.allow
            )
        }

        #expect(await held.ctx.waitForIdle() == false, "der Abruf hängt weiter am Riegel, er wurde nicht abgebrochen")
        #expect(held.latch.isOpen == false)
        held.latch.openUp()
        _ = await held.run.value
    }

    /// S-3, Altfeld: Eine bereits übernommene Altfeld-Zeile löscht über denselben Weg; abgewiesen läuft der Abruf weiter,
    /// wirksam bricht erst die Löschung ihn ab.
    @Test func aDeleteOfAnAdoptedLegacyRowCancelsOnlyAfterTheDeletion() async throws {
        let latch = CoordinatorLatch()
        let ctx = try FormsFixture(latch: latch)
        let playlist = ctx.fx.playlist.id
        let entry = ctx.fx.entryID
        try await ctx.actions.rename(
            entryID: entry, name: "Übernommen", legacyPlaylist: playlist, adoptionName: FormsFixture.name,
            proceed: FormsFixture.allow
        )
        let target = EPGRefreshTarget.external(entryID: entry)
        let coordinator = ctx.coordinator
        let run = Task { await coordinator.syncNow(target) }
        #expect(await coordinatorAwaitRunning(ctx.coordinator, target))
        #expect(await ctx.waitForDownloads(1))

        await #expect(throws: EPGSourceActionError.parentalLocked) {
            try await ctx.actions.delete(
                entryID: entry, legacyPlaylist: playlist, adoptionName: FormsFixture.name, proceed: { false }
            )
        }
        #expect(latch.isOpen == false)
        let stillRunning = await ctx.waitForIdle() == false
        #expect(stillRunning, "der Lauf hängt weiter am Riegel")

        try await ctx.actions.delete(
            entryID: entry, legacyPlaylist: playlist, adoptionName: FormsFixture.name, proceed: FormsFixture.allow
        )

        #expect(await ctx.waitForIdle(), "die wirksame Löschung bricht den Lauf ab")
        #expect(latch.isOpen == false, "abgebrochen, nicht abgewartet")
        _ = await run.value
        #expect(try await ctx.state().entry(entry)?.isDeleted == true)
    }

    /// S-3, Altfeld-Erstübernahme: Ein abgewiesenes Löschen einer noch nicht übernommenen Zeile schreibt nichts.
    @Test func aRefusedDeleteOfAFreshLegacyRowWritesNothing() async throws {
        let ctx = try FormsFixture()

        await #expect(throws: EPGSourceActionError.parentalLocked) {
            try await ctx.actions.delete(
                entryID: ctx.fx.entryID, legacyPlaylist: ctx.fx.playlist.id, adoptionName: FormsFixture.name,
                proceed: { false }
            )
        }

        #expect(try await ctx.rows().isEmpty, "weder Übernahme noch Löschzeile")
        #expect(try ctx.versionCount(ctx.fx.entryID) == 0)
    }

    /// AS-6: Die Reihenfolge Löschzeile → Räumversuch → Abbruch. Scheitert das Räumen, gilt die Löschzeile, der Lauf
    /// endet trotzdem, und der **echte Abgleich** holt das Räumen nach — fremde Fassungen bleiben.
    @Test func aFailedCleanupStillCancelsTheRunAndTheReconcileRemovesTheVersions() async throws {
        let latch = CoordinatorLatch()
        let ctx = try FormsFixture(latch: latch)
        let id = try await ctx.addOwn("Weg", host: "weg.example.test")
        let foreign = try await ctx.addOwn("Bleibt", host: "bleibt.example.test")
        let target = EPGRefreshTarget.external(entryID: id)
        let coordinator = ctx.coordinator
        let run = Task { await coordinator.syncNow(target) }
        #expect(await coordinatorAwaitRunning(ctx.coordinator, target))
        let failing = EPGSourceRepository(
            modelContainer: ctx.world.container, addressStore: FailingDeleteAllStore(base: ctx.world.device.store)
        )
        let actions = EPGSourceActions(
            sources: failing, credentials: ctx.fx.credentials, isAppleTV: false, isOffered: { true },
            coordinator: { coordinator }
        )

        try await actions.delete(entryID: id, legacyPlaylist: nil, adoptionName: "", proceed: FormsFixture.allow)

        #expect(await ctx.waitForIdle(), "der Lauf endete, obwohl das Räumen scheiterte")
        #expect(latch.isOpen == false)
        _ = await run.value
        #expect(try await ctx.state().entry(id)?.isDeleted == true, "die Löschzeile gilt")
        #expect(try ctx.versionCount(id) == 1, "die Fassung blieb liegen")

        #expect(await reconcile(coordinator))

        #expect(try ctx.versionCount(id) == 0, "der Abgleich räumt auf")
        #expect(try ctx.versionCount(foreign) == 1, "fremde Fassungen bleiben")
    }

    /// S-4: Ein echter Schreibfehler nach der Entwertung lässt die Kennung ungültig (harmloser Neuversuch).
    @Test func aFailedAddressWriteStillInvalidatesTheOrder() async throws {
        let held = try await heldRun()
        await held.ctx.repository.setBeforeRowInsert { throw FormsFailure() }

        await #expect(throws: FormsFailure.self) {
            try await held.ctx.actions.setAddress(
                entryID: held.id, address: "https://x.example.test/g.xml", legacyPlaylist: nil, adoptionName: "",
                proceed: FormsFixture.allow
            )
        }

        #expect(try held.ctx.world.attempt(of: held.id).id != held.attempt, "die Kennung blieb entwertet")
        held.latch.openUp()
        #expect(await held.run.value == .superseded, "der alte Abruf kann keinen Erfolg mehr übernehmen")
    }

    /// S-4, Reset: Beginnt zwischen den Prüfungen ein Reset, wird keine Adresse geschrieben; die Rücknahme scheitert am Reset
    /// und lässt die Kennung entwertet (still protokolliert).
    @Test func aResetBetweenTheChecksWritesNoAddress() async throws {
        let held = try await heldRun()
        let ctx = held.ctx
        let gate = ActivityQuiesce()
        let addressBefore = try await ctx.repository.address(entryID: held.id)
        let rowsBefore = try await ctx.rows().count

        await ActivityQuiesce.$current.withValue(gate) {
            var change = EPGAddressChange(sources: ctx.repository, cache: ctx.world.cache)
            change.writeGuard = EPGWriteGuard.capture(proceed: FormsFixture.allow)
            change.betweenSteps = { gate.engage(.resetIncomplete) }
            await #expect(throws: EPGSourceActionError.interrupted) {
                try await change.setAddress(entryID: held.id, address: "https://x.example.test/g.xml")
            }
        }

        #expect(try await ctx.repository.address(entryID: held.id) == addressBefore, "keine Adresse geschrieben")
        #expect(try await ctx.rows().count == rowsBefore)
        #expect(try ctx.world.attempt(of: held.id).id != held.attempt, "die Rücknahme scheiterte am Reset: entwertet")
        held.latch.openUp()
        _ = await held.run.value
    }
}

/// Eine Freigabe, die nur beim ersten Aufruf zulässt (Klasse S: erste Prüfung wahr, zweite falsch) und mitzählt.
final class FirstCheckOnly: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    var calls: Int { lock.withLock { count } }
    func next() -> Bool { lock.withLock { count += 1; return count == 1 } }
}
