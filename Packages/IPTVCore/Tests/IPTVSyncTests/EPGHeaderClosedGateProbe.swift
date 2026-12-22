import Foundation
@testable import IPTVSync

/// Zählt Zugriffe auf `epg-header.*` (B-905 PR 5a). **Zweig-Fassung**; auf der Basis steht an derselben
/// Stelle eine Fassung ohne Schlüsselbund (Zähler 0).
final class ClosedGateProbe: Sendable {
    private let backend: CountingAccounts
    var accessCount: Int { backend.count }

    private init(_ backend: CountingAccounts) { self.backend = backend }

    static func attach(to cache: ChannelCacheRepository) -> ClosedGateProbe {
        let backend = CountingAccounts()
        cache.setEPGHeaderAddressStoreForTesting(EPGHeaderAddressStore(backend: backend))
        return ClosedGateProbe(backend)
    }

    /// Jeder Zugriff auf ein `epg-header.*`-Konto zählt, gleich welcher Art.
    private final class CountingAccounts: EPGAddressAccountStoring, @unchecked Sendable {
        private let lock = NSLock()
        private var accesses = 0
        var count: Int { lock.withLock { accesses } }
        private func hit() { lock.withLock { accesses += 1 } }

        func create(account: String, data: Data) throws { hit() }
        func write(account: String, data: Data, local: Bool) throws { hit() }
        func read(account: String) throws -> Data { hit(); throw KeychainCredentialStoreError.notFound }
        func remove(account: String) throws { hit() }
        func accounts() throws -> [String] { hit(); return [] }
    }
}
