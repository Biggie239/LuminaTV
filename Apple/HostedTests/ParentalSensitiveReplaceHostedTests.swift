import Foundation
import SwiftData
import Testing
import IPTVModels
import IPTVSync
@testable import IPTVPlayer_iOS

/// B-906 PR A (Plan 9b): Der Quellen-Schreibtrichter über die App-Fabrik mit echtem `ParentalControlModel`:
/// Die Sitzung sperrt zwischen Tippen (Trichter geholt) und Start des Auftrags. Dazu Typwechsel und
/// „Als aktive Quelle verwenden" (Fortsetzung von `ParentalSensitiveWriteJobsHostedTests`).
extension ParentalSensitiveWriteJobsHostedTests {
    /// Schlüsselbund, der nur das Speichern verweigert (das Neuanlegen scheitert nach dem Löschen).
    final class SaveFailingStore: CredentialStoring, @unchecked Sendable {
        private var storage: [UUID: Data] = [:]
        func seed(_ ref: UUID, _ data: Data) { storage[ref] = data }
        func save(credentialRef: UUID, secret: Data) throws { throw KeychainCredentialStoreError.notFound }
        func load(credentialRef: UUID) throws -> Data {
            guard let data = storage[credentialRef] else { throw KeychainCredentialStoreError.notFound }
            return data
        }
        func delete(credentialRef: UUID) { storage.removeValue(forKey: credentialRef) }
        var isEmpty: Bool { storage.isEmpty }
    }

    func seededSource(
        _ container: ModelContainer, store: MemoryCredentialStore, kind: SourceKind = .xtream, name: String = "Alt"
    ) async throws -> SourceSnapshot {
        let ref = UUID()
        try store.save(credentialRef: ref, secret: Data("alt".utf8))
        let repository = SourceRepository.make(modelContainer: container)
        let id = try await repository.add(kind: kind, displayName: name, credentialRef: ref)
        return try #require(try await repository.source(id: id))
    }

    /// Sperre nach dem Tippen (Trichter geholt), vor dem Start des Auftrags.
    func funnelThenRelock(_ container: ModelContainer, store: any CredentialStoring) async -> SourceMutationFunnel {
        let model = await pinModel(open: true)
        let funnel = SourceWriteJobs.funnel(parental: model, container: container, store: store)
        model.relock()
        return funnel
    }

    func openFunnel(_ container: ModelContainer, store: any CredentialStoring) async -> SourceMutationFunnel {
        SourceWriteJobs.funnel(parental: await pinModel(open: true), container: container, store: store)
    }

    // MARK: - Anlegen, Ändern, Löschen

