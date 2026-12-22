import Foundation
import SwiftData
import Testing
import IPTVModels
@testable import IPTVSync

/// B-906 PR A, Plan 9b: Ein Test je Zeile des Eingabe-Alphabets (A Warten am Tor, B im Tor vor dem
/// Beginn, C nach dem Beginn). Die Testnaht `afterStep` setzt die Ereignisse deterministisch, ohne
/// Wartezeiten.

@MainActor final class FunnelPermission { var isOpen = true }

final class FunnelMemoryStore: CredentialStoring, @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [UUID: Data] = [:]
    private var saveFails = false
    private var removalFails = false
    private var unreadable = Set<UUID>()
    private var budget: Int?
    private var saves = 0
    func failSaves(_ fails: Bool) { lock.withLock { saveFails = fails } }
    func failRemovals(_ fails: Bool) { lock.withLock { removalFails = fails } }
    func markUnreadable(_ ref: UUID) { lock.withLock { _ = unreadable.insert(ref) } }
    /// Wie viele weitere Schreibvorgänge gelingen, bevor jeder weitere scheitert (`nil`: unbegrenzt).
    func allowSaves(_ count: Int?) { lock.withLock { budget = count } }
    var saveCount: Int { lock.withLock { saves } }
    func save(credentialRef: UUID, secret: Data) throws {
        try lock.withLock {
            if saveFails { throw StoreFailure() }
            if let remaining = budget {
                guard remaining > 0 else { throw StoreFailure() }
                budget = remaining - 1
            }
            saves += 1
            storage[credentialRef] = secret
        }
    }
    func load(credentialRef: UUID) throws -> Data {
        try lock.withLock {
            guard let data = storage[credentialRef] else { throw KeychainCredentialStoreError.notFound }
            return data
        }
    }
    func peek(credentialRef: UUID) -> CredentialPeek {
        lock.withLock {
            if unreadable.contains(credentialRef) { return .unreadable }
            return storage[credentialRef].map(CredentialPeek.present) ?? .absent
        }
    }
    func delete(credentialRef: UUID) { lock.withLock { _ = storage.removeValue(forKey: credentialRef) } }
    func remove(credentialRef: UUID) -> Bool {
        lock.withLock {
            if removalFails { return false }
            storage.removeValue(forKey: credentialRef)
            return true
        }
    }
    func value(_ ref: UUID) -> Data? { lock.withLock { storage[ref] } }
    var isEmpty: Bool { lock.withLock { storage.isEmpty } }
    struct StoreFailure: Error {}
}

final class FunnelHooks: @unchecked Sendable {
    private let lock = NSLock()
    private var handler: (@Sendable (SourceMutationStep) async -> Void)?
    private var cacheFails = false
    private var cacheEmpty = false
    private var clears = 0
    private var seen: [SourceMutationStep] = []
    func record(_ step: SourceMutationStep) { lock.withLock { seen.append(step) } }
    var steps: [SourceMutationStep] { lock.withLock { seen } }
    func on(_ handler: @escaping @Sendable (SourceMutationStep) async -> Void) { lock.withLock { self.handler = handler } }
    func current() -> (@Sendable (SourceMutationStep) async -> Void)? { lock.withLock { handler } }
    func failCache(_ fails: Bool) { lock.withLock { cacheFails = fails } }
    /// Ein leerer Cache: die Räumung ist ein Nicht-Ereignis (Zeile 24).
    func setCacheEmpty(_ empty: Bool) { lock.withLock { cacheEmpty = empty } }
    /// `true`: Zeilen wurden (nachweislich) gelöscht.
    func recordClear() throws -> Bool {
        try lock.withLock {
            clears += 1
            if cacheFails { throw FunnelMemoryStore.StoreFailure() }
            return !cacheEmpty
        }
    }
    var clearCount: Int { lock.withLock { clears } }
}

final class FunnelFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    func set() { lock.withLock { value = true } }
    var isSet: Bool { lock.withLock { value } }
}

struct FunnelRig {
    let container: ModelContainer
    let repo: SourceRepository
    let store: FunnelMemoryStore
    let permission = FunnelPermission()
    let hooks = FunnelHooks()
    let funnel: SourceMutationFunnel

