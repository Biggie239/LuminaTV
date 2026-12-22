import Foundation
import IPTVModels
import IPTVSync
import SwiftData
@testable import IPTVMetadata

/// Ein Schlüsselbund-Ersatz, der sich gezielt stören lässt.
final class MDBListConnectionKeychain: CredentialStoring, @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [UUID: Data] = [:]
    private var failReadsValue = false
    private var ignoreDeletesValue = false
    private var failSavesValue = false

    var failReads: Bool {
        get { lock.withLock { failReadsValue } }
        set { lock.withLock { failReadsValue = newValue } }
    }
    var ignoreDeletes: Bool {
        get { lock.withLock { ignoreDeletesValue } }
        set { lock.withLock { ignoreDeletesValue = newValue } }
    }
    var failSaves: Bool {
        get { lock.withLock { failSavesValue } }
        set { lock.withLock { failSavesValue = newValue } }
    }

    /// Läuft nach einem gelungenen Speichern, außerhalb der Sperre (Reset genau dazwischen).
    private var onSaveValue: (@Sendable () -> Void)?
    var onSave: (@Sendable () -> Void)? {
        get { lock.withLock { onSaveValue } }
        set { lock.withLock { onSaveValue = newValue } }
    }

    func save(credentialRef: UUID, secret: Data) throws {
        try lock.withLock {
            if failSavesValue { throw KeychainCredentialStoreError.saveFailed(-1) }
            storage[credentialRef] = secret
        }
        onSave?()
    }

    func load(credentialRef: UUID) throws -> Data {
        try lock.withLock {
            if failReadsValue { throw KeychainCredentialStoreError.unavailable(-25308) }
            guard let data = storage[credentialRef] else { throw KeychainCredentialStoreError.notFound }
            return data
        }
    }

    func delete(credentialRef: UUID) {
        lock.withLock { if !ignoreDeletesValue { storage.removeValue(forKey: credentialRef) } }
    }

    /// Ein Schlüssel „kommt über iCloud an“ (oder verschwindet), ohne dass `MDBListService` beteiligt ist.
    func put(_ text: String?) {
        lock.withLock { storage[MDBListKeyConfiguration.keyRef] = text.map { Data($0.utf8) } }
    }

    var isEmpty: Bool { lock.withLock { storage[MDBListKeyConfiguration.keyRef] == nil } }
    var text: String? { lock.withLock { storage[MDBListKeyConfiguration.keyRef].flatMap { String(bytes: $0, encoding: .utf8) } } }
}

/// Lässt das Löschen der Wertungszeilen gezielt einmal oder mehrfach scheitern (die Test-Naht des Dienstes).
final class MDBListRemovalFailer: @unchecked Sendable {
    struct Failure: Error {}
    private let lock = NSLock()
    private var remaining = 0
    private var attemptsValue = 0

    func failNext(_ count: Int = 1) { lock.withLock { remaining = count } }
    var attempts: Int { lock.withLock { attemptsValue } }

    func check() throws {
        try lock.withLock {
            attemptsValue += 1
            if remaining > 0 {
                remaining -= 1
                throw Failure()
            }
        }
    }
}

/// Alles, was ein Test des Dienstes braucht: eigene Defaults, Uhr, Schlüsselbund, Transport, Container.
/// Der Standardtransport antwortet auf `/user` mit einem Konto und sonst mit einem Titel.
final class MDBListServiceBed: @unchecked Sendable {
    let suite = "MDBListServiceTests.\(UUID().uuidString)"
    let defaults: UserDefaults
    let clock = MDBListTestClock()
    let keychain = MDBListConnectionKeychain()
    let removal = MDBListRemovalFailer()
    let transport: MDBListScriptedTransport
    let container: ModelContainer
    let service: MDBListService

    static let defaultReply: MDBListScriptedTransport.Reply = { url in
        url.path == "/user" ? MDBListScriptedTransport.account() : MDBListScriptedTransport.title()
    }

