import CryptoKit
import Foundation
import Synchronization
import Testing
import IPTVModels
import IPTVPresence
@testable import IPTVPresenceCloud

// Hilfsmittel der Präsenz-Tests: ein Fake-Client mit steuerbaren Antworten, eine virtuelle Uhr samt
// Schlaf-Funktion, eine Speicher-Ablage für Kennung und Schlüssel.

/// Steuerbarer Server: Zone, Schlüssel, eine Warteschlange von Abrufantworten, optional ein angehaltener
/// Abruf. Zählt jede Operation, damit Tests auch das **Ausbleiben** von Aufrufen belegen können.
actor FakePresenceClient: PresenceZoneClient {
    var zoneExists = true
    var serverKey: PresenceKeyRecord?
    /// Gewinner eines gleichzeitigen Anlegens: Beim nächsten `saveKeyIfAbsent` ohne Serverschlüssel
    /// liegt dieser Schlüssel schon da.
    var racingKey: PresenceKeyRecord?
    var fetchKeyError: PresenceCloudError?
    /// Dauerhafter Fehler für jeden `fetchChanges`, bis er wieder `nil` ist.
    var fetchChangesError: PresenceCloudError?
    var saveError: PresenceCloudError?
    var deleteZoneError: PresenceCloudError?

    private(set) var ensureZoneCalls = 0
    private(set) var ensureSubscriptionCalls = 0
    private(set) var fetchKeyCalls = 0
    private(set) var saveKeyCalls = 0
    private(set) var fetchSince: [Data?] = []
    private(set) var savedPresences: [(name: String, sealed: SealedPresence)] = []
    private(set) var deleteCalls: [[String]] = []
    private(set) var deleteZoneCalls = 0

    private var queue: [Result<PresenceChangeBatch, PresenceCloudError>] = []
    private var holdNext = false
    private var holdKeyFetch = false
    private var keyFetchReleaseError: PresenceCloudError?
    private var heldKeyFetch: CheckedContinuation<Void, Never>?
    private var holdKeySave = false
    private var keySaveReleaseError: PresenceCloudError?
    private var heldKeySave: CheckedContinuation<Void, Never>?
    private var heldResult: PresenceChangeBatch?
    private var held: CheckedContinuation<Void, Never>?

    static let defaultToken = Data("default-token".utf8)

    var totalCalls: Int {
        ensureZoneCalls + ensureSubscriptionCalls + fetchKeyCalls + saveKeyCalls + fetchSince.count
            + savedPresences.count + deleteCalls.count + deleteZoneCalls
    }

    // MARK: Steuerung

    func setServerKey(_ key: PresenceKeyRecord?) { serverKey = key }
    func setRacingKey(_ key: PresenceKeyRecord?) { racingKey = key }
    func setFetchKeyError(_ error: PresenceCloudError?) { fetchKeyError = error }
    func setFetchChangesError(_ error: PresenceCloudError?) { fetchChangesError = error }
    func setZoneExists(_ exists: Bool) { zoneExists = exists }
    func setDeleteZoneError(_ error: PresenceCloudError?) { deleteZoneError = error }

    /// Eine andere Installation hat den Cloud-Reset gemacht: Zone und Schlüssel sind weg.
    func simulateRemoteReset() {
        zoneExists = false
        serverKey = nil
    }

    func queueBatch(_ records: [PresenceCloudRecord], token: Data? = nil, deleted: [String] = []) {
        queue.append(.success(PresenceChangeBatch(
            records: records, deletedNames: deleted, token: token ?? Self.defaultToken, moreComing: false
        )))
    }

    func queueFailure(_ error: PresenceCloudError) { queue.append(.failure(error)) }

    /// Der nächste Abruf hängt, bis `releaseHeldFetch()` ihn freigibt.
    func holdNextFetch(returning batch: PresenceChangeBatch? = nil) {
        holdNext = true
        heldResult = batch
    }

    func releaseHeldFetch() {
        held?.resume()
        held = nil
    }

    var isFetchHeld: Bool { held != nil }

    /// Der nächste `fetchKey` hängt und endet nach der Freigabe mit `error` (oder normal bei `nil`).
    func holdNextKeyFetch(releasingWith error: PresenceCloudError?) {
        holdKeyFetch = true
        keyFetchReleaseError = error
    }

    func releaseHeldKeyFetch() {
        heldKeyFetch?.resume()
        heldKeyFetch = nil
    }

    var isKeyFetchHeld: Bool { heldKeyFetch != nil }

    func holdNextKeySave(releasingWith error: PresenceCloudError?) {
        holdKeySave = true
        keySaveReleaseError = error
    }

    func releaseHeldKeySave() {
        heldKeySave?.resume()
        heldKeySave = nil
    }

    var isKeySaveHeld: Bool { heldKeySave != nil }

    // MARK: Port

    func ensureZone() async throws {
        ensureZoneCalls += 1
        zoneExists = true
    }

    func ensureSubscription() async throws {
        ensureSubscriptionCalls += 1
    }

    func fetchKey() async throws -> PresenceKeyRecord? {
        fetchKeyCalls += 1
        if holdKeyFetch {
            holdKeyFetch = false
            let releaseError = keyFetchReleaseError
            await withCheckedContinuation { heldKeyFetch = $0 }
            if let releaseError { throw releaseError }
        }
        if let fetchKeyError { throw fetchKeyError }
        if !zoneExists { throw PresenceCloudError.zoneNotFound }
        return serverKey
    }

    func saveKeyIfAbsent(_ key: PresenceKeyRecord) async throws -> PresenceKeySaveOutcome {
        saveKeyCalls += 1
        if holdKeySave {
            holdKeySave = false
            let releaseError = keySaveReleaseError
            await withCheckedContinuation { heldKeySave = $0 }
            if let releaseError { throw releaseError }
        }
        if !zoneExists { throw PresenceCloudError.zoneNotFound }
        if let existing = serverKey { return .serverHas(existing) }
        if let racingKey {
            serverKey = racingKey
            self.racingKey = nil
            return .serverHas(racingKey)
        }
        serverKey = key
        return .saved
    }

    func fetchChanges(since token: Data?) async throws -> PresenceChangeBatch {
        fetchSince.append(token)
        var ownResult: PresenceChangeBatch?
        if holdNext {
            holdNext = false
            ownResult = heldResult
            heldResult = nil
            await withCheckedContinuation { held = $0 }
        }
        if !zoneExists { throw PresenceCloudError.zoneNotFound }
        if let fetchChangesError { throw fetchChangesError }
        if let ownResult { return ownResult }
        if !queue.isEmpty { return try queue.removeFirst().get() }
        return PresenceChangeBatch(records: [], token: Self.defaultToken)
    }

    func saveDevicePresence(name: String, sealed: SealedPresence) async throws {
        if let saveError { throw saveError }
        if !zoneExists { throw PresenceCloudError.zoneNotFound }
        savedPresences.append((name, sealed))
    }

    func deleteRecords(names: [String]) async throws {
        deleteCalls.append(names)
    }

    func deleteZone() async throws {
        deleteZoneCalls += 1
        if let deleteZoneError { throw deleteZoneError }
        guard zoneExists else { throw PresenceCloudError.zoneNotFound }
        zoneExists = false
        serverKey = nil
    }
}