    init(primary: FunnelMemoryStore = FunnelMemoryStore(), secondary: FunnelMemoryStore? = nil) throws {
        store = primary
        let credentialStore: any CredentialStoring = secondary.map {
            FallbackCredentialStore(primary: primary, secondary: $0)
        } ?? primary
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repo = SourceRepository(modelContainer: container)
        let permission = permission
        let hooks = hooks
        self.container = container
        self.repo = repo
        funnel = SourceMutationFunnel(
            container: container, store: credentialStore, proceed: { permission.isOpen },
            repository: repo,
            cacheClear: { _, proceed in
                // Wie `ChannelCacheRepository.removeAll`: Freigabe im Tor, vor der Mutation.
                if let proceed, await !proceed() { throw ParentalSensitiveRefusal(area: .sourceManagement) }
                return try hooks.recordClear()
            },
            afterStep: { step in
                hooks.record(step)
                await hooks.current()?(step)
            }
        )
    }

    /// Eine Quelle samt Secret.
    func seed(name: String = "Alt", secret: String = "alt", kind: SourceKind = .xtream) async throws -> SourceSnapshot {
        let ref = UUID()
        try store.save(credentialRef: ref, secret: Data(secret.utf8))
        let id = try await repo.add(kind: kind, displayName: name, credentialRef: ref)
        return try #require(try await repo.source(id: id))
    }

    func name(_ id: UUID) async throws -> String? { try await repo.source(id: id)?.displayName }
    func count() async throws -> Int { try await repo.count() }

    /// Sync-Löschung: eine andere Stelle (CloudKit) entfernt die Zeile.
    func removeRowExternally(_ id: UUID) throws {
        let context = ModelContext(container)
        for row in try context.fetch(FetchDescriptor<Source>()) where row.id == id { context.delete(row) }
        try context.save()
    }

    func lock() async { await MainActor.run { permission.isOpen = false } }
    func unlock() async { await MainActor.run { permission.isOpen = true } }
}

@MainActor
@Suite struct SourceMutationFunnelTests {
    func draft(_ name: String = "Neu", secret: String? = "neu", marker: Bool? = nil) -> SourceDraft {
        SourceDraft(kind: .xtream, displayName: name, secret: secret.map { Data($0.utf8) }, epgOverrideExpected: marker)
    }

    // MARK: Zeilen 1–18

    @Test func row01_lockAtTheGateRefusesAndChangesNothing() async throws {
        let rig = try FunnelRig()
        let source = try await rig.seed()
        let ref = try #require(source.credentialRef)
        rig.hooks.on { [rig] step in if step == .gateEntered { await rig.lock() } }
        #expect(await rig.funnel.delete(sourceID: source.id, credentialHint: nil) == .refused)
        #expect(await rig.funnel.update(.init(id: source.id, displayName: "X", secret: Data("x".utf8))) == .refused)
        #expect(await rig.funnel.create(draft()) == .refused)
        #expect(await rig.funnel.replace(staleID: source.id, credentialHint: nil, with: draft()) == .refused(stale: .present))
        #expect(try await rig.name(source.id) == "Alt")
        #expect(rig.store.value(ref) == Data("alt".utf8))
        #expect(try await rig.count() == 1)
        #expect(rig.hooks.clearCount == 0)
    }

    @Test func row02_lockAfterTheBindingStartLetsTheJobFinish() async throws {
        let rig = try FunnelRig()
        let source = try await rig.seed()
        let ref = try #require(source.credentialRef)
        rig.hooks.on { [rig] step in if step == .secretWritten { await rig.lock() } }
        let result = await rig.funnel.update(.init(id: source.id, displayName: "Neu", secret: Data("neu".utf8)))
        guard case .updated = result else { Issue.record("erwartet updated, war \(result)"); return }
        #expect(rig.store.value(ref) == Data("neu".utf8))
        // Auch beim Löschen: Sperre nach dem Zeilenlöschen, Secret und Cache laufen zu Ende.
        await rig.unlock()
        rig.hooks.on { [rig] step in if step == .rowDeleted { await rig.lock() } }
        #expect(await rig.funnel.delete(sourceID: source.id, credentialHint: nil) == .removed)
        #expect(rig.store.value(ref) == nil)
        #expect(rig.hooks.clearCount == 1)
    }

