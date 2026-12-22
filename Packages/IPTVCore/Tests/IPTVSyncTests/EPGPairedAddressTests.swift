import Foundation
import SwiftData
import Testing
import IPTVModels
@testable import IPTVSync

/// Ein Adressspeicher, dessen Lesezugriff für eine Quelle als „nicht lesbar“ auftritt (A-7/B12).
private struct UnreadableVersionStore: EPGAddressStoring, EPGLocalAddressOverwriting {
    let base: EPGAddressStore
    let unreadableEntryID: UUID

    func saveLocal(entryID: UUID, version: UUID, address: String) throws {
        try base.saveLocal(entryID: entryID, version: version, address: address)
    }
    func save(entryID: UUID, address: String, version: UUID) throws -> UUID {
        try base.save(entryID: entryID, address: address, version: version)
    }
    func load(entryID: UUID, version: UUID) throws -> String { try base.load(entryID: entryID, version: version) }
    func versionState(entryID: UUID, version: UUID) -> EPGAddressVersionState {
        entryID == unreadableEntryID ? .unreadable : base.versionState(entryID: entryID, version: version)
    }
    func versions(entryID: UUID) throws -> [UUID] {
        if entryID == unreadableEntryID { throw EPGAddressStoreError.unreadable }
        return try base.versions(entryID: entryID)
    }
    func delete(entryID: UUID, version: UUID) throws { try base.delete(entryID: entryID, version: version) }
    func deleteAll(entryID: UUID) throws { try base.deleteAll(entryID: entryID) }
    func purgeVersions(ofEntries entryIDs: Set<UUID>) throws -> Int { try base.purgeVersions(ofEntries: entryIDs) }
    func markPending(entryID: UUID, version: UUID) throws { try base.markPending(entryID: entryID, version: version) }
    func clearPending(entryID: UUID, version: UUID) throws { try base.clearPending(entryID: entryID, version: version) }
    func pendingWrites() throws -> [(entryID: UUID, version: UUID)] { try base.pendingWrites() }
}