/// Ablage im Speicher; zählt Schreibvorgänge je Art.
final class MemoryPresenceIdentityStore: PresenceIdentityStoring, Sendable {
    private struct State {
        var deviceID: PresenceDeviceID?
        var key: Data?
        var revision: UInt64?
        var deviceWrites = 0
        var keyWrites = 0
        var failNextKeySave = false
        var revisionHistory: [UInt64] = []
    }

    private let state = Mutex(State())

    init(deviceID: PresenceDeviceID? = nil, key: Data? = nil) {
        state.withLock {
            $0.deviceID = deviceID
            $0.key = key
        }
    }

    var deviceID: PresenceDeviceID? { state.withLock { $0.deviceID } }
    var key: Data? { state.withLock { $0.key } }
    var deviceWrites: Int { state.withLock { $0.deviceWrites } }
    var keyWrites: Int { state.withLock { $0.keyWrites } }
    var revisionHistory: [UInt64] { state.withLock { $0.revisionHistory } }
    var totalWrites: Int { state.withLock { $0.deviceWrites + $0.keyWrites + $0.revisionHistory.count } }

    func loadDeviceID() throws -> PresenceDeviceID? { state.withLock { $0.deviceID } }
    func saveDeviceID(_ id: PresenceDeviceID) throws {
        state.withLock {
            $0.deviceID = id
            $0.deviceWrites += 1
        }
    }
    func loadKey() throws -> Data? { state.withLock { $0.key } }
    /// Der nächste `saveKey` scheitert einmal (Keychain gesperrt o. Ä.).
    func failNextKeySave() { state.withLock { $0.failNextKeySave = true } }

