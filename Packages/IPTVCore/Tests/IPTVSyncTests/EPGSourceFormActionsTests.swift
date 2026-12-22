import Foundation
import SwiftData
import Testing
import IPTVModels
@testable import IPTVSync

/// Gerüst der Formular-Tests (B-905 PR 6c): ein Gerät mit offenem Schalter, dem Koordinator **desselben** Containers, der
/// Übernahme-Ausstattung (Playlist mit Altfeld) und die Fassade, die Koordinator und Container teilt.
struct FormsFixture {
    let world: CoordinatorWorld
    let fx: AdoptionFixture
    let coordinator: EPGRefreshCoordinator
    let actions: EPGSourceActions
    static let allow: SourceWriteProceed = { true }
    static let name = "Lokalisierter Name"

    var recorder: CoordinatorRecorder { world.recorder }
    var repository: EPGSourceRepository { world.device.repository }

    init(
        marker: Bool = true, address: String? = AdoptionFixture.legacyAddress, isOffered: Bool = true,
        latch: CoordinatorLatch? = nil, latchedHost: String? = nil, ignoringCancellation: Bool = false,
        provider: (@Sendable (UUID, Bool) async throws -> ProgrammeRefreshOutcome)? = nil, appleTV: Bool = false
    ) throws {
        // `appleTV` (B-905 PR 7a): Gerät und Fassade sind Apple TV — gerätelokaler Speicher, der lokal überschreiben darf.
        world = try CoordinatorWorld(device: appleTV ? try EPGDevice(isAppleTV: true) : nil)
        fx = try AdoptionFixture(marker: marker, address: address, device: world.device)
        // `ignoringCancellation`: Der Riegel des Hosts endet nicht mit einem Abbruch — ein zu spät abgebrochener Abruf.
        let hostLatches = (ignoringCancellation ? latchedHost.flatMap { host in latch.map { [host: $0] } } : nil) ?? [:]
        coordinator = world.coordinator(
            provider: provider,
            download: ignoringCancellation
                ? world.download(hostLatches: hostLatches, ignoringCancellation: Set(hostLatches.keys))
                : world.download(latch: latch, latchedHost: latchedHost)
        )
        let coordinator = coordinator
        actions = EPGSourceActions(
            sources: world.device.repository, credentials: fx.credentials, isAppleTV: appleTV,
            isOffered: { isOffered }, coordinator: { coordinator }
        )
    }

    func rows() async throws -> [EPGChangeRow] { try await world.device.allRows() }

    @discardableResult
    func addOwn(_ name: String = "Eins", host: String = "epg.example.test") async throws -> UUID {
        try await world.addExternal(name: name, host: host)
    }

    func state() async throws -> EPGSettings { try await repository.settings() }

    func versionCount(_ entryID: UUID) throws -> Int { try world.device.versions(of: entryID).count }

    /// Wartet (gedeckelt), bis ein Aufrufer auf die Nutzerdaten-Sperre dieser Playlist wartet.
    func waitForWaiter(_ playlist: UUID) async -> Bool {
        for _ in 0..<1000 {
            if await SourceWriteGate.syncedUserData.state(sourceID: playlist).waiting > 0 { return true }
            try? await Task.sleep(for: .milliseconds(5))
        }
        return false
    }

    func waitForDownloads(_ count: Int) async -> Bool {
        let recorder = recorder
        return await coordinatorWaitUntil { recorder.downloadCount >= count }
    }

    func waitForIdle() async -> Bool {
        let coordinator = coordinator
        return await coordinatorWaitUntil {
            let snapshot = await coordinator.queueSnapshot()
            return snapshot.running == nil && snapshot.queued.isEmpty
        }
    }
}

/// B-905 PR 6c, Plan §24.6 F-01, F-03, F-04, F-15, F-17 bis F-19, F-21 (Paketseite) und §24.15 A-5, A-6, N-11: die
/// Formular-Handlungen der Fassade.
@Suite struct EPGSourceFormActionsTests {
    // MARK: - F-01, F-03, F-04: Hinzufügen

