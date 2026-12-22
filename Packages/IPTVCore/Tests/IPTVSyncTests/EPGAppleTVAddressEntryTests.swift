import Foundation
import SwiftData
import Testing
import IPTVModels
@testable import IPTVSync

/// Ein Adressspeicher für Apple TV, dessen lokales Schreiben (`saveLocal`) einen Haken auslöst und scheitern kann; `deleteFails`
/// lässt das Entfernen einer Fassung scheitern. Er bildet den Schlüsselbundzugriff nach, während dem eine Löschzeile eintrifft.
struct HookedLocalStore: EPGAddressStoring, EPGLocalAddressOverwriting {
    let base: EPGAddressStore
    var afterSaveLocal: (@Sendable () -> Void)?
    var saveLocalFails = false
    var deleteFails = false

    func saveLocal(entryID: UUID, version: UUID, address: String) throws {
        if saveLocalFails { throw FormsFailure() }
        try base.saveLocal(entryID: entryID, version: version, address: address)
        afterSaveLocal?()
    }

    func save(entryID: UUID, address: String, version: UUID) throws -> UUID {
        try base.save(entryID: entryID, address: address, version: version)
    }
    func load(entryID: UUID, version: UUID) throws -> String { try base.load(entryID: entryID, version: version) }
    func versionState(entryID: UUID, version: UUID) -> EPGAddressVersionState {
        base.versionState(entryID: entryID, version: version)
    }
    func versions(entryID: UUID) throws -> [UUID] { try base.versions(entryID: entryID) }
    func delete(entryID: UUID, version: UUID) throws {
        if deleteFails { throw FormsFailure() }
        try base.delete(entryID: entryID, version: version)
    }
    func deleteAll(entryID: UUID) throws { try base.deleteAll(entryID: entryID) }
    func purgeVersions(ofEntries entryIDs: Set<UUID>) throws -> Int { try base.purgeVersions(ofEntries: entryIDs) }
    func markPending(entryID: UUID, version: UUID) throws { try base.markPending(entryID: entryID, version: version) }
    func clearPending(entryID: UUID, version: UUID) throws { try base.clearPending(entryID: entryID, version: version) }
    func pendingWrites() throws -> [(entryID: UUID, version: UUID)] { try base.pendingWrites() }
}