/// B-905 PR 8 (Plan §7.5, A30, B12, §8 Nr. 13): Kopplungs-Empfang für eigene EPG-Quellen auf Apple TV.
@Suite(.timeLimit(.minutes(3))) struct EPGPairedAddressTests {
    private static let pairedAddress = "https://paired.example.test/epg.xml"

    private func insertRemoteOwnSource(
        in container: ModelContainer,
        entryID: UUID = UUID(),
        versionID: UUID = UUID(),
        name: String = "Vom iPhone"
    ) throws -> (entryID: UUID, versionID: UUID) {
        let ctx = ModelContext(container)
        ctx.insert(EPGSourceChange(
            entryID: entryID, kindRaw: EPGChangeKind.create.rawValue, counter: 0,
            createdAt: Date(timeIntervalSince1970: 100), displayName: name,
            addressVersionID: versionID, flag: true, sortIndex: 0
        ))
        try ctx.save()
        return (entryID, versionID)
    }

    private func statusRow(in container: ModelContainer, id: UUID) throws -> CachedSourceMeta? {
        try SourceMetaSelection.selectMetaRow(for: .programme, sourceID: id, in: ModelContext(container))
    }

    // MARK: - Bedarfsermittlung

    @Test func missingLocalTargetsIncludesOnlyConfirmedMissingLiveSources() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let backend = MemoryEPGAddressAccounts()
        let baseStore = EPGAddressStore(backend: backend, allowsLocalOverwrite: true)

        let missing = try insertRemoteOwnSource(in: container, name: "Fehlt")
        let present = try insertRemoteOwnSource(in: container, name: "Vorhanden")
        let unreadable = try insertRemoteOwnSource(in: container, name: "Unlesbar")
        let deleted = try insertRemoteOwnSource(in: container, name: "Gelöscht")

        try baseStore.saveLocal(entryID: present.entryID, version: present.versionID, address: "https://ok.example.test/a.xml")
        let ctx = ModelContext(container)
        ctx.insert(EPGSourceChange(
            entryID: deleted.entryID, kindRaw: EPGChangeKind.delete.rawValue, counter: 1,
            createdAt: Date(timeIntervalSince1970: 101)
        ))
        try ctx.save()

        let store = UnreadableVersionStore(base: baseStore, unreadableEntryID: unreadable.entryID)
        let repo = EPGSourceRepository(modelContainer: container, addressStore: store)
        let targets = try await repo.missingLocalAddressTargets()

        #expect(targets == [EPGPairedAddressTarget(entryID: missing.entryID, expectedVersion: missing.versionID)])
    }

    // MARK: - Happy Path + Folgeabruf

    @Test func pairedWriteStoresLocallyUnderExpectedVersionAndTriggersFollowUpSync() async throws {
        let ctx = try FormsFixture(appleTV: true)
        let remote = try insertRemoteOwnSource(in: ctx.world.container, name: "Kopplung")

        let outcome = try await ctx.actions.savePairedLocalAddress(
            entryID: remote.entryID, expectedVersion: remote.versionID,
            address: Self.pairedAddress, proceed: FormsFixture.allow
        )

        #expect(outcome == .stored)
        #expect(try await ctx.repository.address(entryID: remote.entryID) == Self.pairedAddress)
        let account = EPGAddressAccount.version(entryID: remote.entryID, version: remote.versionID)
        #expect(ctx.world.device.backend.isLocal(account: account) == true, "gerätelokales Konto auf Apple TV")
        #expect(await ctx.waitForDownloads(1))
        #expect(await ctx.waitForIdle())
        #expect(ctx.recorder.downloads.map(\.host) == ["paired.example.test"])
    }

    // MARK: - A30: Bereits lokal vorhanden

    @Test func a30AlreadyPresentDoesNotOverwriteAndStartsNoFollowUpSync() async throws {
        let ctx = try FormsFixture(appleTV: true)
        let remote = try insertRemoteOwnSource(in: ctx.world.container, name: "Schon da")
        let manual = "https://manual.example.test/epg.xml"
        try ctx.world.device.store.saveLocal(entryID: remote.entryID, version: remote.versionID, address: manual)

        let outcome = try await ctx.actions.savePairedLocalAddress(
            entryID: remote.entryID, expectedVersion: remote.versionID,
            address: Self.pairedAddress, proceed: FormsFixture.allow
        )

        #expect(outcome == .alreadyPresent)
        #expect(try await ctx.repository.address(entryID: remote.entryID) == manual, "manuelle Adresse bleibt unverändert")
        #expect(try statusRow(in: ctx.world.container, id: remote.entryID) == nil, "kein unberührter Status-Eintrag angelegt")
        #expect(ctx.recorder.downloadCount == 0)
    }

    @Test func a30ManualWriteDuringBetweenStepsDoesNotOverwriteAndRestoresAttemptID() async throws {
        let ctx = try FormsFixture(appleTV: true)
        let remote = try insertRemoteOwnSource(in: ctx.world.container, name: "Rennen")
        let manual = "https://manual-race.example.test/epg.xml"

        let cache = ChannelCacheRepository.make(modelContainer: ctx.world.container)
        let priorAttempt = UUID()
        let mc = ModelContext(ctx.world.container)
        let meta = CachedSourceMeta(sourceID: remote.entryID, lastRefreshedAt: CachedSourceMeta.neverRefreshed)
        meta.lastProgrammeAttemptID = priorAttempt
        mc.insert(meta)
        try mc.save()

        var change = EPGAddressChange(sources: ctx.repository, cache: cache)
        let store = ctx.world.device.store
        change.betweenSteps = {
            try? store.saveLocal(entryID: remote.entryID, version: remote.versionID, address: manual)
        }

        let outcome = try await change.savePairedLocalAddress(
            entryID: remote.entryID, expectedVersion: remote.versionID, address: Self.pairedAddress
        )

        #expect(outcome == .alreadyPresent)
        #expect(try await ctx.repository.address(entryID: remote.entryID) == manual)
        #expect(try statusRow(in: ctx.world.container, id: remote.entryID)?.lastProgrammeAttemptID == priorAttempt)
    }

    // MARK: - B12: Gelöschte Quelle, Fassungswechsel, Fernlöschung nach dem Schreiben

    @Test func b12DeletedSourceWritesNothingAndReportsUndeliverable() async throws {
        let ctx = try FormsFixture(appleTV: true)
        let remote = try insertRemoteOwnSource(in: ctx.world.container, name: "Weg")
        let mc = ModelContext(ctx.world.container)
        mc.insert(EPGSourceChange(
            entryID: remote.entryID, kindRaw: EPGChangeKind.delete.rawValue, counter: 1,
            createdAt: Date(timeIntervalSince1970: 105)
        ))
        try mc.save()

        let outcome = try await ctx.actions.savePairedLocalAddress(
            entryID: remote.entryID, expectedVersion: remote.versionID,
            address: Self.pairedAddress, proceed: FormsFixture.allow
        )

        #expect(outcome == .undeliverable)
        #expect(try ctx.world.device.versions(of: remote.entryID).isEmpty)
        #expect(try statusRow(in: ctx.world.container, id: remote.entryID) == nil)
        #expect(ctx.recorder.downloadCount == 0)
    }

    @Test func b12ChangedVersionWritesNothingAndReportsUndeliverable() async throws {
        let ctx = try FormsFixture(appleTV: true)
        let remote = try insertRemoteOwnSource(in: ctx.world.container, name: "Neuere Fassung")
        let newerVersion = UUID()
        let mc = ModelContext(ctx.world.container)
        mc.insert(EPGSourceChange(
            entryID: remote.entryID, kindRaw: EPGChangeKind.address.rawValue, counter: 1,
            createdAt: Date(timeIntervalSince1970: 105), addressVersionID: newerVersion
        ))
        try mc.save()

        let outcome = try await ctx.actions.savePairedLocalAddress(
            entryID: remote.entryID, expectedVersion: remote.versionID,
            address: Self.pairedAddress, proceed: FormsFixture.allow
        )

        #expect(outcome == .undeliverable)
        #expect(try ctx.world.device.versions(of: remote.entryID).isEmpty, "weder alte noch neue Fassung geschrieben")
        #expect(ctx.recorder.downloadCount == 0)
    }

    @Test func b12PostWriteRemoteDeleteRemovesJustWrittenKeychainItem() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let remote = try insertRemoteOwnSource(in: container, name: "Fernlöschung")
        let backend = MemoryEPGAddressAccounts()
        let base = EPGAddressStore(backend: backend, allowsLocalOverwrite: true)
        let hooked = HookedLocalStore(base: base, afterSaveLocal: {
            let mc = ModelContext(container)
            mc.insert(EPGSourceChange(
                entryID: remote.entryID, kindRaw: EPGChangeKind.delete.rawValue, counter: 2,
                createdAt: Date(timeIntervalSince1970: 200)
            ))
            try? mc.save()
        })
        let repo = EPGSourceRepository(modelContainer: container, addressStore: hooked)
        let cache = ChannelCacheRepository.make(modelContainer: container)
        let change = EPGAddressChange(sources: repo, cache: cache)

        let outcome = try await change.savePairedLocalAddress(
            entryID: remote.entryID, expectedVersion: remote.versionID, address: Self.pairedAddress
        )

        #expect(outcome == .undeliverable)
        #expect(try base.versions(entryID: remote.entryID).isEmpty, "eben geschriebene Fassung sofort geräumt")
    }

    // MARK: - Unlesbarer Schlüsselbund, Jugendschutz, Plattform, Geschlossener Schalter

    @Test func unreadableKeychainThrowsAndNeverOverwrites() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let remote = try insertRemoteOwnSource(in: container, name: "Unlesbar")
        let base = EPGAddressStore(backend: MemoryEPGAddressAccounts(), allowsLocalOverwrite: true)
        let store = UnreadableVersionStore(base: base, unreadableEntryID: remote.entryID)
        let repo = EPGSourceRepository(modelContainer: container, addressStore: store)
        let change = EPGAddressChange(sources: repo, cache: ChannelCacheRepository.make(modelContainer: container))

        await #expect(throws: EPGAddressStoreError.unreadable) {
            _ = try await change.savePairedLocalAddress(
                entryID: remote.entryID, expectedVersion: remote.versionID, address: Self.pairedAddress
            )
        }
        #expect(try base.versions(entryID: remote.entryID).isEmpty)
    }

    @Test func parentalLockRefusesWriteWithoutSideEffects() async throws {
        let ctx = try FormsFixture(appleTV: true)
        let remote = try insertRemoteOwnSource(in: ctx.world.container, name: "Gesperrt")

        await #expect(throws: EPGSourceActionError.parentalLocked) {
            _ = try await ctx.actions.savePairedLocalAddress(
                entryID: remote.entryID, expectedVersion: remote.versionID,
                address: Self.pairedAddress, proceed: { false }
            )
        }
        #expect(try ctx.world.device.versions(of: remote.entryID).isEmpty)
        #expect(ctx.recorder.downloadCount == 0)
    }

    @Test func nonAppleTVStoreRejectsPairedLocalOverwrite() async throws {
        let ctx = try FormsFixture(appleTV: false)
        let remote = try insertRemoteOwnSource(in: ctx.world.container, name: "iPhone")

        await #expect(throws: EPGAddressStoreError.localOverwriteNotAllowed) {
            _ = try await ctx.actions.savePairedLocalAddress(
                entryID: remote.entryID, expectedVersion: remote.versionID,
                address: Self.pairedAddress, proceed: FormsFixture.allow
            )
        }
    }

    @Test func p315ClosedGateReturnsNoTargetsAndRefusesWrite() async throws {
        let ctx = try FormsFixture(isOffered: false, appleTV: true)
        let remote = try insertRemoteOwnSource(in: ctx.world.container, name: "Schalter zu")

        let targets = try await ctx.actions.missingLocalAddressTargets()
        #expect(targets.isEmpty)

        await #expect(throws: EPGSourceActionError.notOffered) {
            _ = try await ctx.actions.savePairedLocalAddress(
                entryID: remote.entryID, expectedVersion: remote.versionID,
                address: Self.pairedAddress, proceed: FormsFixture.allow
            )
        }
        #expect(try ctx.world.device.versions(of: remote.entryID).isEmpty)
    }
}