    @Test func savingCreatesOneSourceAndStartsItsSync() async throws {
        let ctx = try FormsFixture()

        let id = try await ctx.actions.create(
            name: "Neu", address: "https://neu.example.test/g.xml", proceed: FormsFixture.allow
        )

        let rows = try await ctx.rows()
        #expect(rows.map(\.kind) == [.create], "genau eine Zeile")
        #expect(rows.first?.displayName == "Neu")
        #expect(await ctx.waitForDownloads(1), "der erste Abruf beginnt sofort (N-6)")
        #expect(await ctx.waitForIdle())
        #expect(ctx.recorder.downloads.map(\.host) == ["neu.example.test"], "genau ein Abruf, der der neuen Adresse")
        #expect(try await ctx.world.titles(id).isEmpty == false, "das Programm ist geladen")
    }

    @Test func aCreateBeyondTheLimitKeepsTheForm() async throws {
        let ctx = try FormsFixture()
        for index in 0..<5 { try await ctx.addOwn("Q\(index)", host: "q\(index).example.test") }
        let rowsBefore = try await ctx.rows().count
        let accountsBefore = ctx.world.device.backend.count

        await #expect(throws: EPGSourceError.limitReached) {
            try await ctx.actions.create(
                name: "Sechste", address: "https://sechste.example.test/g.xml", proceed: FormsFixture.allow
            )
        }
        #expect(try await ctx.rows().count == rowsBefore, "keine Zeile")
        #expect(ctx.world.device.backend.count == accountsBefore, "keine Fassung")
        #expect(ctx.recorder.downloadCount == 0, "kein Abruf")
    }

    @Test func invalidAddressesNeverReachTheStore() async throws {
        let ctx = try FormsFixture()
        for address in ["", "   ", "kein url", "ftp://epg.example.test/x.xml", "http://", "file:///etc/hosts"] {
            await #expect(throws: EPGSourceError.invalidAddress) {
                try await ctx.actions.create(name: "X", address: address, proceed: FormsFixture.allow)
            }
        }
        #expect(try await ctx.rows().isEmpty)
        #expect(ctx.world.device.backend.count == 0)
        #expect(ctx.recorder.downloadCount == 0)
    }

    @Test func theDefaultNameNeverDerivesFromTheAddress() async throws {
        let ctx = try FormsFixture()
        // Das Paket erfindet keinen Namen: Ein leerer Name ist ein Fehler, nie „Eigene Quelle n“ oder der Host.
        for name in ["", "   ", "\n"] {
            await #expect(throws: EPGSourceError.invalidName) {
                try await ctx.actions.create(
                    name: name, address: "https://geheim.example.test/g.xml?token=geheim", proceed: FormsFixture.allow
                )
            }
        }
        #expect(try await ctx.rows().isEmpty)
        #expect(ctx.world.device.backend.count == 0)
    }

    // MARK: - F-15: Intervall

    @Test func theIntervalPickerShowsTheStoredValue() async throws {
        let ctx = try FormsFixture()
        let id = try await ctx.addOwn()
        func row() async throws -> EPGSourceRow {
            let context = ModelContext(ctx.world.container)
            let state = EPGSourceListState.build(
                sources: try context.fetch(FetchDescriptor<Source>()),
                changes: try context.fetch(FetchDescriptor<EPGSourceChange>()),
                metas: try context.fetch(FetchDescriptor<CachedSourceMeta>()), addresses: nil
            )
            return try #require(state.ownRows.first { $0.id == id })
        }
        #expect(try await row().intervalHours == nil, "nie gesetzt: es gilt die Vorgabe")

        for hours in [24, 0, 6, 48] {
            try await ctx.actions.setInterval(
                entryID: id, hours: hours, legacyPlaylist: nil, adoptionName: "", proceed: FormsFixture.allow
            )
            #expect(try await row().intervalHours == hours, "sofort gespeichert und gelesen")
        }
        await #expect(throws: EPGSourceError.invalidInterval) {
            try await ctx.actions.setInterval(
                entryID: id, hours: 7, legacyPlaylist: nil, adoptionName: "", proceed: FormsFixture.allow
            )
        }
        #expect(try await row().intervalHours == 48, "ein ungültiger Wert ändert nichts")
    }

    @Test func providerIntervalAdoptsOnlyWhenALegacyFieldExists() async throws {
        let withField = try FormsFixture(marker: true)
        try await withField.actions.setProviderInterval(
            playlist: withField.fx.playlist.id, hours: 24, adoptionName: FormsFixture.name, proceed: FormsFixture.allow
        )
        let adopted = try await withField.rows()
        #expect(adopted.filter { $0.kind == .adopt }.count == 1)
        #expect(adopted.filter { $0.kind == .providerInterval }.count == 1)
        #expect(adopted.first { $0.kind == .adopt }?.displayName == FormsFixture.name, "lokalisierter Name (B-4)")

        let without = try FormsFixture(marker: false)
        try await without.actions.setProviderInterval(
            playlist: without.fx.playlist.id, hours: 6, adoptionName: FormsFixture.name, proceed: FormsFixture.allow
        )
        let ordinary = try await without.rows()
        #expect(ordinary.map(\.kind) == [.providerInterval], "ohne Altfeld gibt es nichts zu übernehmen")
        #expect(try await without.state().providerIntervalByPlaylist[without.fx.playlist.id] == 6)

        await #expect(throws: EPGSourceError.invalidInterval) {
            try await without.actions.setProviderInterval(
                playlist: without.fx.playlist.id, hours: 5, adoptionName: "", proceed: FormsFixture.allow
            )
        }
        #expect(try await without.rows().count == 1)
    }

    // MARK: - F-17, N-11, F-16: Abruf

    @Test func anIneffectiveSourceOffersNoSync() async throws {
        let ctx = try FormsFixture()
        let id = try await ctx.addOwn()
        try await ctx.repository.setEnabled(entryID: id, enabled: false)

        let result = try await ctx.actions.syncNow(.external(entryID: id), proceed: FormsFixture.allow)

        #expect(result == .superseded, "ohne Wirksamkeit gibt es keinen Abruf, ohne Wort")
        #expect(ctx.recorder.downloadCount == 0)
        #expect(await ctx.coordinator.status()[.external(entryID: id)] == nil, "kein Status, kein Fehler")
    }

    @Test func syncingALegacyRowNeverAdopts() async throws {
        let ctx = try FormsFixture()
        let playlist = ctx.fx.playlist.id

        let result = try await ctx.actions.syncNow(.provider(playlist: playlist), proceed: FormsFixture.allow)

        #expect(result == .updated(count: 1, truncated: false), "der Anbieter-Abruf lief")
        #expect(ctx.recorder.providerCalls.map(\.playlist) == [playlist])
        #expect(try await ctx.rows().isEmpty, "nichts nach iCloud: keine Übernahme, keine Zeile")
        #expect(try ctx.versionCount(ctx.fx.entryID) == 0)
        #expect(ctx.world.device.backend.count == 0, "kein Konto")
        #expect(try ctx.fx.sourceFields().count == 1)
    }

    @Test func syncAndCancelLeaveNoErrorState() async throws {
        let latch = CoordinatorLatch()
        let ctx = try FormsFixture(latch: latch)
        let id = try await ctx.addOwn()
        let target = EPGRefreshTarget.external(entryID: id)

        // Zweimal „Jetzt synchronisieren“: Der zweite Wunsch schließt sich dem laufenden Lauf an.
        let first = Task { try await ctx.actions.syncNow(target, proceed: FormsFixture.allow) }
        #expect(await coordinatorAwaitRunning(ctx.coordinator, target))
        let second = Task { try await ctx.actions.syncNow(target, proceed: FormsFixture.allow) }
        #expect(await coordinatorAwaitWishes(ctx.coordinator, target, 2))
        // `coordinatorAwaitRunning` greift vor dem eigentlichen Abrufstart; auf den begonnenen Abruf warten (B-961).
        #expect(await coordinatorWaitUntil { ctx.recorder.downloadCount == 1 }, "ein Abruf, nicht zwei")

        try await ctx.actions.cancelSync(target)

        #expect(try await first.value == nil, "abgebrochen: kein Ergebnis")
        #expect(try await second.value == nil)
        #expect(await ctx.waitForIdle())
        #expect(await ctx.coordinator.status()[target] == nil, "kein Fehlerstatus, kein Wort (K-16)")
        #expect(ctx.recorder.downloadCount == 1)
    }

    // MARK: - F-18, F-19, A-5, A-6: Löschen und Adresse eingeben

    @Test func deleteCancelsTheRunAndLeavesNoVersion() async throws {
        let latch = CoordinatorLatch()
        let ctx = try FormsFixture(latch: latch)
        let id = try await ctx.addOwn()
        let target = EPGRefreshTarget.external(entryID: id)
        let run = Task { try await ctx.actions.syncNow(target, proceed: FormsFixture.allow) }
        #expect(await coordinatorWaitUntil { ctx.recorder.downloadCount == 1 })
        #expect(try ctx.versionCount(id) == 1)

        try await ctx.actions.delete(entryID: id, legacyPlaylist: nil, adoptionName: "", proceed: FormsFixture.allow)

        // Der Lauf endete **ohne** dass der Riegel geöffnet wurde: Er wurde abgebrochen, nicht abgewartet.
        #expect(await ctx.waitForIdle(), "erst der Lauf, dann die Zeile")
        #expect(latch.isOpen == false)
        _ = try await run.value
        #expect(try await ctx.state().entry(id)?.isDeleted == true, "die Löschzeile gilt")
        #expect(try ctx.versionCount(id) == 0, "kein Konto bleibt")
        #expect(ctx.world.device.backend.count == 0)
        #expect(await ctx.coordinator.status()[target] == nil)
        #expect(try await ctx.world.titles(id).isEmpty)
    }

    @Test func aLegacyRowCanBeDeletedWithoutAnAddress() async throws {
        let ctx = try FormsFixture(address: nil)

        try await ctx.actions.delete(
            entryID: ctx.fx.entryID, legacyPlaylist: ctx.fx.playlist.id, adoptionName: FormsFixture.name,
            proceed: FormsFixture.allow
        )

        let rows = try await ctx.rows()
        #expect(Set(rows.map(\.kind)) == [.adopt, .delete] && rows.count == 2, "Übernahme plus Löschzeile, ohne Adresse")
        #expect(rows.first { $0.kind == .adopt }?.displayName == FormsFixture.name)
        #expect(try await ctx.state().entry(ctx.fx.entryID)?.isDeleted == true)
        #expect(try ctx.versionCount(ctx.fx.entryID) == 0)
    }

    @Test func aLegacyRowWithoutAddressAcceptsOnlyDeleteAndAnAddressEntry() async throws {
        let ctx = try FormsFixture(address: nil)
        let playlist = ctx.fx.playlist.id
        // Alles andere ist gesperrt (A-5) — und schreibt nichts.
        await #expect(throws: EPGAdoptionError.addressMissingOnDevice) {
            try await ctx.actions.rename(
                entryID: ctx.fx.entryID, name: "X", legacyPlaylist: playlist, adoptionName: "Y", proceed: FormsFixture.allow
            )
        }
        await #expect(throws: EPGAdoptionError.addressMissingOnDevice) {
            try await ctx.actions.setInterval(
                entryID: ctx.fx.entryID, hours: 6, legacyPlaylist: playlist, adoptionName: "Y", proceed: FormsFixture.allow
            )
        }
        #expect(try await ctx.rows().isEmpty)

        try await ctx.actions.setAddress(
            entryID: ctx.fx.entryID, address: "https://eingegeben.example.test/g.xml", legacyPlaylist: playlist,
            adoptionName: FormsFixture.name, proceed: FormsFixture.allow
        )

        let entry = try #require(try await ctx.state().entry(ctx.fx.entryID))
        #expect(entry.isDeleted == false)
        #expect(try ctx.versionCount(ctx.fx.entryID) == 1, "genau die eingegebene Fassung")
        #expect(try await ctx.repository.address(entryID: ctx.fx.entryID) == "https://eingegeben.example.test/g.xml")
        #expect(await ctx.waitForDownloads(1), "und sofort geladen (N-6)")
        #expect(ctx.recorder.downloads.map(\.host) == ["eingegeben.example.test"])
    }

    @Test func aFailedVersionCleanupKeepsTheDeleteRowValid() async throws {
        let ctx = try FormsFixture()
        let id = try await ctx.addOwn("Weg", host: "weg.example.test")
        let foreign = try await ctx.addOwn("Bleibt", host: "bleibt.example.test")
        // Das Entfernen der Fassungen scheitert; die Löschzeile steht trotzdem.
        let failing = EPGSourceRepository(
            modelContainer: ctx.world.container, addressStore: FailingDeleteAllStore(base: ctx.world.device.store)
        )
        let actions = EPGSourceActions(
            sources: failing, credentials: ctx.fx.credentials, isAppleTV: false, isOffered: { true }
        )

        try await actions.delete(entryID: id, legacyPlaylist: nil, adoptionName: "", proceed: FormsFixture.allow)

        #expect(try await ctx.state().entry(id)?.isDeleted == true, "die Löschzeile ist gültig")
        #expect(try ctx.versionCount(id) == 1, "die Fassung blieb liegen")
        // Der spätere Abgleich räumt auf (`purgeVersions`) und lässt die Fassungen fremder Quellen stehen.
        _ = try ctx.world.device.store.purgeVersions(ofEntries: [id])
        #expect(try ctx.versionCount(id) == 0)
        #expect(try ctx.versionCount(foreign) == 1, "fremde Fassungen bleiben")
    }

    @Test func anAdoptionWithAnAddressChangeThatFailsRollsBackBothVersions() async throws {
        let ctx = try FormsFixture()
        await ctx.repository.setBeforeRowInsert { throw FormsFailure() }

        await #expect(throws: FormsFailure.self) {
            try await ctx.actions.setAddress(
                entryID: ctx.fx.entryID, address: "https://neu.example.test/g.xml", legacyPlaylist: ctx.fx.playlist.id,
                adoptionName: FormsFixture.name, proceed: FormsFixture.allow
            )
        }

        #expect(try await ctx.rows().isEmpty, "keine Übernahme, keine Adresszeile")
        #expect(try ctx.versionCount(ctx.fx.entryID) == 0, "beide neuen Fassungen sind zurückgenommen")
        #expect(ctx.world.device.backend.count == 0)
        #expect(ctx.recorder.downloadCount == 0)
        #expect(try ctx.fx.sourceFields().count == 1, "die Playlist ist unberührt")
    }
}

