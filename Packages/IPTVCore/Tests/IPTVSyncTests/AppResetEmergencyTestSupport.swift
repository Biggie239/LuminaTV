import Foundation
import Synchronization
import Testing
import IPTVModels
@testable import IPTVSync

/// Gemeinsames Protokoll für die Reihenfolge-Tests des Notlöschens (B-886).
final class EmergencyJournal: Sendable {
    private let box = Mutex<[String]>([])
    func add(_ entry: String) { box.withLock { $0.append(entry) } }
    var entries: [String] { box.withLock { $0 } }
    func count(_ entry: String) -> Int { entries.filter { $0 == entry }.count }
}

/// Wartepunkt für Tests mit hängendem Teilnehmer oder Container-Aufbau.
actor EmergencyGate {
    private var isOpen = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func wait() async {
        if isOpen { return }
        await withCheckedContinuation { waiters.append($0) }
    }

    func open() {
        isOpen = true
        let pending = waiters
        waiters = []
        for waiter in pending { waiter.resume() }
    }
}

/// Zettel-Speicher, der jedes Speichern und Löschen ins Protokoll schreibt.
final class JournalStateStore: AppResetStateStoring, Sendable {
    private let inner: MemoryAppResetStateStore
    private let journal: EmergencyJournal
    private let saved = Mutex<[AppResetPersistedState]>([])
    private let unreadableUntilSave: Bool
    private let readable = Mutex(true)
    private let clearFails: Bool

    init(
        journal: EmergencyJournal, initial: AppResetPersistedState = .idle,
        unreadableUntilSave: Bool = false, clearFails: Bool = false
    ) {
        inner = MemoryAppResetStateStore()
        inner.save(initial)
        self.journal = journal
        self.unreadableUntilSave = unreadableUntilSave
        self.clearFails = clearFails
        readable.withLock { $0 = !unreadableUntilSave }
    }

    var savedStates: [AppResetPersistedState] { saved.withLock { $0 } }

    func load() throws -> AppResetPersistedState {
        guard readable.withLock({ $0 }) else { throw AppResetError.stepFailed(step: .sweep) }
        return inner.load()
    }

    func save(_ state: AppResetPersistedState) {
        journal.add("marker")
        saved.withLock { $0.append(state) }
        readable.withLock { $0 = true }
        inner.save(state)
    }

    func clear() throws {
        if clearFails { throw AppResetError.markerClearFailed }
        journal.add("markerClear")
        inner.clear()
    }

    var current: AppResetPersistedState { inner.load() }
}

struct JournalFiles: AppResetBestEffortFileCleaning {
    let journal: EmergencyJournal
    var leftover = 0
    func removeResetFilesBestEffort() -> Int {
        journal.add("files")
        return leftover
    }
}

final class JournalKeychain: AppResetLocalKeychainCleaning, Sendable {
    private let journal: EmergencyJournal
    private let failures = Mutex(0)
    init(journal: EmergencyJournal) { self.journal = journal }
    func failNext(_ times: Int) { failures.withLock { $0 = times } }
    func deleteLocalCredentials() throws {
        journal.add("keychain")
        let shouldFail = failures.withLock { count in
            guard count > 0 else { return false }
            count -= 1
            return true
        }
        if shouldFail { throw AppResetError.keychainFailed(-1) }
    }
    func remainingLocalCount() throws -> Int { 0 }
}

/// Einstellungen mit Protokoll; echte Domain dahinter.
final class JournalDefaults: AppResetUserDefaultsCleaning, Sendable {
    private let journal: EmergencyJournal
    private let inner: PersistentDomainReset
    private let sticky: Bool

    init(journal: EmergencyJournal, inner: PersistentDomainReset, sticky: Bool = false) {
        self.journal = journal
        self.inner = inner
        self.sticky = sticky
    }

    func removePersistentDomain() {
        journal.add("defaultsFull")
        inner.removePersistentDomain()
    }
    func remainingCount() -> Int { sticky ? 1 : inner.remainingCount() }
    func disableCloudSync() {
        journal.add("disableCloudSync")
        inner.disableCloudSync()
    }
    func removePersistentDomainKeepingSyncDisabled() {
        journal.add("defaultsKeeping")
        inner.removePersistentDomainKeepingSyncDisabled()
    }
    func remainingLocalResetCount() -> Int { sticky ? 1 : inner.remainingLocalResetCount() }
}

final class JournalStoreFiles: AppResetStoreFilesErasing, Sendable {
    private let journal: EmergencyJournal
    private let failures = Mutex(0)
    init(journal: EmergencyJournal) { self.journal = journal }
    func failNext(_ times: Int) { failures.withLock { $0 = times } }
    func erase() throws {
        journal.add("storeFiles")
        let shouldFail = failures.withLock { count in
            guard count > 0 else { return false }
            count -= 1
            return true
        }
        if shouldFail { throw LocalStoreEraserError.residualFiles(count: 1) }
    }
    func remainingCount() -> Int { 0 }
}

final class JournalParentalControl: AppResetParentalControlCleaning, Sendable {
    private let journal: EmergencyJournal
    init(journal: EmergencyJournal) { self.journal = journal }
    func deleteParentalControl() throws { journal.add("pin") }
}