    func saveKey(_ key: Data) throws {
        let fail = state.withLock { state -> Bool in
            defer { state.failNextKeySave = false }
            return state.failNextKeySave
        }
        if fail { throw PresenceIdentityError.keychain(-25308) }
        state.withLock {
            $0.key = key
            $0.keyWrites += 1
        }
    }
    func loadRevision() throws -> UInt64? { state.withLock { $0.revision } }
    func saveRevision(_ revision: UInt64) throws {
        state.withLock {
            $0.revision = revision
            $0.revisionHistory.append(revision)
        }
    }
}

/// Virtuelle Zeit: `sleep` hängt, bis `advance` die Frist erreicht. Eine Quelle für Uhr und Schlaf,
/// damit Verfall, Koaleszenz und Schleifen dieselbe Zeit sehen.
final class VirtualTime: Sendable {
    private struct Waiter {
        let id: UUID
        let deadline: TimeInterval
        let continuation: CheckedContinuation<Void, any Error>
    }

    private struct State {
        var elapsed: TimeInterval = 0
        var waiters: [Waiter] = []
    }

    let start: Date
    private let state = Mutex(State())
    private let afterStep: Mutex<(@Sendable () async -> Bool)?> = Mutex(nil)

    init(start: Date = Date(timeIntervalSince1970: 1_800_000_000)) {
        self.start = start
    }

    var now: Date { start.addingTimeInterval(state.withLock { $0.elapsed }) }
    var pendingSleepers: Int { state.withLock { $0.waiters.count } }

    /// `hook` meldet, ob der Dienst zur Ruhe kam.
    func setAfterStep(_ hook: @escaping @Sendable () async -> Bool) {
        afterStep.withLock { $0 = hook }
    }

    func sleep(_ duration: Duration) async throws {
        let components = duration.components
        let seconds = Double(components.seconds) + Double(components.attoseconds) / 1e18
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                let cancelled = state.withLock { state -> Bool in
                    if Task.isCancelled { return true }
                    state.waiters.append(Waiter(
                        id: id, deadline: state.elapsed + seconds, continuation: continuation
                    ))
                    return false
                }
                if cancelled { continuation.resume(throwing: CancellationError()) }
            }
        } onCancel: {
            let waiter = state.withLock { state -> Waiter? in
                guard let index = state.waiters.firstIndex(where: { $0.id == id }) else { return nil }
                return state.waiters.remove(at: index)
            }
            waiter?.continuation.resume(throwing: CancellationError())
        }
    }

    /// Lässt die Zeit voranschreiten und weckt dabei jede fällige Frist **der Reihe nach**; nach jedem
    /// Schritt bekommen die geweckten Tasks Gelegenheit zu laufen (und neue Fristen zu stellen).
    /// Kommt der Dienst nicht zur Ruhe, meldet sie einen Fehler und bleibt stehen.
    func advance(by seconds: TimeInterval) async {
        guard await settle() else { return }
        let target = state.withLock { $0.elapsed + seconds }
        while true {
            let due = state.withLock { state -> Waiter? in
                guard let next = state.waiters.filter({ $0.deadline <= target })
                    .min(by: { $0.deadline < $1.deadline }) else { return nil }
                state.waiters.removeAll { $0.id == next.id }
                state.elapsed = max(state.elapsed, next.deadline)
                return next
            }
            guard let due else { break }
            due.continuation.resume()
            guard await settle() else { return }
        }
        state.withLock { $0.elapsed = max($0.elapsed, target) }
        await settle()
    }

    /// Die kurze Pause ist nur eine Gelegenheit, keine Zusage: Auf einem ausgelasteten Rechner stellt ein frisch
    /// gestarteter Task seine Frist auch erst später. Verlässlich ist allein der Haken (`waitUntilAtRest`), der
    /// auf jeden erwarteten Schläfer wartet (B-983).
    @discardableResult
    func settle() async -> Bool {
        for _ in 0..<10 { await Task.yield() }
        try? await Task.sleep(for: .milliseconds(2))
        let hook = afterStep.withLock { $0 }
        guard await hook?() ?? true else {
            Issue.record("Der Dienst kam nicht zur Ruhe; die virtuelle Uhr bleibt stehen")
            return false
        }
        for _ in 0..<10 { await Task.yield() }
        return true
    }
}

