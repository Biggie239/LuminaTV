import Foundation
import IPTVSync
@testable import IPTVKeyVending

/// Gemeinsame Test-Doubles des Abhol-Wegs. (Früher Teil von `TMDBKeyVendorTests`; seit B-822, PR 6
/// eigenständig; seit B-902, PR 3 ist der TMDB-Schlüssel-Weg der einzige.)
enum VendingTestDoubles {
    final class CredentialStoreSpy: CredentialStoring, @unchecked Sendable {
        private let lock = NSLock()
        private var values: [UUID: Data] = [:]

        func save(credentialRef: UUID, secret: Data) throws {
            lock.withLock { values[credentialRef] = secret }
        }

        func load(credentialRef: UUID) throws -> Data {
            try lock.withLock {
                guard let value = values[credentialRef] else { throw KeychainCredentialStoreError.notFound }
                return value
            }
        }

        func delete(credentialRef: UUID) {
            lock.withLock { values[credentialRef] = nil }
        }
    }

    struct AttestationStub: AttestationProviding {
        var isSupported = true
        var keyID = "attest-key-1"

        func generateKey() async throws -> String { keyID }
        func attestKey(_ keyID: String, clientDataHash: Data) async throws -> Data { Data("attest".utf8) }
        func generateAssertion(_ keyID: String, clientDataHash: Data) async throws -> Data { Data("assert".utf8) }
    }
}

/// Verstellbare Uhr — Wartezeiten prüft man durch Vorstellen, nicht durch Warten.
final class MutableClock: @unchecked Sendable {
    private let lock = NSLock()
    private var current = Date(timeIntervalSince1970: 1_700_000_000)

    var value: Date { lock.withLock { current } }

    func advance(by seconds: TimeInterval) {
        lock.withLock { current = current.addingTimeInterval(seconds) }
    }
}
