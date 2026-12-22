import Foundation
import IPTVSync

/// Test-Fake für `CredentialStoring` — hält Secrets nur im Prozessspeicher, keine echte Keychain.
/// Analog zum Fake in `IPTVSyncTests` (Muster wiederverwendet, da Test-Targets sich keine
/// `@testable`-Dateien teilen können).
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
            throw InMemoryCredentialStoreError.notFound
        }
        return data
    }

    func delete(credentialRef: UUID) {
        lock.lock()
        defer { lock.unlock() }
        storage.removeValue(forKey: credentialRef)
    }
}

enum InMemoryCredentialStoreError: Error {
    case notFound
}