extension PresenceCenter {
    /// In Ruhe heißt: Kein Abruf und kein Schreibvorgang läuft, und **jeder** lebende Zeit-Task (Koaleszenz,
    /// Erneuerung, Abruf-Takt) hat seine Frist bei der Uhr gestellt. Ein eben erst gestarteter oder eben geweckter
    /// Task zählt als erwartet, steht aber noch nicht in der Uhr.
    private func isAtRest(on time: VirtualTime) -> Bool {
        guard fetchTask == nil, writeTask == nil else { return false }
        let expected = [coalesceTask, renewalTask, pollTask].filter { $0 != nil }.count
        return time.pendingSleepers == expected
    }

    /// Wartet, bis der Dienst in Ruhe ist. Ohne diese Bedingung lief die virtuelle Uhr an einem Schläfer vorbei,
    /// der seine Frist noch nicht gestellt hatte: Er stellte sie danach ab der **neuen** Uhrzeit, und der
    /// erwartete Schreibvorgang kam nie (B-983).
    ///
    /// Fragt nur ab und wartet nie auf einen Abruf oder Schreibvorgang selbst: Hängt einer, endet das Warten an
    /// der Grenze mit `false`.
    func waitUntilAtRest(on time: VirtualTime, timeout: Duration) async -> Bool {
        let deadline = ContinuousClock.now + timeout
        while !isAtRest(on: time) {
            guard ContinuousClock.now < deadline else { return false }
            try? await Task.sleep(for: .milliseconds(1))
        }
        return true
    }
}

/// Wartet (echte Zeit, kurz) auf eine Bedingung — für Abläufe, die auf Tasks des Dienstes warten.
func eventually(
    timeout: Duration = .seconds(5),
    sourceLocation: SourceLocation = #_sourceLocation,
    _ condition: @Sendable () async -> Bool
) async {
    let deadline = ContinuousClock.now + timeout
    while ContinuousClock.now < deadline {
        if await condition() { return }
        try? await Task.sleep(for: .milliseconds(5))
    }
    Issue.record("Bedingung nicht rechtzeitig erfüllt", sourceLocation: sourceLocation)
}

/// Reihenfolge von Zufallsschlüsseln, die der Dienst „würfelt“.
final class KeySource: Sendable {
    private let queue: Mutex<[SymmetricKey]>
    private let calls = Mutex(0)

    init(_ keys: [SymmetricKey]) { queue = Mutex(keys) }

    var callCount: Int { calls.withLock { $0 } }

    func next() -> SymmetricKey {
        calls.withLock { $0 += 1 }
        return queue.withLock { $0.isEmpty ? SymmetricKey(size: .bits256) : $0.removeFirst() }
    }
}

final class Flag: Sendable {
    private let box: Mutex<Bool>
    init(_ value: Bool) { box = Mutex(value) }
    var value: Bool {
        get { box.withLock { $0 } }
        set { box.withLock { $0 = newValue } }
    }
}

