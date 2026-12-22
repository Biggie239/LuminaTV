import Foundation
@testable import IPTVSync

/// Test-Fake für `CredentialStoring` — hält Secrets nur im Prozessspeicher, keine echte Keychain.
/// `@unchecked Sendable`, da der Zugriff intern per `NSLock` serialisiert wird.
final class InMemoryCredentialStore: CredentialStoring, @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [UUID: Data] = [:]

    func save(credentialRef: UUID, secret: Data) throws {
        lock.lock()
        defer { lock.unlock() }
        storage[credentialRef] = secret
    }

    func load(credentialRef: UUID) throws -> Data {
        lock.lock()
        defer { lock.unlock() }
        guard let data = storage[credentialRef] else {
            throw KeychainCredentialStoreError.notFound
        }
        return data
    }

    func delete(credentialRef: UUID) {
        lock.lock()
        defer { lock.unlock() }
        storage.removeValue(forKey: credentialRef)
    }

    /// Test-Hilfsmethode: direkter Blick in die Ablage ohne Fehlerpfad.
    func value(for credentialRef: UUID) -> Data? {
        lock.lock()
        defer { lock.unlock() }
        return storage[credentialRef]
    }

    var count: Int {
        lock.lock()
        defer { lock.unlock() }
        return storage.count
    }
}