    /// - Parameter key: der Schlüssel, der im Schlüsselbund liegt (`nil`: nicht verbunden).
    init(key: String? = nil, reply: @escaping MDBListScriptedTransport.Reply = MDBListServiceBed.defaultReply) throws {
        defaults = UserDefaults(suiteName: suite) ?? .standard
        transport = MDBListScriptedTransport(reply)
        container = try ModelContainerFactory.makeInMemoryContainer()
        keychain.put(key)
        service = Parts(
            container: container, defaults: defaults, transport: transport, keychain: keychain, clock: clock,
            removal: removal
        ).makeService()
    }

    /// Mit gespeichertem Schlüssel, wie ein Gerät nach „Verbinden“ (ohne Kontozustand).
    static func keyed(
        key: String = mdblistTestKey, reply: @escaping MDBListScriptedTransport.Reply = MDBListServiceBed.defaultReply
    ) throws -> MDBListServiceBed {
        try MDBListServiceBed(key: key, reply: reply)
    }

    deinit { defaults.removePersistentDomain(forName: suite) }

    /// Die Teile, aus denen ein Dienst besteht — gemeinsam für den ersten und jeden „neu gestarteten“.
    private struct Parts {
        let container: ModelContainer
        let defaults: UserDefaults
        let transport: MDBListScriptedTransport
        let keychain: MDBListConnectionKeychain
        let clock: MDBListTestClock
        let removal: MDBListRemovalFailer

        func makeService() -> MDBListService {
            let removal = removal
            // `UserDefaults` ist dokumentiert threadsicher, aber nicht als `Sendable` markiert.
            nonisolated(unsafe) let defaults = defaults
            return MDBListService(
                modelContainer: container, defaults: defaults, transport: transport.transport, keyStore: keychain,
                clock: clock.clock, beforeRemovingRows: { try removal.check() }
            )
        }
    }

    private var parts: Parts {
        Parts(container: container, defaults: defaults, transport: transport, keychain: keychain, clock: clock, removal: removal)
    }

    /// Ein „Neustart“: ein zweiter Dienst über denselben Defaults, Schlüsselbund und Container.
    func restartedService() -> MDBListService {
        parts.makeService()
    }

    // MARK: - Beobachten

    var key: MDBListKeyConfiguration.StoredKey { .init(apiKey: mdblistTestKey) }
    var otherKey: MDBListKeyConfiguration.StoredKey { .init(apiKey: mdblistOtherTestKey) }
    var today: Int { MDBListDayCounter.utcDay(of: clock.now) }
    var accountState: MDBListAccountState? { MDBListAccountStateStorage.read(defaults: defaults) }
    var state: MDBListAccountState? { accountState }
    var dayCounter: MDBListDayCounter? { MDBListDayCounter.read(defaults: defaults) }
    var isCleanupPending: Bool { defaults.bool(forKey: MDBListService.pendingCleanupKey) }
    var generation: Int { MDBListKeyConfiguration.keyGeneration(defaults: defaults) }
    var lastSeen: String? { defaults.string(forKey: MDBListService.lastSeenFingerprintKey) }

    /// Jeder gespeicherte Wert als Text — für die Suche nach dem Schlüssel.
    var storedText: String {
        defaults.dictionaryRepresentation().map { name, value -> String in
            if let data = value as? Data { return "\(name)=\((String(bytes: data, encoding: .utf8) ?? ""))" }
            return "\(name)=\(value)"
        }.joined(separator: "\n")
    }

    func seedState(_ body: (inout MDBListAccountState) -> Void, fingerprint: String? = nil) {
        var state = MDBListAccountState(fingerprint: fingerprint ?? key.fingerprint)
        body(&state)
        MDBListAccountStateStorage.write(state, defaults: defaults)
    }

    func quota(remaining: Int, resetIn seconds: TimeInterval = 3_600) -> MDBListQuota {
        MDBListQuota(limit: 1_000, remaining: remaining, resetAt: clock.now.addingTimeInterval(seconds))
    }

    // MARK: - Wertungszeilen (über einen eigenen Kontext, nie über den des Dienstes)