enum TestKeys {
    static func key(_ byte: UInt8) -> SymmetricKey {
        SymmetricKey(data: Data(repeating: byte, count: 32))
    }

    static func record(_ byte: UInt8) -> PresenceKeyRecord {
        PresenceKeyRecord(keyData: Data(repeating: byte, count: 32))
    }
}

/// Alles, was ein Test über den Dienst braucht.
struct PresenceFixture {
    let client: FakePresenceClient
    let identity: MemoryPresenceIdentityStore
    let time: VirtualTime
    let center: PresenceCenter
    let quiesce: ActivityQuiesce
    let keys: KeySource
    let hasSingleConnection: Flag
    let syncEnabled: Flag

    /// `sleepStartDelay` verzögert jeden Schlaf in **echter** Zeit, bevor er seine Frist stellt — so sieht ein
    /// ausgelasteter Rechner aus (B-983).
    static func make(
        hasSingleConnection: Bool = false,
        localKey: UInt8? = nil,
        serverKey: UInt8? = nil,
        randomKeys: [UInt8] = [0xA1],
        deviceID: PresenceDeviceID? = nil,
        sleepStartDelay: Duration? = nil,
        restTimeout: Duration = .seconds(5)
    ) async -> PresenceFixture {
        let client = FakePresenceClient()
        if let serverKey { await client.setServerKey(TestKeys.record(serverKey)) }
        let identity = MemoryPresenceIdentityStore(
            deviceID: deviceID, key: localKey.map { Data(repeating: $0, count: 32) }
        )
        let time = VirtualTime()
        let keys = KeySource(randomKeys.map(TestKeys.key))
        let single = Flag(hasSingleConnection)
        let sync = Flag(true)
        let center = PresenceCenter(
            client: client,
            identity: identity,
            hasSingleConnectionAccount: { single.value },
            isSyncEnabled: { sync.value },
            clock: { time.now },
            sleep: {
                if let sleepStartDelay { try await Task.sleep(for: sleepStartDelay) }
                try await time.sleep($0)
            },
            randomKey: { keys.next() },
            recordsSnapshotHistory: true
        )
        time.setAfterStep { await center.waitUntilAtRest(on: time, timeout: restTimeout) }
        return PresenceFixture(
            client: client, identity: identity, time: time, center: center, quiesce: ActivityQuiesce(),
            keys: keys, hasSingleConnection: single, syncEnabled: sync
        )
    }

    /// Jede bisher veröffentlichte Aufnahme, in Reihenfolge.
    func snapshots() async -> [PresenceOccupancySnapshot] {
        await center.snapshotHistory
    }

    /// Ein fremder Record, versiegelt mit dem angegebenen Schlüssel.
    func foreignRecord(
        device: PresenceDeviceID = PresenceDeviceID(),
        name: String = "Apple TV",
        activity: PresenceActivity,
        revision: UInt64 = 10,
        key: UInt8,
        modifiedAgo: TimeInterval = 10
    ) throws -> PresenceCloudRecord {
        let payload = PresencePayload(deviceID: device, deviceName: name, activity: activity, revision: revision)
        let sealed = try PresenceSealing.seal(payload, key: TestKeys.key(key))
        return PresenceCloudRecord(
            name: device.description, sealed: sealed, serverModified: time.now.addingTimeInterval(-modifiedAgo)
        )
    }

    /// Alle bisher geschriebenen eigenen Präsenzen, mit dem Schlüssel geöffnet.
    func writtenPayloads(key: UInt8) async throws -> [PresencePayload] {
        try await client.savedPresences.map {
            try PresenceSealing.openPresence($0.sealed, key: TestKeys.key(key))
        }
    }
}

/// Bindet die eigene Reset-Sperre des Fixtures an den Test (die geteilte Vorgabe bliebe sonst für
/// alle nebenläufigen Tests im Prozess verwundbar).
func withFixtureGate<T>(
    _ fixture: PresenceFixture, _ body: nonisolated(nonsending) () async throws -> T
) async rethrows -> T {
    try await ActivityQuiesce.$current.withValue(fixture.quiesce, operation: body)
}
