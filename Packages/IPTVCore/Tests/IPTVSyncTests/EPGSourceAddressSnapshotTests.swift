import Foundation
import SwiftData
import Testing
import IPTVModels
@testable import IPTVSync

/// Ein Zugangsspeicher, dessen Einträge sich nicht lesen lassen (gesperrter Schlüsselbund).
private final class UnreadableCredentialStore: CredentialStoring, @unchecked Sendable {
    func save(credentialRef: UUID, secret: Data) throws {}
    func load(credentialRef: UUID) throws -> Data { throw KeychainCredentialStoreError.notFound }
    func delete(credentialRef: UUID) {}
    func peek(credentialRef: UUID) -> CredentialPeek { .unreadable }
}

/// B-905 PR 6a, Plan §24.3/§24.15 A-7: `EPGSourceRepository.addressSnapshot` — nur Rohfakten, nie eine Adresse,
/// Lesefehler sind nie „fehlt“, der Altfeld-Befund hängt an der gelesenen Zugangsdatenreferenz.
@Suite struct EPGSourceAddressSnapshotTests {
    private static let secretMarker = "geheim"

    @Test func theSnapshotCarriesVersionsAndTheLegacyFindingButNeverAnAddress() async throws {
        let fx = try AdoptionFixture()
        let own = try await fx.device.repository.create(name: "Eigene", address: "https://own.example.test/guide.xml?token=\(Self.secretMarker)")
        let snapshot = try await fx.device.repository.addressSnapshot(credentials: fx.credentials)

        #expect(snapshot.localVersions[own]?.count == 1)
        #expect(snapshot.unreadableEntries.isEmpty)
        #expect(snapshot.legacy == [fx.playlist.id: .init(credentialRef: fx.playlist.credentialRef, isPresent: true)])
        let text = String(describing: snapshot)
        #expect(!text.contains(Self.secretMarker) && !text.contains("example.test"), "Der Schnappschuss trägt nie eine Adresse")
        // Der Leser stellt dasselbe fest wie die Liste: lokal.
        let state = try await listState(fx, snapshot: snapshot)
        #expect(state.ownRows.first { $0.id == own }?.address == .local)
        #expect(state.ownRows.first { $0.kind == .legacy }?.address == .local)
    }

    @Test func aLegacyFieldWithoutAnAddressOnThisDeviceIsMissing() async throws {
        let fx = try AdoptionFixture(address: nil)
        let snapshot = try await fx.device.repository.addressSnapshot(credentials: fx.credentials)
        #expect(snapshot.legacy[fx.playlist.id]?.isPresent == false)
        let state = try await listState(fx, snapshot: snapshot)
        #expect(state.ownRows.first { $0.kind == .legacy }?.address == .missing)
    }

    @Test func anUnreadableKeychainNeverClaimsAMissingAddress() async throws {
        let fx = try AdoptionFixture()
        let own = try await fx.device.repository.create(name: "Eigene", address: "https://own.example.test/guide.xml")

        // Aufzählung der Konten scheitert: Die Quelle ist „unlesbar“, nicht „ohne Fassung“.
        fx.device.backend.setFailAccounts(true)
        let blind = try await fx.device.repository.addressSnapshot(credentials: UnreadableCredentialStore())
        #expect(blind.unreadableEntries == [own])
        #expect(blind.localVersions[own] == nil)
        #expect(blind.legacy.isEmpty, "Ein nicht lesbares Altfeld hat keinen Befund")
        let state = try await listState(fx, snapshot: blind)
        #expect(state.ownRows.map(\.address) == [.unknown, .unknown], "Weder fehlt die Quelle noch das Altfeld")
        #expect(state.ownRows.allSatisfy { EPGSourceRowStatus.resolve(row: $0, run: nil)?.phase != .addressMissing })

        // Wieder lesbar: Das Urteil kommt mit der nächsten Lesung.
        fx.device.backend.setFailAccounts(false)
        let healed = try await fx.device.repository.addressSnapshot(credentials: fx.credentials)
        #expect(healed.unreadableEntries.isEmpty)
        #expect(try await listState(fx, snapshot: healed).ownRows.map(\.address) == [.local, .local])
    }