/// B-905 PR 6c, Plan §24.6 F-14, F-21 (Paketseite) und §24.15 A-1: geschlossen, geprüft, überholt.
@Suite struct EPGSourceFormGuardTests {
    // MARK: - F-21 (Paketseite), A-1: geschlossen und geprüft

    @Test func closedGateFormActionsWriteNothing() async throws {
        let ctx = try FormsFixture(isOffered: false)
        let playlist = ctx.fx.playlist.id
        let entry = ctx.fx.entryID
        let allow = FormsFixture.allow
        await #expect(throws: EPGSourceActionError.notOffered) {
            try await ctx.actions.create(name: "X", address: "https://x.example.test/g.xml", proceed: allow)
        }
        await #expect(throws: EPGSourceActionError.notOffered) {
            try await ctx.actions.rename(entryID: entry, name: "X", legacyPlaylist: playlist, adoptionName: "Y", proceed: allow)
        }
        await #expect(throws: EPGSourceActionError.notOffered) {
            try await ctx.actions.setInterval(entryID: entry, hours: 6, legacyPlaylist: playlist, adoptionName: "Y", proceed: allow)
        }
        await #expect(throws: EPGSourceActionError.notOffered) {
            try await ctx.actions.setAddress(
                entryID: entry, address: "https://x.example.test/g.xml", legacyPlaylist: playlist, adoptionName: "Y",
                proceed: allow
            )
        }
        await #expect(throws: EPGSourceActionError.notOffered) {
            try await ctx.actions.delete(entryID: entry, legacyPlaylist: playlist, adoptionName: "Y", proceed: allow)
        }
        await #expect(throws: EPGSourceActionError.notOffered) {
            try await ctx.actions.setProviderInterval(playlist: playlist, hours: 6, adoptionName: "Y", proceed: allow)
        }
        await #expect(throws: EPGSourceActionError.notOffered) {
            try await ctx.actions.syncNow(.provider(playlist: playlist), proceed: allow)
        }
        await #expect(throws: EPGSourceActionError.notOffered) { try await ctx.actions.cancelSync(.provider(playlist: playlist)) }
        #expect(try await ctx.rows().isEmpty)
        #expect(ctx.world.device.backend.count == 0)
        #expect(ctx.recorder.downloadCount == 0)
        #expect(ctx.recorder.providerCalls.isEmpty)
    }

    @Test func everyFormActionIsRefusedWhileTheParentalLockIsClosed() async throws {
        let ctx = try FormsFixture()
        let id = try await ctx.addOwn()
        let playlist = ctx.fx.playlist.id
        let before = try await ctx.rows().count
        let locked: SourceWriteProceed = { false }
        await #expect(throws: EPGSourceActionError.parentalLocked) {
            try await ctx.actions.create(name: "X", address: "https://x.example.test/g.xml", proceed: locked)
        }
        await #expect(throws: EPGSourceActionError.parentalLocked) {
            try await ctx.actions.rename(entryID: id, name: "X", legacyPlaylist: nil, adoptionName: "", proceed: locked)
        }
        await #expect(throws: EPGSourceActionError.parentalLocked) {
            try await ctx.actions.setInterval(entryID: id, hours: 6, legacyPlaylist: nil, adoptionName: "", proceed: locked)
        }
        await #expect(throws: EPGSourceActionError.parentalLocked) {
            try await ctx.actions.setAddress(
                entryID: id, address: "https://x.example.test/g.xml", legacyPlaylist: nil, adoptionName: "", proceed: locked
            )
        }
        await #expect(throws: EPGSourceActionError.parentalLocked) {
            try await ctx.actions.delete(entryID: id, legacyPlaylist: nil, adoptionName: "", proceed: locked)
        }
        await #expect(throws: EPGSourceActionError.parentalLocked) {
            try await ctx.actions.setProviderInterval(playlist: playlist, hours: 6, adoptionName: "", proceed: locked)
        }
        await #expect(throws: EPGSourceActionError.parentalLocked) {
            try await ctx.actions.syncNow(.external(entryID: id), proceed: locked)
        }
        #expect(try await ctx.rows().count == before)
        #expect(ctx.recorder.downloadCount == 0)
        #expect(ctx.world.device.backend.count == 1, "nur die Fassung der vorhandenen Quelle")
    }

    @Test func aRefusedAddressChangeKeepsTheRunningOrderValid() async throws {
        let latch = CoordinatorLatch()
        let ctx = try FormsFixture(latch: latch)
        let id = try await ctx.addOwn()
        let target = EPGRefreshTarget.external(entryID: id)
        let run = Task { await ctx.coordinator.syncNow(target) }
        #expect(await coordinatorAwaitRunning(ctx.coordinator, target))
        // Erst wenn der Abruf läuft (der Download begann), ist sein Auftrag angemeldet und seine Kennung gesetzt.
        #expect(await ctx.waitForDownloads(1))
        let attemptBefore = try ctx.world.attempt(of: id).id
        #expect(attemptBefore != nil)

        await #expect(throws: EPGSourceActionError.parentalLocked) {
            try await ctx.actions.setAddress(
                entryID: id, address: "https://x.example.test/g.xml", legacyPlaylist: nil, adoptionName: "",
                proceed: { false }
            )
        }
        await #expect(throws: EPGSourceActionError.parentalLocked) {
            try await ctx.actions.delete(entryID: id, legacyPlaylist: nil, adoptionName: "", proceed: { false })
        }

        #expect(try ctx.world.attempt(of: id).id == attemptBefore, "die abgewiesene Handlung machte den Auftrag nicht ungültig")
        latch.openUp()
        guard case .updated = await run.value else {
            Issue.record("der Lauf wurde von einer abgewiesenen Handlung berührt")
            return
        }
    }

    @Test func aFormWriteWaitingAcrossAResetWritesNothing() async throws {
        let ctx = try FormsFixture()
        let playlist = ctx.fx.playlist.id
        let quiesce = ActivityQuiesce()
        try await ActivityQuiesce.$current.withValue(quiesce) {
            let write = try await SourceWriteGate.withExclusiveAccess(sourceID: playlist, on: .syncedUserData) {
                let write = Task {
                    try await ctx.actions.setAddress(
                        entryID: ctx.fx.entryID, address: "https://x.example.test/g.xml", legacyPlaylist: playlist,
                        adoptionName: "X", proceed: FormsFixture.allow
                    )
                }
                #expect(await ctx.waitForWaiter(playlist), "die Handlung wartet auf die Sperre")
                quiesce.engage()
                quiesce.release()
                return write
            }
            await #expect(throws: EPGSourceActionError.interrupted) { try await write.value }
        }
        #expect(try await ctx.rows().isEmpty)
        #expect(try ctx.versionCount(ctx.fx.entryID) == 0)
        #expect(ctx.world.device.backend.count == 0)
    }

    // MARK: - F-14 an der Fassade

    @Test func anAddressChangeSupersedesTheRunningFetch() async throws {
        let latch = CoordinatorLatch()
        let ctx = try FormsFixture(latch: latch, latchedHost: "alt.example.test")
        let id = try await ctx.addOwn("Alt", host: "alt.example.test")
        let target = EPGRefreshTarget.external(entryID: id)
        let old = Task { try await ctx.actions.syncNow(target, proceed: FormsFixture.allow) }
        #expect(await coordinatorAwaitRunning(ctx.coordinator, target))
        #expect(await ctx.waitForDownloads(1))

        try await ctx.actions.setAddress(
            entryID: id, address: "https://neu.example.test/g.xml", legacyPlaylist: nil, adoptionName: "",
            proceed: FormsFixture.allow
        )
        // Der Folgeabruf der neuen Fassung wartet auf das Ende des alten Laufs; er schließt sich ihm nie an.
        let coordinator = ctx.coordinator
        #expect(await coordinatorWaitUntil { await coordinator.followUpCount(for: target) == 1 })
        #expect(ctx.recorder.downloadCount == 1, "noch läuft nur der alte Abruf")
        latch.openUp()

        #expect(try await old.value == .superseded, "der alte Lauf ist überholt")
        #expect(await ctx.waitForDownloads(2))
        #expect(await ctx.waitForIdle())
        #expect(ctx.recorder.downloads.map(\.host) == ["alt.example.test", "neu.example.test"], "genau ein Abruf der neuen Adresse")
        #expect(try await ctx.world.titles(id).isEmpty == false)
    }
}