private extension EPGPairedAddressTests {
    // MARK: - Reset (§8 Nr. 13), Fassungswechsel nach Schreiben, Zustände vor Sitzungsbeginn

    @Test func resetDuringWaitRefusesWriteAndRestoresAttemptID() async throws {
        let ctx = try FormsFixture(appleTV: true)
        let remote = try insertRemoteOwnSource(in: ctx.world.container, name: "Reset im Warten")
        let priorAttempt = UUID()
        let mc = ModelContext(ctx.world.container)
        let meta = CachedSourceMeta(sourceID: remote.entryID, lastRefreshedAt: CachedSourceMeta.neverRefreshed)
        meta.lastProgrammeAttemptID = priorAttempt
        mc.insert(meta)
        try mc.save()

        let quiesce = ActivityQuiesce()
        let calls = FirstCheckOnly()
        await ActivityQuiesce.$current.withValue(quiesce) {
            await #expect(throws: EPGSourceActionError.interrupted) {
                _ = try await ctx.actions.savePairedLocalAddress(
                    entryID: remote.entryID, expectedVersion: remote.versionID,
                    address: Self.pairedAddress, proceed: {
                        if calls.next() { return true }
                        quiesce.engage()
                        quiesce.release()
                        return true
                    }
                )
            }
        }
        #expect(try ctx.world.device.versions(of: remote.entryID).isEmpty)
        #expect(try statusRow(in: ctx.world.container, id: remote.entryID)?.lastProgrammeAttemptID == priorAttempt)
        #expect(ctx.recorder.downloadCount == 0)
    }

    @Test func resetAfterKeychainWriteCleansUpJustWrittenItem() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let remote = try insertRemoteOwnSource(in: container, name: "Reset nach Schreiben")
        let quiesce = ActivityQuiesce()
        let baseAccounts = MemoryEPGAddressAccounts()
        let resettingAccounts = ResettingAccountBackend(base: baseAccounts, onWrite: { quiesce.engage() })
        let store = EPGAddressStore(backend: resettingAccounts, allowsLocalOverwrite: true)
        let repo = EPGSourceRepository(modelContainer: container, addressStore: store)
        let actions = EPGSourceActions(
            sources: repo, credentials: InMemoryCredentialStore(),
            isAppleTV: true, isOffered: { true }, coordinator: nil
        )

        await ActivityQuiesce.$current.withValue(quiesce) {
            await #expect(throws: ActivityQuiesced.self) {
                _ = try await actions.savePairedLocalAddress(
                    entryID: remote.entryID, expectedVersion: remote.versionID,
                    address: Self.pairedAddress, proceed: FormsFixture.allow
                )
            }
        }
        #expect(try baseAccounts.accounts().isEmpty, "§8 Nr. 13: nach Reset-Sperre sofort geräumt")
    }

    @Test func b12PostWriteVersionChangeAndCleanupFailureReturnUndeliverable() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let remoteA = try insertRemoteOwnSource(in: container, name: "Fassungswechsel nach Schreiben")
        let baseA = EPGAddressStore(backend: MemoryEPGAddressAccounts(), allowsLocalOverwrite: true)
        let hookedVersion = HookedLocalStore(base: baseA, afterSaveLocal: {
            let mc = ModelContext(container)
            mc.insert(EPGSourceChange(
                entryID: remoteA.entryID, kindRaw: EPGChangeKind.address.rawValue, counter: 2,
                createdAt: Date(timeIntervalSince1970: 250), addressVersionID: UUID()
            ))
            try? mc.save()
        })
        let changeA = EPGAddressChange(
            sources: EPGSourceRepository(modelContainer: container, addressStore: hookedVersion),
            cache: ChannelCacheRepository.make(modelContainer: container)
        )
        let outcomeA = try await changeA.savePairedLocalAddress(
            entryID: remoteA.entryID, expectedVersion: remoteA.versionID, address: Self.pairedAddress
        )
        #expect(outcomeA == .undeliverable)
        #expect(try baseA.versions(entryID: remoteA.entryID).isEmpty, "veraltete Fassung nach Schreiben geräumt")

        // Bereinigung scheitert beim Löschen: Ergebnis bleibt sauber `.undeliverable` ohne Absturz.
        let remoteB = try insertRemoteOwnSource(in: container, name: "Räumen scheitert")
        let baseB = EPGAddressStore(backend: MemoryEPGAddressAccounts(), allowsLocalOverwrite: true)
        let hookedFailDelete = HookedLocalStore(base: baseB, afterSaveLocal: {
            let mc = ModelContext(container)
            mc.insert(EPGSourceChange(
                entryID: remoteB.entryID, kindRaw: EPGChangeKind.delete.rawValue, counter: 2,
                createdAt: Date(timeIntervalSince1970: 260)
            ))
            try? mc.save()
        }, deleteFails: true)
        let changeB = EPGAddressChange(
            sources: EPGSourceRepository(modelContainer: container, addressStore: hookedFailDelete),
            cache: ChannelCacheRepository.make(modelContainer: container)
        )
        let outcomeB = try await changeB.savePairedLocalAddress(
            entryID: remoteB.entryID, expectedVersion: remoteB.versionID, address: Self.pairedAddress
        )
        #expect(outcomeB == .undeliverable)
    }

    @Test func targetedLocalAddressStateDistinguishesMissingPresentGoneAndUnreadable() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let base = EPGAddressStore(backend: MemoryEPGAddressAccounts(), allowsLocalOverwrite: true)
        let missing = try insertRemoteOwnSource(in: container, name: "Fehlt")
        let present = try insertRemoteOwnSource(in: container, name: "Da")
        let unreadable = try insertRemoteOwnSource(in: container, name: "Unlesbar")
        let deleted = try insertRemoteOwnSource(in: container, name: "Weg")

        try base.saveLocal(entryID: present.entryID, version: present.versionID, address: "https://ok.example.test/a.xml")
        let ctx = ModelContext(container)
        ctx.insert(EPGSourceChange(
            entryID: deleted.entryID, kindRaw: EPGChangeKind.delete.rawValue, counter: 1,
            createdAt: Date(timeIntervalSince1970: 200)
        ))
        try ctx.save()

        let repo = EPGSourceRepository(
            modelContainer: container,
            addressStore: UnreadableVersionStore(base: base, unreadableEntryID: unreadable.entryID)
        )
        #expect(try await repo.targetedLocalAddressState(entryID: missing.entryID) == .missing(expectedVersion: missing.versionID))
        #expect(try await repo.targetedLocalAddressState(entryID: present.entryID) == .alreadyPresent)
        #expect(try await repo.targetedLocalAddressState(entryID: deleted.entryID) == .gone)
        #expect(try await repo.targetedLocalAddressState(entryID: unreadable.entryID) == .unreadable)
        #expect(try await repo.targetedLocalAddressState(entryID: UUID()) == .gone)
    }
}

private struct ResettingAccountBackend: EPGAddressAccountStoring {
    let base: MemoryEPGAddressAccounts
    let onWrite: @Sendable () -> Void

    func create(account: String, data: Data) throws { try base.create(account: account, data: data) }
    func write(account: String, data: Data, local: Bool) throws {
        try base.write(account: account, data: data, local: local)
        onWrite()
    }
    func read(account: String) throws -> Data { try base.read(account: account) }
    func remove(account: String) throws { try base.remove(account: account) }
    func accounts() throws -> [String] { try base.accounts() }
}