    @Test func theLegacyFindingIsBoundToTheReadCredentialRef() async throws {
        let fx = try AdoptionFixture(address: nil)
        let snapshot = try await fx.device.repository.addressSnapshot(credentials: fx.credentials)
        #expect(snapshot.legacy[fx.playlist.id]?.credentialRef == fx.playlist.credentialRef)
        // Die Zeile trägt später eine andere Referenz (Wiederherstellung, anderes Gerät): unbekannt bis zur Neulesung.
        let context = ModelContext(fx.container)
        let id = fx.playlist.id
        for source in try context.fetch(FetchDescriptor<Source>(predicate: #Predicate { $0.id == id })) {
            source.credentialRef = UUID()
        }
        try context.save()
        let state = try await listState(fx, snapshot: snapshot)
        #expect(state.ownRows.first { $0.kind == .legacy }?.address == .unknown)
        let reread = try await fx.device.repository.addressSnapshot(credentials: fx.credentials)
        #expect(try await listState(fx, snapshot: reread).ownRows.first { $0.kind == .legacy }?.address == .missing)
    }

    @Test func anAdoptedFieldMovesFromTheLegacyFindingToTheVersions() async throws {
        let fx = try AdoptionFixture()
        try await fx.adoption.adopt(playlist: fx.playlist, action: .rename("Mein Guide"))
        let snapshot = try await fx.device.repository.addressSnapshot(credentials: fx.credentials)
        #expect(snapshot.legacy.isEmpty, "Übernommen: kein Altfeld-Befund mehr")
        #expect(snapshot.localVersions[fx.entryID]?.isEmpty == false)
        let state = try await listState(fx, snapshot: snapshot)
        #expect(state.ownRows.map(\.id) == [fx.entryID])
        #expect(state.ownRows.first?.kind == .own)
        #expect(state.ownRows.first?.address == .local)
    }

    @Test func aDeletedSourceHasNoEntryInTheSnapshot() async throws {
        let fx = try AdoptionFixture(marker: false)
        let own = try await fx.device.repository.create(name: "Weg", address: "https://own.example.test/guide.xml")
        try await fx.device.repository.delete(entryID: own)
        let snapshot = try await fx.device.repository.addressSnapshot(credentials: fx.credentials)
        #expect(snapshot.localVersions[own] == nil)
        #expect(snapshot.legacy.isEmpty)
    }

    @Test func theSnapshotWritesNothing() async throws {
        let fx = try AdoptionFixture()
        _ = try await fx.device.repository.create(name: "Eigene", address: "https://own.example.test/guide.xml")
        let rowsBefore = try await fx.rows()
        let accountsBefore = fx.device.backend.snapshot()
        let payloadBefore = try fx.payloadBytes()
        _ = try await fx.device.repository.addressSnapshot(credentials: fx.credentials)
        #expect(Set(try await fx.rows()) == Set(rowsBefore))
        #expect(fx.device.backend.snapshot() == accountsBefore)
        #expect(try fx.payloadBytes() == payloadBefore)
    }

    // MARK: - Hilfen

    /// Die Liste aus dem echten Container dieses Geräts, wie die Oberfläche sie aus `@Query` bildet.
    private func listState(_ fx: AdoptionFixture, snapshot: EPGSourceAddressSnapshot) async throws -> EPGSourceListState {
        let context = ModelContext(fx.container)
        return EPGSourceListState.build(
            sources: try context.fetch(FetchDescriptor<Source>()),
            changes: try context.fetch(FetchDescriptor<EPGSourceChange>()),
            metas: try context.fetch(FetchDescriptor<CachedSourceMeta>()),
            addresses: snapshot
        )
    }
}