struct FormsFailure: Error {}

/// Ein Adressspeicher, dessen `deleteAll` scheitert (Schlüsselbund beim Löschen nicht erreichbar).
struct FailingDeleteAllStore: EPGAddressStoring {
    let base: any EPGAddressStoring

    func save(entryID: UUID, address: String, version: UUID) throws -> UUID {
        try base.save(entryID: entryID, address: address, version: version)
    }
    func load(entryID: UUID, version: UUID) throws -> String { try base.load(entryID: entryID, version: version) }
    func versionState(entryID: UUID, version: UUID) -> EPGAddressVersionState {
        base.versionState(entryID: entryID, version: version)
    }
    func versions(entryID: UUID) throws -> [UUID] { try base.versions(entryID: entryID) }
    func delete(entryID: UUID, version: UUID) throws { try base.delete(entryID: entryID, version: version) }
    func deleteAll(entryID: UUID) throws { throw FormsFailure() }
    func purgeVersions(ofEntries entryIDs: Set<UUID>) throws -> Int { try base.purgeVersions(ofEntries: entryIDs) }
    func markPending(entryID: UUID, version: UUID) throws { try base.markPending(entryID: entryID, version: version) }
    func clearPending(entryID: UUID, version: UUID) throws { try base.clearPending(entryID: entryID, version: version) }
    func pendingWrites() throws -> [(entryID: UUID, version: UUID)] { try base.pendingWrites() }
}
