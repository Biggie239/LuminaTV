import Testing
import Foundation
import IPTVModels
@testable import IPTVSync

@Suite struct AddSourceServiceTests {
    @Test func addSourceWithSecretStoresCredentialAndSource() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repository = SourceRepository.make(modelContainer: container)
        let store = InMemoryCredentialStore()
        let service = AddSourceService(repository: repository, store: store)

        let sourceID = try await service.addSource(
            kind: .xtream,
            displayName: "Mein Anbieter",
            secret: Data("srv|user|pass".utf8)
        )

        #expect(try await repository.count() == 1)

        let source = try #require(try await repository.source(id: sourceID))
        let credentialRef = try #require(source.credentialRef)
        #expect(store.value(for: credentialRef) == Data("srv|user|pass".utf8))
    }

    @Test func addSourceM3UWithSecretStoresCredentialAndSource() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repository = SourceRepository.make(modelContainer: container)
        let store = InMemoryCredentialStore()
        let service = AddSourceService(repository: repository, store: store)
        let url = "https://example.com/playlist.m3u"

        let sourceID = try await service.addSource(
            kind: .m3uURL,
            displayName: "Playlist",
            secret: Data(url.utf8)
        )

        #expect(try await repository.count() == 1)

        let source = try #require(try await repository.source(id: sourceID))
        let credentialRef = try #require(source.credentialRef)
        #expect(store.value(for: credentialRef) == Data(url.utf8))
    }

    @Test func addSourceWithoutSecretLeavesCredentialRefNil() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repository = SourceRepository.make(modelContainer: container)
        let store = InMemoryCredentialStore()
        let service = AddSourceService(repository: repository, store: store)

        let sourceID = try await service.addSource(kind: .m3uURL, displayName: "Ohne Secret", secret: nil)

        let source = try #require(try await repository.source(id: sourceID))
        #expect(source.credentialRef == nil)
        #expect(store.count == 0)
    }

    @Test func addSourceWithEmptyDisplayNameThrows() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repository = SourceRepository.make(modelContainer: container)
        let store = InMemoryCredentialStore()
        let service = AddSourceService(repository: repository, store: store)

        await #expect(throws: AddSourceServiceError.self) {
            _ = try await service.addSource(kind: .m3uURL, displayName: "   ", secret: nil)
        }

        #expect(try await repository.count() == 0)
        #expect(store.count == 0)
    }

    // B-705: `updateSecretOverwritesExistingRefAndLoadSecretReturnsNewValue` stand hier hinter
    // `.enabled(if: KeychainCredentialStore.supportsUnitTesting)` und lief deshalb nie — ein
    // Paket-Testbündel hat keine Keychain-Berechtigung. Er liegt jetzt in
    // `Apple/Tests/KeychainCredentialStoreHostedTests.swift`, wo er tatsächlich ausgeführt wird.

    /// B-517: tvOS-Fall — die `credentialRef` gehört zu einer per CloudKit gesyncten `Source`,
    /// aber es lag NOCH KEIN Secret dahinter (Apple TV bekommt nie ein per iCloud-Keychain
    /// gesynctes Secret).
    /// Belegt den im Edit-Formular genutzten Pfad (`saveEditedSource`): `updateSecret` schreibt
    /// unter die BESTEHENDE Ref, auch ohne Alt-Secret, und `loadSecret`/`ProviderAccess` finden
    /// das neu eingegebene Secret danach — mit `InMemoryCredentialStore` statt echter Keychain.
    @Test func updateSecretWritesUnderExistingRefWithoutPriorSecretAndProviderAccessResolvesIt() throws {
        let store = InMemoryCredentialStore()
        let service = AddSourceService(repository: FailingSourceCreator(), store: store)
        let credentialRef = UUID()

        // Vorbedingung: unter der Ref liegt noch nichts (kein Alt-Secret, kein "originalSecretData").
        #expect(store.value(for: credentialRef) == nil)

        let playlistURL = "https://example.com/tvos-eingegeben.m3u"
        try service.updateSecret(credentialRef: credentialRef, secret: Data(playlistURL.utf8))

        #expect(try service.loadSecret(credentialRef: credentialRef) == Data(playlistURL.utf8))

        let snapshot = SourceSnapshot(
            id: UUID(),
            kind: .m3uURL,
            displayName: "Auf Apple TV eingegeben",
            credentialRef: credentialRef,
            createdAt: .now
        )
        let resolvedURL = try ProviderAccess.m3uPlaylistURL(source: snapshot, store: store)
        #expect(resolvedURL == URL(string: playlistURL))
    }

    @Test func loadSecretUnknownRefThrowsNotFound() throws {
        let store = InMemoryCredentialStore()
        let service = AddSourceService(repository: FailingSourceCreator(), store: store)

        do {
            _ = try service.loadSecret(credentialRef: UUID())
            Issue.record("loadSecret(credentialRef:) hätte für eine unbekannte Ref werfen müssen")
        } catch KeychainCredentialStoreError.notFound {
            // erwartet
        } catch {
            Issue.record("Falscher Fehlertyp: \(error)")
        }
    }

    @Test func rollsBackCredentialWhenSourceCreationFails() async throws {
        let store = InMemoryCredentialStore()
        let service = AddSourceService(repository: FailingSourceCreator(), store: store)

        await #expect(throws: FailingSourceCreator.Boom.self) {
            _ = try await service.addSource(
                kind: .xtream,
                displayName: "Fällt um",
                secret: Data("secret".utf8)
            )
        }

        // Nach dem Fehlschlag darf kein verwaistes Secret in der Keychain zurückbleiben.
        #expect(store.count == 0)
    }
}

/// Test-Fake, dessen `add` immer wirft — prüft den Rollback-Pfad in `AddSourceService`.
private struct FailingSourceCreator: SourceCreating {
    struct Boom: Error {}
    func add(kind: SourceKind, displayName: String, credentialRef: UUID?) async throws -> UUID {
        throw Boom()
    }
}
