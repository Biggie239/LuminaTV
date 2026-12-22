import Foundation
import SwiftData
import IPTVModels
@testable import IPTVSync

/// Schlüsselbund-Attrappe für die EPG-Adressfassungen (B-905): hält Konten im Speicher, merkt sich
/// je Konto, ob es gerätelokal ist, und bietet Naht-Haken für Fehler- und Reset-Tests.
final class MemoryEPGAddressAccounts: EPGAddressAccountStoring, @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [String: (data: Data, local: Bool)] = [:]
    private var failRemovals = false
    private var failReads = false
    private var failWrites = false
    private var failAccounts = false
    private var keepOnRemove = false
    private var accountsCallCount = 0
    private var removalCallCount = 0
    private var afterAccounts: (@Sendable () -> Void)?
    private var onRemoval: (@Sendable (String) -> Void)?
    private var afterWrite: (@Sendable (String) -> Void)?

    func setFailRemovals(_ value: Bool) { lock.withLock { failRemovals = value } }
    func setFailReads(_ value: Bool) { lock.withLock { failReads = value } }
    func setFailWrites(_ value: Bool) { lock.withLock { failWrites = value } }
    /// Die Aufzählung der Konten scheitert (Schlüsselbund nicht lesbar).
    func setFailAccounts(_ value: Bool) { lock.withLock { failAccounts = value } }
    /// Läuft nach jeder Aufzählung der Konten (Tests: ein Reset beginnt zwischen Aufzählung und Löschen).
    func setAfterAccounts(_ hook: (@Sendable () -> Void)?) { lock.withLock { afterAccounts = hook } }
    /// Ein Entfernen meldet Erfolg, lässt das Konto aber stehen (ein Schlüsselbund, der lügt).
    func setKeepOnRemove(_ value: Bool) { lock.withLock { keepOnRemove = value } }
    /// Wie oft die Konten aufgezählt und wie oft ein Konto entfernt wurde (Zählung am Schlüsselbund-Backend, A3).
    var accountsCalls: Int { lock.withLock { accountsCallCount } }
    var removalCalls: Int { lock.withLock { removalCallCount } }
    /// Läuft bei jedem Entfernen, noch vor einem eingespeisten Fehler.
    func setOnRemoval(_ hook: (@Sendable (String) -> Void)?) { lock.withLock { onRemoval = hook } }
    func setAfterWrite(_ hook: (@Sendable (String) -> Void)?) { lock.withLock { afterWrite = hook } }

    struct RemovalFailure: Error {}

    func create(account: String, data: Data) throws {
        let hook = try lock.withLock { () throws -> (@Sendable (String) -> Void)? in
            if failWrites { throw RemovalFailure() }
            guard storage[account] == nil else { throw EPGAddressStoreError.versionExists }
            storage[account] = (data, false)
            return afterWrite
        }
        hook?(account)
    }

    func write(account: String, data: Data, local: Bool) throws {
        let hook = try lock.withLock { () throws -> (@Sendable (String) -> Void)? in
            if failWrites { throw RemovalFailure() }
            storage[account] = (data, local)
            return afterWrite
        }
        hook?(account)
    }

    func read(account: String) throws -> Data {
        try lock.withLock {
            if failReads { throw RemovalFailure() }
            guard let entry = storage[account] else { throw KeychainCredentialStoreError.notFound }
            return entry.data
        }
    }

    func remove(account: String) throws {
        let hook = lock.withLock { onRemoval }
        hook?(account)
        try lock.withLock {
            removalCallCount += 1
            if failRemovals { throw RemovalFailure() }
            if !keepOnRemove { storage[account] = nil }
        }
    }

    func accounts() throws -> [String] {
        let (names, hook) = try lock.withLock { () throws -> ([String], (@Sendable () -> Void)?) in
            accountsCallCount += 1
            if failAccounts { throw RemovalFailure() }
            return (storage.keys.sorted(), afterAccounts)
        }
        hook?()
        return names
    }

    /// Wie `KeychainLocalDeletion`: entfernt nur die gerätelokalen Konten (die Vermerke), nie die synchronisierbaren.
    func removeLocalAccounts() {
        lock.withLock { storage = storage.filter { !$0.value.local } }
    }

    /// Nur die Konten, die ein Schlüsselbund-Abgleich übertrüge (nicht gerätelokal).
    func syncableAccounts() -> [(account: String, data: Data)] {
        lock.withLock { storage.filter { !$0.value.local }.map { ($0.key, $0.value.data) }.sorted { $0.0 < $1.0 } }
    }

    func inject(account: String, data: Data) {
        lock.withLock { storage[account] = (data, false) }
    }

    func isLocal(account: String) -> Bool? { lock.withLock { storage[account]?.local } }
    var count: Int { lock.withLock { storage.count } }
    func snapshot() -> [String: Data] { lock.withLock { storage.mapValues(\.data) } }
}