    @Test func row03_rowVanishesBeforeTheBeginOnDeleteReportsAlreadyMissingAfterAFreshCheck() async throws {
        let rig = try FunnelRig()
        let source = try await rig.seed()
        let ref = try #require(source.credentialRef)
        rig.hooks.on { [rig] step in if step == .gateEntered { try? rig.removeRowExternally(source.id) } }
        #expect(await rig.funnel.delete(sourceID: source.id, credentialHint: ref) == .alreadyMissing)
        #expect(rig.store.value(ref) == nil, "Hinweis-Secret wird nach frischer Prüfung aufgeräumt")
        #expect(rig.hooks.clearCount == 1)
    }

    @Test func row04_rowVanishesAndTheSessionLocksRefusesAndKeepsTheSecret() async throws {
        let rig = try FunnelRig()
        let source = try await rig.seed()
        let ref = try #require(source.credentialRef)
        // Variante 1: Sperre schon im Tor, Zeile weg.
        rig.hooks.on { [rig] step in
            if step == .gateEntered { try? rig.removeRowExternally(source.id); await rig.lock() }
        }
        #expect(await rig.funnel.delete(sourceID: source.id, credentialHint: ref) == .refused)
        #expect(rig.store.value(ref) == Data("alt".utf8))
        // Variante 2: Das Repository sieht „weg", die Sperre kommt vor dem Aufräumen.
        await rig.unlock()
        rig.hooks.on { [rig] step in if step == .referenceRead { await rig.lock() } }
        #expect(await rig.funnel.delete(sourceID: source.id, credentialHint: ref) == .refused)
        #expect(rig.store.value(ref) == Data("alt".utf8))
        // Ersetzen: kein Ersatz.
        await rig.unlock()
        rig.hooks.on { [rig] step in if step == .referenceRead { await rig.lock() } }
        #expect(await rig.funnel.replace(staleID: source.id, credentialHint: ref, with: draft()) == .refused(stale: .missing))
        #expect(try await rig.count() == 0)
        #expect(rig.hooks.clearCount == 0)
    }

    @Test func row05_rowVanishesBeforeTheBeginOnUpdateWritesNoSecret() async throws {
        let rig = try FunnelRig()
        let source = try await rig.seed()
        let ref = try #require(source.credentialRef)
        rig.hooks.on { [rig] step in if step == .gateEntered { try? rig.removeRowExternally(source.id) } }
        #expect(await rig.funnel.update(.init(id: source.id, displayName: "X", secret: Data("neu".utf8))) == .sourceMissing)
        #expect(rig.store.value(ref) == Data("alt".utf8), "kein Secret geschrieben")
    }

    @Test func row06_rowVanishesAfterTheSecretRemovesTheSecretAgain() async throws {
        let rig = try FunnelRig()
        let source = try await rig.seed()
        let ref = try #require(source.credentialRef)
        rig.hooks.on { [rig] step in if step == .secretWritten { try? rig.removeRowExternally(source.id) } }
        #expect(await rig.funnel.update(.init(id: source.id, displayName: "X", secret: Data("neu".utf8))) == .sourceMissing)
        #expect(rig.store.value(ref) == nil)
    }

    @Test func row07_rowVanishesOnReplaceStillReplacesAfterAFreshCheck() async throws {
        let rig = try FunnelRig()
        let source = try await rig.seed()
        rig.hooks.on { [rig] step in if step == .gateEntered { try? rig.removeRowExternally(source.id) } }
        let result = await rig.funnel.replace(staleID: source.id, credentialHint: source.credentialRef, with: draft())
        guard case .replaced = result else { Issue.record("erwartet replaced, war \(result)"); return }
        #expect(try await rig.count() == 1)
    }