    func seed(
        _ ratings: ExternalRatings = ExternalRatings(metacritic: 70), id: Int = 603, age: TimeInterval = 3_600
    ) throws {
        try MDBListRatingsTable(context: ModelContext(container)).store(
            ratings, tmdbID: id, mediaType: .movie, fetchedAt: clock.now.addingTimeInterval(-age)
        )
    }

    func cachedRow(id: Int = 603, mediaType: TitleMediaType = .movie) throws -> MDBListStoredRatings? {
        try MDBListRatingsTable(context: ModelContext(container)).cached(tmdbID: id, mediaType: mediaType)
    }

    func rowCount() throws -> Int {
        try ModelContext(container).fetchCount(FetchDescriptor<CachedMDBListRating>())
    }

    var hasRatings: Bool {
        get throws { try cachedRow() != nil }
    }
}

// MARK: - Aufrufhilfen für den Zugang (Test-Erweiterung, nutzt die internen Abschnitte des Dienstes)

extension MDBListService {
    /// Der Vorgangsnachweis für den Schlüssel, der jetzt im Schlüsselbund liegt.
    func currentScope() -> MDBListScope? {
        guard case .present(let key) = readKey() else { return nil }
        return capture(key)
    }

    /// Ein Titelabruf durch den Zugang, **ohne Speicher**. `scope` fehlt: der Stand jetzt.
    func gateTitle(
        key: MDBListKeyConfiguration.StoredKey? = nil, id: Int = 603, scope: MDBListScope? = nil
    ) async -> Result<MDBListTitleResult, Error> {
        guard let scope = scope ?? currentScope() else { return .failure(MDBListDenial.staleKey) }
        let key = key ?? MDBListKeyConfiguration.StoredKey(apiKey: mdblistTestKey)
        return await perform(
            Request(kind: .title(MDBListTitleKey(tmdbID: id, mediaType: .movie)), key: key, scope: scope),
            quotaOf: { $0.quota }, apply: { _, _ in },
            operation: { try await $0.title(tmdbID: id, mediaType: .movie) }
        ).result
    }

    /// Ein Kontoabruf. Liegt `key` im Schlüsselbund, ist er an den Stand gebunden; sonst ist es eine **Probe**.
    func gateAccount(key: MDBListKeyConfiguration.StoredKey) async -> Result<MDBListAccount, Error> {
        var scope: MDBListScope?
        if case .present(let stored) = readKey(), stored.fingerprint == key.fingerprint { scope = capture(stored) }
        // Ohne Nachweis eine Probe des laufenden Vorgangs (wie `connect`).
        let probe = scope == nil ? ProbeTicket(ticket: operationTicket, resetEpoch: ActivityQuiesce.current.epoch) : nil
        return await perform(
            Request(kind: .account, key: key, scope: scope, probe: probe),
            quotaOf: { $0.quota },
            apply: { output, state in
                state.username = output.username
                state.isRejected = false
            },
            operation: { try await $0.account() }
        ).result
    }
}

extension MDBListServiceBed {
    /// Die Verweigerung eines Titelabrufs; `nil`, wenn er den Zugang passierte.
    func denial(_ service: MDBListService, id: Int = 603) async -> MDBListDenial? {
        if case .failure(let error) = await service.gateTitle(id: id) { return error as? MDBListDenial }
        return nil
    }

    func title(_ service: MDBListService, id: Int = 603) async throws -> MDBListTitleResult {
        try await service.gateTitle(id: id).get()
    }

    /// Der Fehler des Clients, `nil`, wenn der Abruf gelang oder verweigert wurde.
    func titleError(_ service: MDBListService, id: Int = 603) async -> MDBListError? {
        if case .failure(let error) = await service.gateTitle(id: id) { return error as? MDBListError }
        return nil
    }

    func accountDenial(_ service: MDBListService, key: MDBListKeyConfiguration.StoredKey) async -> MDBListDenial? {
        if case .failure(let error) = await service.gateAccount(key: key) { return error as? MDBListDenial }
        return nil
    }

    func failing(with reply: MDBListTransport.Response) {
        transport.setReply { _ in reply }
    }
}