/// Eine einstellbare Uhr für Geräte mit falsch gehender Zeit.
final class EPGTestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var current: Date
    init(_ start: Date) { current = start }
    func set(_ date: Date) { lock.withLock { current = date } }
    func advance(_ seconds: TimeInterval) { lock.withLock { current = current.addingTimeInterval(seconds) } }
    var now: Date { lock.withLock { current } }
}

let epgT0 = Date(timeIntervalSince1970: 1_800_000_000)

/// Ein Gerät im Zwei-Geräte-Gerüst: eigener Container, eigene Schlüsselbund-Attrappe, eigene Uhr.
struct EPGDevice {
    let container: ModelContainer
    let backend: MemoryEPGAddressAccounts
    let store: EPGAddressStore
    let clock: EPGTestClock
    let repository: EPGSourceRepository

    init(isAppleTV: Bool = false, backend: MemoryEPGAddressAccounts = MemoryEPGAddressAccounts(),
         container: ModelContainer? = nil, clock: EPGTestClock = EPGTestClock(epgT0)) throws {
        self.container = try container ?? ModelContainerFactory.makeInMemoryContainer()
        self.backend = backend
        self.clock = clock
        self.store = EPGAddressStore(backend: backend, allowsLocalOverwrite: isAppleTV)
        self.repository = EPGSourceRepository(
            modelContainer: self.container, addressStore: store, clock: { [clock] in clock.now }
        )
    }

    /// Neustart: neue Instanzen auf denselben Attrappen (gleicher Container, gleiche Ablage).
    func restarted() throws -> EPGDevice {
        try EPGDevice(backend: backend, container: container, clock: clock)
    }

    func addPlaylist(_ id: UUID) throws {
        let context = ModelContext(container)
        let source = Source(kind: .m3uURL, displayName: "Playlist")
        source.id = id
        context.insert(source)
        try context.save()
    }

    func allRows() async throws -> [EPGChangeRow] { try await repository.readAllRows() }

    func deliver(_ rows: [EPGChangeRow]) async throws { try await repository.insertDeliveredRows(rows) }

    /// Überträgt Zeilen von `source` auf dieses Gerät, wie CloudKit es täte: getrennt vom Schlüsselbund.
    func receiveRows(from source: EPGDevice, where keep: (EPGChangeRow) -> Bool = { _ in true }) async throws {
        try await deliver(try await source.allRows().filter(keep))
    }

    /// Überträgt die synchronisierbaren Fassungen (nie die lokalen Vermerke).
    func receiveVersions(from source: EPGDevice) {
        for item in source.backend.syncableAccounts() { backend.inject(account: item.account, data: item.data) }
    }

    func versions(of entryID: UUID) throws -> [UUID] { try store.versions(entryID: entryID) }
}

/// Fester Zufall für die Eigenschaftstests (SplitMix64): gleiche Zahl, gleicher Lauf.
struct SeededGenerator: RandomNumberGenerator {
    var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
    mutating func uuid() -> UUID {
        var bytes: [UInt8] = []
        for _ in 0..<2 { withUnsafeBytes(of: next()) { bytes.append(contentsOf: $0) } }
        return UUID(uuid: (bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
                           bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]))
    }
}

func epgRow(
    _ kind: EPGChangeKind, _ entry: UUID, counter: Int = 0, at seconds: TimeInterval = 0,
    name: String? = nil, version: UUID? = nil, flag: Bool? = nil, hours: Int? = nil, index: Int? = nil,
    playlist: UUID? = nil, id: UUID = UUID()
) -> EPGChangeRow {
    EPGChangeRow(
        changeID: id, entryID: entry, kindRaw: kind.rawValue, counter: counter,
        createdAt: epgT0.addingTimeInterval(seconds), displayName: name, addressVersionID: version,
        flag: flag, intervalHours: hours, sortIndex: index, legacyPlaylistSourceID: playlist
    )
}