    @Test func row08_rowDeleteFailureTouchesNeitherSecretNorCacheAndIsRepeatable() async throws {
        let rig = try FunnelRig()
        let source = try await rig.seed()
        let ref = try #require(source.credentialRef)
        await rig.repo.setInjectedFailure(.delete)
        #expect(await rig.funnel.delete(sourceID: source.id, credentialHint: nil) == .failed)
        #expect(await rig.funnel.replace(staleID: source.id, credentialHint: nil, with: draft()) == .deleteFailed)
        #expect(rig.store.value(ref) == Data("alt".utf8))
        #expect(rig.hooks.clearCount == 0)
        #expect(try await rig.count() == 1)
        await rig.repo.setInjectedFailure(nil)
        #expect(await rig.funnel.delete(sourceID: source.id, credentialHint: nil) == .removed)
    }

    @Test func row09_cleanUpFailuresAreBestEffortAndStillRemoved() async throws {
        let rig = try FunnelRig()
        let source = try await rig.seed()
        let ref = try #require(source.credentialRef)
        rig.hooks.failCache(true)
        #expect(await rig.funnel.delete(sourceID: source.id, credentialHint: nil) == .removed)
        #expect(rig.store.value(ref) == nil)
        #expect(rig.hooks.clearCount == 1)
    }

    // MARK: - B-905 PR 7c: Alt-EPG-Update gegen aktuellen Stand im Tor

    @Test func legacyEPGOverridePreservesCurrentPlaylistURLAndUpdatesOverride() async throws {
        let rig = try FunnelRig()
        let source = try await rig.seed(kind: .m3uURL)
        let ref = try #require(source.credentialRef)
        let currentSecret = try #require(
            M3UCredentialPayload.secretData(
                playlistURL: "https://tv.example/aktuell.m3u",
                epgOverrideURL: "https://epg.example/alt.xml"
            )
        )
        try rig.store.save(credentialRef: ref, secret: currentSecret)