final class JournalCursorStore: ResetSignalCursorStoring, Sendable {
    private let journal: EmergencyJournal
    private let box: Mutex<ResetSignalCursor?>
    private let failSave: Bool
    private let saves = Mutex(0)

    init(journal: EmergencyJournal, initial: ResetSignalCursor? = nil, failSave: Bool = false) {
        self.journal = journal
        box = Mutex(initial)
        self.failSave = failSave
    }

    var saveCount: Int { saves.withLock { $0 } }
    func load() throws -> ResetSignalCursor? { box.withLock { $0 } }
    func save(_ cursor: ResetSignalCursor) throws {
        if failSave { throw AppResetError.stepFailed(step: .sweep) }
        journal.add("cursor")
        saves.withLock { $0 += 1 }
        box.withLock { $0 = cursor }
    }
}

final class JournalParticipant: AppResetQuiesceParticipating, Sendable {
    private let journal: EmergencyJournal
    private let gate: EmergencyGate?
    private let started: EmergencyGate?
    private let calls = Mutex(0)

    init(journal: EmergencyJournal, blockFirstCallOn gate: EmergencyGate? = nil, started: EmergencyGate? = nil) {
        self.journal = journal
        self.gate = gate
        self.started = started
    }

    func cancelInFlightWork() async {
        journal.add("cancel")
        let index = calls.withLock { count in
            count += 1
            return count
        }
        if index == 1 {
            await started?.open()
            await gate?.wait()
        }
    }
}

/// Alles, was ein Notlösch-Test braucht, mit einem gemeinsamen Protokoll.
/// `UserDefaults` ist nicht `Sendable`; jeder Test besitzt seine eigene Suite, nichts wird geteilt.
struct EmergencyHarness: @unchecked Sendable {
    let journal = EmergencyJournal()
    let quiesce = ActivityQuiesce()
    let runLock = AppResetRunLock()
    let stateStore: JournalStateStore
    let keychain: JournalKeychain
    let storeFiles: JournalStoreFiles
    let defaults: JournalDefaults
    let domain: PersistentDomainReset
    let userDefaults: UserDefaults
    let parental: JournalParentalControl
    let cursor: JournalCursorStore
    let participant: JournalParticipant
    var filesLeftover = 0

    init(
        marker: AppResetPersistedState = .idle,
        unreadableMarker: Bool = false,
        clearFails: Bool = false,
        cursorInitial: ResetSignalCursor? = nil,
        stickyDefaults: Bool = false,
        gate: EmergencyGate? = nil,
        started: EmergencyGate? = nil
    ) throws {
        let journal = self.journal
        stateStore = JournalStateStore(
            journal: journal, initial: marker, unreadableUntilSave: unreadableMarker, clearFails: clearFails
        )
        keychain = JournalKeychain(journal: journal)
        storeFiles = JournalStoreFiles(journal: journal)
        let name = "de.lokalwerk.iptv.emergency-\(UUID().uuidString)"
        guard let suite = UserDefaults(suiteName: name) else { throw CocoaError(.fileNoSuchFile) }
        userDefaults = suite
        domain = PersistentDomainReset(defaults: suite, domainName: name)
        defaults = JournalDefaults(journal: journal, inner: domain, sticky: stickyDefaults)
        parental = JournalParentalControl(journal: journal)
        cursor = JournalCursorStore(journal: journal, initial: cursorInitial)
        participant = JournalParticipant(journal: journal, blockFirstCallOn: gate, started: started)
        suite.set("dark", forKey: "appearanceMode")
    }

    func makeWipe(
        files: (any AppResetBestEffortFileCleaning)? = nil,
        parentalControl: (any AppResetParentalControlCleaning)? = nil,
        withParental: Bool = true,
        withCursor: Bool = true,
        afterStep: @escaping @Sendable (AppResetStep) async throws -> Void = { _ in }
    ) -> AppResetEmergencyWipe {
        AppResetEmergencyWipe(
            stateStore: stateStore,
            files: files ?? JournalFiles(journal: journal, leftover: filesLeftover),
            keychain: keychain,
            userDefaults: defaults,
            storeFiles: storeFiles,
            parentalControl: withParental ? (parentalControl ?? parental) : nil,
            cursorStore: withCursor ? cursor : nil,
            participants: [participant],
            runLock: runLock,
            afterStep: afterStep
        )
    }

    func run(
        _ policy: AppResetEmergencyPolicy,
        wipe: AppResetEmergencyWipe? = nil
    ) async throws {
        let target = wipe ?? makeWipe()
        try await ActivityQuiesce.$current.withValue(quiesce) {
            try await target.run(policy: policy)
        }
    }
}

extension EmergencyHarness {
    static let keepsWithPIN = AppResetEmergencyPolicy(keepsCloudSyncDisabled: true, deletesParentalControl: true)
    static let keepsWithoutPIN = AppResetEmergencyPolicy(keepsCloudSyncDisabled: true, deletesParentalControl: false)

    static func runningMarker(
        scope: AppResetScope? = .ownLocal, completed: AppResetStep? = .deleteFiles
    ) -> AppResetPersistedState {
        AppResetPersistedState(isRunning: true, lastCompletedStep: completed, scope: scope)
    }
}