    @Test func createSourceCreatesNothingWhenTheSessionLockedBeforeTheJobStarted() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let store = MemoryCredentialStore()
        let funnel = await funnelThenRelock(container, store: store)
        let result = await funnel.create(SourceDraft(kind: .xtream, displayName: "Neu", secret: Data("x".utf8)))
        #expect(result == .refused)
        #expect(try await SourceRepository.make(modelContainer: container).count() == 0)
        #expect(store.isEmpty)
    }

    @Test func createSourceWorksWithAnOpenSession() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let store = MemoryCredentialStore()
        let result = await openFunnel(container, store: store)
            .create(SourceDraft(kind: .xtream, displayName: "Neu", secret: Data("x".utf8)))
        guard case .created(let snapshot) = result else { Issue.record("erwartet created, war \(result)"); return }
        #expect(snapshot.displayName == "Neu")
        #expect(store.value(try #require(snapshot.credentialRef)) == Data("x".utf8))
    }

    @Test func updateSourceLeavesNameAndSecretWhenLockedBeforeTheFirstMutation() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let store = MemoryCredentialStore()
        let source = try await seededSource(container, store: store)
        let ref = try #require(source.credentialRef)
        let funnel = await funnelThenRelock(container, store: store)
        #expect(await funnel.update(.init(id: source.id, displayName: "Neu", secret: Data("neu".utf8))) == .refused)
        #expect(store.value(ref) == Data("alt".utf8))
        #expect(try await SourceRepository.make(modelContainer: container).source(id: source.id)?.displayName == "Alt")
    }

    @Test func updateSourceWritesWithAnOpenSession() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let store = MemoryCredentialStore()
        let source = try await seededSource(container, store: store)
        let ref = try #require(source.credentialRef)
        let result = await openFunnel(container, store: store)
            .update(.init(id: source.id, displayName: "Neu", secret: Data("neu".utf8)))
        guard case .updated = result else { Issue.record("erwartet updated, war \(result)"); return }
        #expect(store.value(ref) == Data("neu".utf8))
        #expect(try await SourceRepository.make(modelContainer: container).source(id: source.id)?.displayName == "Neu")
    }

    @Test func updateSecretLeavesTheSecretWhenLockedBeforeTheFirstMutation() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let store = MemoryCredentialStore()
        let source = try await seededSource(container, store: store)
        let ref = try #require(source.credentialRef)
        let funnel = await funnelThenRelock(container, store: store)
        #expect(await funnel.update(.init(id: source.id, displayName: nil, secret: Data("neu".utf8))) == .refused)
        #expect(store.value(ref) == Data("alt".utf8))
        guard case .updated = await openFunnel(container, store: store)
            .update(.init(id: source.id, displayName: nil, secret: Data("neu".utf8))) else {
            Issue.record("erwartet updated"); return
        }
        #expect(store.value(ref) == Data("neu".utf8))
    }

    @Test func updateOfAMissingSourceWritesNoSecretAndReportsSourceMissing() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let store = MemoryCredentialStore()
        let result = await openFunnel(container, store: store)
            .update(.init(id: UUID(), displayName: "X", secret: Data("neu".utf8)))
        #expect(result == .sourceMissing)
        #expect(store.isEmpty, "Kein verwaistes Secret für eine nicht existierende Quelle")
    }

    @Test func deletionIsRefusedForALockedSessionAndRunsForAnOpenOne() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let store = MemoryCredentialStore()
        let source = try await seededSource(container, store: store)
        let ref = try #require(source.credentialRef)
        let funnel = await funnelThenRelock(container, store: store)
        #expect(await funnel.delete(sourceID: source.id, credentialHint: ref) == .refused)
        #expect(store.value(ref) == Data("alt".utf8))
        #expect(await openFunnel(container, store: store).delete(sourceID: source.id, credentialHint: ref) == .removed)
        #expect(store.value(ref) == nil)
        #expect(try await SourceRepository.make(modelContainer: container).count() == 0)
    }

    @Test func deletionOfAMissingRowWithALockedSessionLeavesTheHintedSecret() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let store = MemoryCredentialStore()
        let ref = UUID()
        try store.save(credentialRef: ref, secret: Data("alt".utf8))
        let funnel = await funnelThenRelock(container, store: store)
        #expect(await funnel.delete(sourceID: UUID(), credentialHint: ref) == .refused)
        #expect(store.value(ref) == Data("alt".utf8))
    }

    // MARK: - Typwechsel

    @Test func aFailedReplaceReportsThatTheStaleSourceIsGoneAndLeavesNoOrphanSecret() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let store = SaveFailingStore()
        let ref = UUID()
        store.seed(ref, Data("alt".utf8))
        let repository = SourceRepository.make(modelContainer: container)
        let id = try await repository.add(kind: .m3uURL, displayName: "Alt", credentialRef: ref)
        let result = await openFunnel(container, store: store).replace(
            staleID: id, credentialHint: ref,
            with: SourceDraft(kind: .xtream, displayName: "Neu", secret: Data("x".utf8))
        )
        #expect(result == .createFailed, "Alt bestätigt weg, nichts angelegt: der Verweis wird geleert")
        #expect(try await repository.source(id: id) == nil)
        #expect(try await repository.count() == 0, "Keine Quelle für ein verwaistes Secret")
        #expect(store.isEmpty, "Kein Secret für eine nicht existierende Quelle")
    }

    @Test func aRefusedReplaceReportsThatTheStaleSourceIsStillThere() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let store = MemoryCredentialStore()
        let stale = try await seededSource(container, store: store, kind: .m3uURL)
        let funnel = await funnelThenRelock(container, store: store)
        let result = await funnel.replace(
            staleID: stale.id, credentialHint: stale.credentialRef,
            with: SourceDraft(kind: .xtream, displayName: "Neu", secret: Data("x".utf8))
        )
        #expect(result == .refused(stale: .present))
        #expect(try await SourceRepository.make(modelContainer: container).source(id: stale.id) != nil)
    }

    @Test func replaceSourceKeepsTheOldSourceWhenLockedAfterAFailedImport() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let store = MemoryCredentialStore()
        let stale = try await seededSource(container, store: store, kind: .m3uURL)
        let ref = try #require(stale.credentialRef)
        let funnel = await funnelThenRelock(container, store: store)
        let result = await funnel.replace(
            staleID: stale.id, credentialHint: ref,
            with: SourceDraft(kind: .xtream, displayName: "Neu", secret: Data("x".utf8))
        )
        #expect(result == .refused(stale: .present))
        let repository = SourceRepository.make(modelContainer: container)
        #expect(try await repository.source(id: stale.id)?.displayName == "Alt")
        #expect(try await repository.count() == 1)
        #expect(store.value(ref) == Data("alt".utf8))
    }

    @Test func replaceSourceDeletesAndCreatesWithAnOpenSession() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let store = MemoryCredentialStore()
        let stale = try await seededSource(container, store: store, kind: .m3uURL)
        let result = await openFunnel(container, store: store).replace(
            staleID: stale.id, credentialHint: stale.credentialRef,
            with: SourceDraft(kind: .xtream, displayName: "Neu", secret: Data("x".utf8))
        )
        guard case .replaced(let created) = result else { Issue.record("erwartet replaced, war \(result)"); return }
        let repository = SourceRepository.make(modelContainer: container)
        #expect(try await repository.source(id: stale.id) == nil)
        #expect(created.kind == .xtream)
        #expect(try await repository.count() == 1)
    }

    @Test func replacingAnAlreadyMissingStaleRowStillCreatesAfterAFreshCheck() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let store = MemoryCredentialStore()
        let result = await openFunnel(container, store: store).replace(
            staleID: UUID(), credentialHint: UUID(),
            with: SourceDraft(kind: .xtream, displayName: "Neu", secret: Data("x".utf8))
        )
        guard case .replaced = result else { Issue.record("erwartet replaced, war \(result)"); return }
        #expect(try await SourceRepository.make(modelContainer: container).count() == 1)
    }

    // MARK: - Aktive Quelle nach dem Import (Q12, beide Ergebnisaktionen)

    @Test func commitAfterImportChangesTheActiveSourceOnlyWithAValidToken() async throws {
        let defaults = UserDefaults.standard
        let previous = ActiveSourceStore.storedID(defaults)
        defer { ActiveSourceStore.setStoredID(previous, defaults) }
        let original = UUID()
        let imported = UUID()
        let coordinator = SourceSwitchCoordinator.shared
        let locked = await pinModel(open: true)
        locked.relock() // Klick, dann Sperre: die frische Berechtigung gibt es nicht mehr
        ActiveSourceStore.setStoredID(original, defaults)
        #expect(locked.authorization(for: .sourceManagement) == nil)
        // Eine fremde Bereichs-Berechtigung (Reset) oder der Sondereinstieg tragen den Wechsel nicht.
        for token in [
            try #require(openModel().authorization(for: .appReset)), .forgottenPINLocalReset,
        ] {
            coordinator.commitAfterImport(authorization: token, sourceID: imported)
            #expect(ActiveSourceStore.storedID(defaults) == original)
        }
        // Positivfall: offene Sitzung, frische Berechtigung beim Klick.
        let open = await pinModel(open: true)
        coordinator.commitAfterImport(
            authorization: try #require(open.authorization(for: .sourceManagement)), sourceID: imported
        )
        #expect(ActiveSourceStore.storedID(defaults) == imported)
        // Der automatische Erstquellenabgleich hat seinen eigenen, benannten Systempfad.
        ActiveSourceStore.setStoredID(original, defaults)
        coordinator.commitAfterImport(authorization: .system(.firstSourceReconciliation), sourceID: imported)
        #expect(ActiveSourceStore.storedID(defaults) == imported)
    }
}