        let result = await rig.funnel.updateLegacyEPGOverride(
            id: source.id,
            newOverrideURL: "https://epg.example/neu.xml",
            epgSourcesOffered: true
        )
        guard case .updated = result else { Issue.record("erwartet updated, war \(result)"); return }
        let stored = try #require(rig.store.value(ref))
        let decoded = try ProviderAccess.m3uPayload(secret: stored)
        #expect(decoded.playlistURL == "https://tv.example/aktuell.m3u")
        #expect(decoded.epgOverrideURL == "https://epg.example/neu.xml")
    }

    @Test func legacyEPGOverrideRejectsWhenOverrideWasRemovedOrMarkerArrived() async throws {
        let rig = try FunnelRig()
        let source = try await rig.seed(kind: .m3uURL)
        let ref = try #require(source.credentialRef)

        // Fall 1: Altadresse wurde zwischenzeitlich entfernt — offener Schalter darf sie nicht wiederherstellen.
        let withoutOverride = try #require(
            M3UCredentialPayload.secretData(playlistURL: "https://tv.example/neu.m3u", epgOverrideURL: "")
        )
        try rig.store.save(credentialRef: ref, secret: withoutOverride)
        let removedResult = await rig.funnel.updateLegacyEPGOverride(
            id: source.id, newOverrideURL: "https://epg.example/wieder.xml", epgSourcesOffered: true
        )
        #expect(removedResult == .failed)
        let storedAfterRemoved = try ProviderAccess.m3uPayload(secret: try #require(rig.store.value(ref)))
        #expect(storedAfterRemoved.playlistURL == "https://tv.example/neu.m3u")
        #expect(storedAfterRemoved.epgOverrideURL == nil || storedAfterRemoved.epgOverrideURL?.isEmpty == true)

        // Fall 2: Synchronisierter Marker kam hinzu — offener Schalter lehnt Schreiben ab.
        let withOverride = try #require(
            M3UCredentialPayload.secretData(
                playlistURL: "https://tv.example/neu.m3u", epgOverrideURL: "https://epg.example/alt.xml"
            )
        )
        try rig.store.save(credentialRef: ref, secret: withOverride)
        _ = try await rig.repo.applyEdit(id: source.id, displayName: nil, epgOverrideExpected: true)
        let markerResult = await rig.funnel.updateLegacyEPGOverride(
            id: source.id, newOverrideURL: "https://epg.example/andere.xml", epgSourcesOffered: true
        )
        #expect(markerResult == .failed)
        let storedAfterMarker = try ProviderAccess.m3uPayload(secret: try #require(rig.store.value(ref)))
        #expect(storedAfterMarker.epgOverrideURL == "https://epg.example/alt.xml")
    }

    @Test func legacyEPGOverrideRespectsParentalLockAndClosedGate() async throws {
        let rig = try FunnelRig()
        let source = try await rig.seed(kind: .m3uURL)
        let ref = try #require(source.credentialRef)
        let withoutOverride = try #require(
            M3UCredentialPayload.secretData(playlistURL: "https://tv.example/list.m3u", epgOverrideURL: "")
        )
        try rig.store.save(credentialRef: ref, secret: withoutOverride)

        // Gesperrte Sitzung: verweigert vor dem Schreiben.
        await rig.lock()
        let lockedResult = await rig.funnel.updateLegacyEPGOverride(
            id: source.id, newOverrideURL: "https://epg.example/neu.xml", epgSourcesOffered: false
        )
        #expect(lockedResult == .refused)

        // Geschlossener Schalter bei offener Sitzung: Neuanlage bleibt wie in der Basis erlaubt.
        await rig.unlock()
        let closedResult = await rig.funnel.updateLegacyEPGOverride(
            id: source.id, newOverrideURL: "https://epg.example/neu.xml", epgSourcesOffered: false
        )
        guard case .updated = closedResult else { Issue.record("erwartet updated, war \(closedResult)"); return }
        let decoded = try ProviderAccess.m3uPayload(secret: try #require(rig.store.value(ref)))
        #expect(decoded.playlistURL == "https://tv.example/list.m3u")
        #expect(decoded.epgOverrideURL == "https://epg.example/neu.xml")
    }

    @Test func legacyEPGOverrideRejectsMarkerDeletionOrRefSwapAtReferenceRead() async throws {
        let initialSecret = try #require(
            M3UCredentialPayload.secretData(
                playlistURL: "https://tv.example/list.m3u", epgOverrideURL: "https://epg.example/alt.xml"
            )
        )

        // Fall A: Marker trifft nach `.referenceRead` ein — Schlüsselbund bleibt bytegleich.
        do {
            let rig = try FunnelRig()
            let source = try await rig.seed(kind: .m3uURL)
            let ref = try #require(source.credentialRef)
            try rig.store.save(credentialRef: ref, secret: initialSecret)
            rig.hooks.on { [rig] step in
                if step == .referenceRead {
                    _ = try? await rig.repo.applyEdit(id: source.id, displayName: nil, epgOverrideExpected: true)
                }
            }
            let result = await rig.funnel.updateLegacyEPGOverride(
                id: source.id, newOverrideURL: "https://epg.example/neu.xml", epgSourcesOffered: true
            )
            #expect(result == .failed)
            #expect(rig.store.value(ref) == initialSecret)
        }

        // Fall B: Zeile verschwindet nach `.referenceRead` — Schlüsselbund bleibt bytegleich.
        do {
            let rig = try FunnelRig()
            let source = try await rig.seed(kind: .m3uURL)
            let ref = try #require(source.credentialRef)
            try rig.store.save(credentialRef: ref, secret: initialSecret)
            rig.hooks.on { [rig] step in
                if step == .referenceRead { try? rig.removeRowExternally(source.id) }
            }
            let result = await rig.funnel.updateLegacyEPGOverride(
                id: source.id, newOverrideURL: "https://epg.example/neu.xml", epgSourcesOffered: true
            )
            #expect(result == .failed)
            #expect(rig.store.value(ref) == initialSecret)
        }

        // Fall C: Referenz der Zeile wird nach `.referenceRead` ausgetauscht — Schlüsselbund bleibt bytegleich.
        do {
            let rig = try FunnelRig()
            let source = try await rig.seed(kind: .m3uURL)
            let ref = try #require(source.credentialRef)
            try rig.store.save(credentialRef: ref, secret: initialSecret)
            rig.hooks.on { [rig] step in
                if step == .referenceRead {
                    let ctx = ModelContext(rig.container)
                    let targetID = source.id
                    if let row = try? ctx.fetch(FetchDescriptor<Source>(predicate: #Predicate { $0.id == targetID })).first {
                        row.credentialRef = UUID()
                        try? ctx.save()
                    }
                }
            }
            let result = await rig.funnel.updateLegacyEPGOverride(
                id: source.id, newOverrideURL: "https://epg.example/neu.xml", epgSourcesOffered: true
            )
            #expect(result == .failed)
            #expect(rig.store.value(ref) == initialSecret)
        }
    }

    @Test func legacyEPGOverrideRollsBackWhenMarkerArrivesOrRowVanishesAfterSecretWrite() async throws {
        let initialSecret = try #require(
            M3UCredentialPayload.secretData(
                playlistURL: "https://tv.example/list.m3u", epgOverrideURL: "https://epg.example/alt.xml"
            )
        )

        // Fall A: Marker trifft nach `.secretWritten` ein — Rollback stellt `initialSecret` bytegleich wieder her.
        do {
            let rig = try FunnelRig()
            let source = try await rig.seed(kind: .m3uURL)
            let ref = try #require(source.credentialRef)
            try rig.store.save(credentialRef: ref, secret: initialSecret)
            rig.hooks.on { [rig] step in
                if step == .secretWritten {
                    _ = try? await rig.repo.applyEdit(id: source.id, displayName: nil, epgOverrideExpected: true)
                }
            }
            let result = await rig.funnel.updateLegacyEPGOverride(
                id: source.id, newOverrideURL: "", epgSourcesOffered: true
            )
            #expect(result == .failed)
            #expect(rig.store.value(ref) == initialSecret)
        }

        // Fall B: Zeile verschwindet nach `.secretWritten` — Rollback stellt `initialSecret` bytegleich wieder her.
        do {
            let rig = try FunnelRig()
            let source = try await rig.seed(kind: .m3uURL)
            let ref = try #require(source.credentialRef)
            try rig.store.save(credentialRef: ref, secret: initialSecret)
            rig.hooks.on { [rig] step in
                if step == .secretWritten { try? rig.removeRowExternally(source.id) }
            }
            let result = await rig.funnel.updateLegacyEPGOverride(
                id: source.id, newOverrideURL: "https://epg.example/neu.xml", epgSourcesOffered: true
            )
            #expect(result == .failed)
            #expect(rig.store.value(ref) == initialSecret)
        }

        // Fall C: Zweite Quelle mit eigener ID teilt sich nach `.secretWritten` dieselbe Referenz —
        // Quelle A bleibt unverändert, Auftrag lehnt ab und rollt das Secret bytegleich zurück.
        do {
            let rig = try FunnelRig()
            let source = try await rig.seed(kind: .m3uURL)
            let ref = try #require(source.credentialRef)
            try rig.store.save(credentialRef: ref, secret: initialSecret)
            rig.hooks.on { [rig] step in
                if step == .secretWritten {
                    let ctx = ModelContext(rig.container)
                    ctx.insert(Source(kind: .m3uURL, displayName: "Zweite Quelle", credentialRef: ref))
                    try? ctx.save()
                }
            }
            let result = await rig.funnel.updateLegacyEPGOverride(
                id: source.id, newOverrideURL: "https://epg.example/neu.xml", epgSourcesOffered: true
            )
            #expect(result == .failed)
            #expect(rig.store.value(ref) == initialSecret)
        }

        // Fall D: Referenz von Quelle A wird nach `.secretWritten` ausgetauscht —
        // Auftrag lehnt ab und rollt das Secret unter der bisherigen Referenz bytegleich zurück.
        do {
            let rig = try FunnelRig()
            let source = try await rig.seed(kind: .m3uURL)
            let ref = try #require(source.credentialRef)
            try rig.store.save(credentialRef: ref, secret: initialSecret)
            rig.hooks.on { [rig] step in
                if step == .secretWritten {
                    let ctx = ModelContext(rig.container)
                    let targetID = source.id
                    if let row = try? ctx.fetch(FetchDescriptor<Source>(predicate: #Predicate { $0.id == targetID })).first {
                        row.credentialRef = UUID()
                        try? ctx.save()
                    }
                }
            }
            let result = await rig.funnel.updateLegacyEPGOverride(
                id: source.id, newOverrideURL: "https://epg.example/neu.xml", epgSourcesOffered: true
            )
            #expect(result == .failed)
            #expect(rig.store.value(ref) == initialSecret)
        }
    }
}