/// B-905 PR 7a, Plan §25 (7a-S), Zeilen P-01 bis P-12 und §25.15 AT-3: Auf Apple TV schreibt „Adresse eingeben/ändern“ gerätelokal
/// unter die geltende Fassung — nie eine `address`-Zeile, nie ein synchronisierbares Konto — und prüft wie jede Handlung der
/// Fassade frisch unter dem Tor.
@Suite(.timeLimit(.minutes(3))) struct EPGAppleTVAddressEntryTests {
    private static let newAddress = "https://neu.example.test/g.xml"

    private func statusRow(_ ctx: FormsFixture, _ id: UUID) throws -> CachedSourceMeta? {
        try SourceMetaSelection.selectMetaRow(for: .programme, sourceID: id, in: ModelContext(ctx.world.container))
    }

    private func enter(_ ctx: FormsFixture, _ id: UUID, proceed: @escaping SourceWriteProceed = FormsFixture.allow) async throws {
        try await ctx.actions.setAddress(
            entryID: id, address: Self.newAddress, legacyPlaylist: nil, adoptionName: "", proceed: proceed
        )
    }

    // MARK: - P-01

    @Test func anAppleTVAddressEntryWritesLocallyAndInsertsNoRow() async throws {
        let ctx = try FormsFixture(appleTV: true)
        let id = try await ctx.addOwn("TV", host: "alt.example.test")
        let rowsBefore = try await ctx.rows()
        let versionsBefore = try ctx.world.device.versions(of: id)

        try await enter(ctx, id)

        #expect(try await ctx.rows().map(\.kind) == rowsBefore.map(\.kind), "keine `address`-Zeile")
        #expect(try ctx.world.device.versions(of: id) == versionsBefore, "dieselbe Fassung, kein neues Konto")
        let version = try #require(versionsBefore.first)
        let account = EPGAddressAccount.version(entryID: id, version: version)
        #expect(ctx.world.device.backend.isLocal(account: account) == true, "nie ein synchronisierbares Konto")
        #expect(try await ctx.repository.address(entryID: id) == Self.newAddress)
        #expect(await ctx.waitForDownloads(1))
        #expect(await ctx.waitForIdle())
        #expect(ctx.recorder.downloads.map(\.host) == ["neu.example.test"], "der Folgeabruf nach dem Festschreiben")
    }

    @Test func aNotOfferedBuildWritesNothingOnAppleTV() async throws {
        let ctx = try FormsFixture(isOffered: false, appleTV: true)
        let id = try await ctx.addOwn("TV", host: "alt.example.test")
        let before = try await ctx.repository.address(entryID: id)

        await #expect(throws: EPGSourceActionError.notOffered) { try await enter(ctx, id) }

        #expect(try await ctx.repository.address(entryID: id) == before)
        #expect(try statusRow(ctx, id) == nil)
        #expect(ctx.recorder.downloadCount == 0)
    }

    // MARK: - P-02: Freigabe und Reset zwischen den Prüfungen

    /// Ein laufender Abruf der alten Adresse, gehalten am Riegel, mit der Kennung seines Auftrags.
    private struct HeldRun {
        let ctx: FormsFixture
        let id: UUID
        let latch: CoordinatorLatch
        let run: Task<EPGRunResult?, Never>
        let attempt: UUID?
    }

    private func heldRun() async throws -> HeldRun {
        let latch = CoordinatorLatch()
        let ctx = try FormsFixture(latch: latch, appleTV: true)
        let id = try await ctx.addOwn("TV", host: "alt.example.test")
        let target = EPGRefreshTarget.external(entryID: id)
        let coordinator = ctx.coordinator
        let run = Task { await coordinator.syncNow(target) }
        #expect(await coordinatorAwaitRunning(coordinator, target))
        #expect(await ctx.waitForDownloads(1))
        let attempt = try ctx.world.attempt(of: id).id
        #expect(attempt != nil)
        return HeldRun(ctx: ctx, id: id, latch: latch, run: run, attempt: attempt)
    }

    @Test func aRefusedLocalWriteKeepsTheRunningOrderValid() async throws {
        let held = try await heldRun()
        let ctx = held.ctx
        let before = try await ctx.repository.address(entryID: held.id)
        let checks = FirstCheckOnly()

        await #expect(throws: EPGSourceActionError.parentalLocked) {
            try await enter(ctx, held.id, proceed: { checks.next() })
        }

        #expect(checks.calls == 2, "beide Prüfstellen wurden befragt: unter dem Tor und unmittelbar vor dem Schreiben")
        #expect(try ctx.world.attempt(of: held.id).id == held.attempt, "die Kennung ist wieder die alte")
        #expect(try await ctx.repository.address(entryID: held.id) == before, "nichts geschrieben")
        held.latch.openUp()
        guard case .updated = await held.run.value else {
            Issue.record("der laufende Abruf wurde von der abgewiesenen Handlung entwertet")
            return
        }
        #expect(ctx.recorder.downloads.map(\.host) == ["alt.example.test"], "kein Folgeabruf")
    }

    @Test func aLocalWriteAcrossAResetWritesNothing() async throws {
        let held = try await heldRun()
        let ctx = held.ctx
        let before = try await ctx.repository.address(entryID: held.id)
        let quiesce = ActivityQuiesce()
        let calls = FirstCheckOnly()

        // Ein Reset beginnt und endet zwischen der ersten Prüfung (unter dem Tor) und der zweiten (vor dem Schreiben).
        await ActivityQuiesce.$current.withValue(quiesce) {
            await #expect(throws: EPGSourceActionError.interrupted) {
                try await enter(ctx, held.id, proceed: {
                    if calls.next() { return true }
                    quiesce.engage()
                    quiesce.release()
                    return true
                })
            }
        }

        #expect(try await ctx.repository.address(entryID: held.id) == before, "nichts geschrieben")
        #expect(try ctx.world.attempt(of: held.id).id == held.attempt, "Kennung zurück: der Reset sperrte nicht mehr")
        held.latch.openUp()
        _ = await held.run.value
    }

    /// AT-3: Scheitert die Rücknahme der Kennung, weil ein Reset sperrt, bleibt sie entwertet — und es ist nichts geschrieben.
    @Test func aWithdrawalFailingBecauseOfAResetLeavesTheOrderInvalid() async throws {
        let held = try await heldRun()
        let ctx = held.ctx
        let gate = ActivityQuiesce()
        let before = try await ctx.repository.address(entryID: held.id)

        await ActivityQuiesce.$current.withValue(gate) {
            var change = EPGAddressChange(sources: ctx.repository, cache: ctx.world.cache)
            change.writeGuard = EPGWriteGuard.capture(proceed: FormsFixture.allow)
            change.betweenSteps = { gate.engage(.resetIncomplete) }
            await #expect(throws: EPGSourceActionError.interrupted) {
                try await change.saveLocalAddress(entryID: held.id, address: Self.newAddress)
            }
        }

        #expect(try await ctx.repository.address(entryID: held.id) == before, "keine Adresse geschrieben")
        #expect(try ctx.world.attempt(of: held.id).id != held.attempt, "die Rücknahme scheiterte am Reset: entwertet")
        held.latch.openUp()
        _ = await held.run.value
    }

    // MARK: - P-06, P-07, P-08

    @Test func aLocalWriteOnADeletedSourceLeavesNoVersion() async throws {
        let ctx = try FormsFixture(appleTV: true)
        let id = try await ctx.addOwn("TV", host: "alt.example.test")
        try await ctx.repository.delete(entryID: id)
        #expect(ctx.world.device.backend.count == 0)

        await #expect(throws: EPGSourceError.unknownSource) { try await enter(ctx, id) }

        #expect(ctx.world.device.backend.count == 0, "kein Konto einer gelöschten Quelle")
        #expect(ctx.recorder.downloadCount == 0)
    }

    @Test func aLocalWriteTargetsTheVersionReadUnderTheGate() async throws {
        let ctx = try FormsFixture(appleTV: true)
        let id = try await ctx.addOwn("TV", host: "alt.example.test")
        let first = try #require(try ctx.world.device.versions(of: id).first)
        // Die geltende Fassung wechselt (eine Zeile vom iPhone) vor dem Sichern.
        try await ctx.repository.setAddress(entryID: id, address: "https://zweite.example.test/g.xml")
        let oldText = try ctx.world.device.store.load(entryID: id, version: first)
        let current = try #require(try await ctx.state().entry(id)?.addressVersionID)
        #expect(current != first)

        try await enter(ctx, id)

        #expect(try ctx.world.device.store.load(entryID: id, version: current) == Self.newAddress, "unter der gelesenen Fassung")
        #expect(try ctx.world.device.store.load(entryID: id, version: first) == oldText, "die ältere Fassung bleibt")
    }

    @Test func aLocalWriteWithoutAVersionWritesNothing() async throws {
        let ctx = try FormsFixture(appleTV: true)
        // Eine lebende Quelle, deren Adresszeile noch unterwegs ist: `create` ohne Fassung.
        let id = UUID()
        try await ctx.world.device.deliver([epgRow(.create, id, name: "Unterwegs", flag: true, index: 0)])
        #expect(try await ctx.state().entry(id)?.isDeleted == false)
        #expect(try await ctx.state().entry(id)?.addressVersionID == nil)

        await #expect(throws: EPGSourceError.noAddressVersion) { try await enter(ctx, id) }

        #expect(ctx.world.device.backend.count == 0, "kein Konto")
        #expect(try statusRow(ctx, id) == nil, "Kennung zurück: keine Spur")
        #expect(ctx.recorder.downloadCount == 0, "kein Folgeabruf")
    }

    // MARK: - P-09, P-10: Altfeld-Zeilen

    @Test func anAppleTVNeverAdoptsByAddressEntry() async throws {
        let ctx = try FormsFixture(appleTV: true)

        await #expect(throws: EPGAdoptionError.blockedOnAppleTV) {
            try await ctx.actions.setAddress(
                entryID: ctx.fx.entryID, address: Self.newAddress, legacyPlaylist: ctx.fx.playlist.id,
                adoptionName: FormsFixture.name, proceed: FormsFixture.allow
            )
        }

        #expect(try await ctx.rows().isEmpty, "keine Übernahme, keine Zeile")
        #expect(ctx.world.device.backend.count == 0, "kein Konto")
        #expect(try statusRow(ctx, ctx.fx.entryID) == nil, "Kennung unberührt")
        #expect(ctx.recorder.downloadCount == 0)
    }

    @Test func aStaleLegacyRowOnAppleTVWritesLocally() async throws {
        let ctx = try FormsFixture(appleTV: true)
        // Das iPhone übernimmt inzwischen das Altfeld (hier: dieselbe Zeilenmenge, gewöhnliche Fassade).
        let phone = EPGSourceActions(
            sources: ctx.repository, credentials: ctx.fx.credentials, isAppleTV: false, isOffered: { true }
        )
        try await phone.rename(
            entryID: ctx.fx.entryID, name: "Vom iPhone", legacyPlaylist: ctx.fx.playlist.id,
            adoptionName: FormsFixture.name, proceed: FormsFixture.allow
        )
        let rowsBefore = try await ctx.rows().count
        let entry = ctx.fx.entryID
        let version = try #require(try await ctx.state().entry(entry)?.addressVersionID)

        // Die Oberfläche des Apple TV zeigt noch die Altfeld-Zeile.
        try await ctx.actions.setAddress(
            entryID: entry, address: Self.newAddress, legacyPlaylist: ctx.fx.playlist.id, adoptionName: FormsFixture.name,
            proceed: FormsFixture.allow
        )

        #expect(try await ctx.rows().count == rowsBefore, "lokal geschrieben: keine Zeile")
        #expect(try ctx.world.device.store.load(entryID: entry, version: version) == Self.newAddress)
        let account = EPGAddressAccount.version(entryID: entry, version: version)
        #expect(ctx.world.device.backend.isLocal(account: account) == true)
        #expect(await ctx.waitForDownloads(1))
    }

    // MARK: - AT-3: getrennte Ausgänge

    /// Ein Schlüsselbundfehler nach der Entwertung: Kennung bleibt entwertet (S-4), Konto unberührt, kein Folgeabruf.
    @Test func aKeychainFailureKeepsTheOrderInvalidAndTheAccountUntouched() async throws {
        let ctx = try FormsFixture(appleTV: true)
        let id = try await ctx.addOwn("TV", host: "alt.example.test")
        let before = try await ctx.repository.address(entryID: id)
        var store = HookedLocalStore(base: ctx.world.device.store)
        store.saveLocalFails = true
        let coordinator = ctx.coordinator
        let actions = EPGSourceActions(
            sources: EPGSourceRepository(modelContainer: ctx.world.container, addressStore: store),
            credentials: ctx.fx.credentials, isAppleTV: true, isOffered: { true }, coordinator: { coordinator }
        )

        await #expect(throws: FormsFailure.self) {
            try await actions.setAddress(
                entryID: id, address: Self.newAddress, legacyPlaylist: nil, adoptionName: "", proceed: FormsFixture.allow
            )
        }

        #expect(try await ctx.repository.address(entryID: id) == before, "Konto unberührt")
        #expect(try statusRow(ctx, id)?.lastProgrammeAttemptID != nil, "Kennung bleibt entwertet (S-4)")
        #expect(ctx.recorder.downloadCount == 0, "kein Folgeabruf")
    }

    /// Geschrieben, dann ferngelöscht: Kennung bleibt entwertet (AS-5), das Konto der gelöschten Quelle ist weg, kein Folgeabruf.
    @Test func aWriteFollowedByARemoteDeletionLeavesNoAccountAndNoFollowUp() async throws {
        let ctx = try FormsFixture(appleTV: true)
        let id = try await ctx.addOwn("TV", host: "alt.example.test")
        let container = ctx.world.container
        var store = HookedLocalStore(base: ctx.world.device.store)
        store.afterSaveLocal = {
            // Während des Schlüsselbundzugriffs trifft die Löschzeile von einem anderen Gerät ein.
            let context = ModelContext(container)
            context.insert(epgRow(.delete, id, counter: 1, at: 100).makeModel())
            try? context.save()
        }
        let coordinator = ctx.coordinator
        let actions = EPGSourceActions(
            sources: EPGSourceRepository(modelContainer: container, addressStore: store),
            credentials: ctx.fx.credentials, isAppleTV: true, isOffered: { true }, coordinator: { coordinator }
        )

        await #expect(throws: EPGSourceError.unknownSource) {
            try await actions.setAddress(
                entryID: id, address: Self.newAddress, legacyPlaylist: nil, adoptionName: "", proceed: FormsFixture.allow
            )
        }

        #expect(ctx.world.device.backend.count == 0, "kein Konto einer gelöschten Quelle")
        #expect(try statusRow(ctx, id)?.lastProgrammeAttemptID != nil, "die Kennung wurde nicht zurückgenommen (AS-5)")
        #expect(ctx.recorder.downloadCount == 0, "kein Folgeabruf")
    }

    /// Scheitert dabei auch das Räumen, bleibt das Konto — zugesagt wird kein leeres Konto, der Abgleich räumt später.
    @Test func aFailedCleanupAfterARemoteDeletionKeepsTheAccountForTheReconcile() async throws {
        let ctx = try FormsFixture(appleTV: true)
        let id = try await ctx.addOwn("TV", host: "alt.example.test")
        let container = ctx.world.container
        var store = HookedLocalStore(base: ctx.world.device.store)
        store.deleteFails = true
        store.afterSaveLocal = {
            let context = ModelContext(container)
            context.insert(epgRow(.delete, id, counter: 1, at: 100).makeModel())
            try? context.save()
        }
        let actions = EPGSourceActions(
            sources: EPGSourceRepository(modelContainer: container, addressStore: store),
            credentials: ctx.fx.credentials, isAppleTV: true, isOffered: { true }
        )

        await #expect(throws: EPGSourceError.unknownSource) {
            try await actions.setAddress(
                entryID: id, address: Self.newAddress, legacyPlaylist: nil, adoptionName: "", proceed: FormsFixture.allow
            )
        }

        #expect(try ctx.world.device.versions(of: id).count == 1, "das Räumen scheiterte: das Konto bleibt")
        _ = try ctx.world.device.store.purgeVersions(ofEntries: [id])
        #expect(try ctx.world.device.versions(of: id).isEmpty, "der spätere Abgleich räumt")
    }
}
