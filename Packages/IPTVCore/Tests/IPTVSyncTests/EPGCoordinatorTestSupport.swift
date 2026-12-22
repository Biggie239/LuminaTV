import Foundation
import SwiftData
import IPTVModels
@testable import IPTVSync

/// Ein Riegel, an dem Läufe warten, bis der Test ihn öffnet. Wartende bemerken einen Abbruch ihrer Task.
final class CoordinatorLatch: @unchecked Sendable {
    private let lock = NSLock()
    private var open = false
    private var waiters: [UUID: CheckedContinuation<Void, any Error>] = [:]

    var isOpen: Bool { lock.withLock { open } }

    func openUp() {
        let pending = lock.withLock { () -> [CheckedContinuation<Void, any Error>] in
            open = true
            defer { waiters = [:] }
            return Array(waiters.values)
        }
        for waiter in pending { waiter.resume() }
    }

    struct Timeout: Error {}

    /// Wartet bis zum Öffnen und **ignoriert** einen Abbruch der Task — ein Abruf, der zu spät abgebrochen wird (Tests des
    /// beobachteten Widerrufs, B-905 PR 5c). Mit Frist, damit ein Test scheitert statt zu hängen.
    func waitIgnoringCancellation(deadline: Duration = .seconds(30)) async {
        let end = ContinuousClock.now + deadline
        while !isOpen, ContinuousClock.now < end {
            try? await Task.sleep(for: .milliseconds(5))
            await Task.yield()
        }
    }

    /// Wartet bis zum Öffnen; wirft `CancellationError`, wenn die Task abgebrochen wird, und `Timeout` nach `deadline`
    /// (Vorgabe 30 s) — ein Test scheitert, statt zu hängen.
    func wait(deadline: Duration = .seconds(30)) async throws {
        let id = UUID()
        let timer = Task { [weak self] in
            try? await Task.sleep(for: deadline)
            guard !Task.isCancelled else { return }
            self?.expire(id)
        }
        defer { timer.cancel() }
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                // Ein Abbruch kann VOR dem Eintragen eintreffen (`onCancel` findet dann nichts): erst hier prüfen, sonst
                // bliebe die Fortsetzung bis zur Frist offen — die Hängestelle, die CI und fünfter Wiederholungslauf zeigten.
                enum Entry { case ready, cancelled, stored }
                let entry = lock.withLock { () -> Entry in
                    if open { return .ready }
                    if Task.isCancelled { return .cancelled }
                    waiters[id] = continuation
                    return .stored
                }
                switch entry {
                case .ready: continuation.resume()
                case .cancelled: continuation.resume(throwing: CancellationError())
                case .stored: break
                }
            }
        } onCancel: {
            let waiter = lock.withLock { waiters.removeValue(forKey: id) }
            waiter?.resume(throwing: CancellationError())
        }
    }

    private func expire(_ id: UUID) {
        let waiter = lock.withLock { waiters.removeValue(forKey: id) }
        waiter?.resume(throwing: Timeout())
    }
}

/// Schreibt auf, was die Attrappen des Koordinators erlebt haben.
final class CoordinatorRecorder: @unchecked Sendable {
    struct Download: Equatable { let host: String; let allowsExpensive: Bool }

    private let lock = NSLock()
    private var downloadList: [Download] = []
    private var providerList: [(playlist: UUID, allowsExpensive: Bool)] = []
    private var logList: [String] = []
    private var inFlightCount = 0
    private var maxInFlightCount = 0

    var downloads: [Download] { lock.withLock { downloadList } }
    var downloadCount: Int { lock.withLock { downloadList.count } }
    var providerCalls: [(playlist: UUID, allowsExpensive: Bool)] { lock.withLock { providerList } }
    var logs: [String] { lock.withLock { logList } }
    var maxInFlight: Int { lock.withLock { maxInFlightCount } }

    func noteDownload(_ url: URL, allowsExpensive: Bool) {
        lock.withLock { downloadList.append(Download(host: url.host ?? "", allowsExpensive: allowsExpensive)) }
    }

    func notePlaylist(_ playlist: UUID, allowsExpensive: Bool) {
        lock.withLock { providerList.append((playlist, allowsExpensive)) }
    }

    func noteLog(_ line: String) { lock.withLock { logList.append(line) } }

    func enter() {
        lock.withLock {
            inFlightCount += 1
            maxInFlightCount = max(maxInFlightCount, inFlightCount)
        }
    }

    func leave() { lock.withLock { inFlightCount -= 1 } }
}

/// Wartet (mit Frist), bis eine Bedingung gilt.
func coordinatorWaitUntil(
    timeout: Duration = .seconds(10), _ condition: @Sendable () async -> Bool
) async -> Bool {
    let deadline = ContinuousClock.now + timeout
    while ContinuousClock.now < deadline {
        if await condition() { return true }
        try? await Task.sleep(for: .milliseconds(5))
    }
    return await condition()
}

/// Ein Adressspeicher, dessen Aufzählung der Fassungen scheitert (Schlüsselbund nicht lesbar).
struct UnreadableVersionsStore: EPGAddressStoring {
    let base: any EPGAddressStoring
    struct Failure: Error {}

    func save(entryID: UUID, address: String, version: UUID) throws -> UUID {
        try base.save(entryID: entryID, address: address, version: version)
    }
    func load(entryID: UUID, version: UUID) throws -> String { try base.load(entryID: entryID, version: version) }
    func versionState(entryID: UUID, version: UUID) -> EPGAddressVersionState {
        base.versionState(entryID: entryID, version: version)
    }
    func versions(entryID: UUID) throws -> [UUID] { throw Failure() }
    func delete(entryID: UUID, version: UUID) throws { try base.delete(entryID: entryID, version: version) }
    func deleteAll(entryID: UUID) throws { try base.deleteAll(entryID: entryID) }
    func purgeVersions(ofEntries entryIDs: Set<UUID>) throws -> Int { try base.purgeVersions(ofEntries: entryIDs) }
    func markPending(entryID: UUID, version: UUID) throws { try base.markPending(entryID: entryID, version: version) }
    func clearPending(entryID: UUID, version: UUID) throws { try base.clearPending(entryID: entryID, version: version) }
    func pendingWrites() throws -> [(entryID: UUID, version: UUID)] { try base.pendingWrites() }
}

/// Ein Gerät mit **offenem** Freigabeschalter, einem Cache auf demselben Container und Attrappen für Netz
/// und Anbieter. Jeder Test baut sich seine eigenen Koordinatoren (`coordinator`).
struct CoordinatorWorld {
    let device: EPGDevice
    let cache: ChannelCacheRepository
    let recorder = CoordinatorRecorder()
    static let now = EPGExternalFixtures.now

    var container: ModelContainer { device.container }

    init(gateOpen: Bool = true, device: EPGDevice? = nil) throws {
        self.device = try device ?? EPGDevice()
        cache = ChannelCacheRepository.make(modelContainer: self.device.container)
        cache.setSourcesGateForTesting(gateOpen)
        cache.setEPGAddressStoreForTesting(self.device.store)
    }

    @discardableResult
    func addExternal(name: String = "Extern", host: String = "epg.example.test") async throws -> UUID {
        try await device.repository.create(name: name, address: "https://user:pass@\(host)/guide.xml?token=geheim")
    }

    struct StoredAttempt: Equatable {
        let at: Date?
        let id: UUID?
        let word: EPGProgrammeFailureWord?
    }

    func attempt(of storeID: UUID) throws -> StoredAttempt {
        let row = try SourceMetaSelection.selectMetaRow(for: .programme, sourceID: storeID, in: ModelContext(container))
        return StoredAttempt(at: row?.lastProgrammeAttemptAt, id: row?.lastProgrammeAttemptID, word: row?.programmeFailureWord)
    }

    func titles(_ storeID: UUID) async throws -> [String] {
        try await cache.programmes(sourceID: storeID).map(\.title).sorted()
    }

    /// Der Standard-Download: schreibt auf, wartet (falls gewünscht) am Riegel — für alle Adressen oder nur für
    /// `latchedHost` — und liefert einen Feed. `failingHost` (oder `fail`) lässt ihn scheitern.
    ///
    /// `hostLatches`: ein Riegel je Host (zusätzlich); `ignoringCancellation`: Hosts, deren Riegel einen Abbruch der Task
    /// ignoriert — ein Abruf, der zu spät abgebrochen wird (mit Frist).
    func download(
        latch: CoordinatorLatch? = nil, latchedHost: String? = nil, fail: Bool = false, failingHost: String? = nil,
        count: Int = 2, delay: Duration? = nil, hostLatches: [String: CoordinatorLatch] = [:],
        ignoringCancellation: Set<String> = []
    ) -> @Sendable (URL, Int, Bool) async throws -> URL {
        let recorder = recorder
        return { url, _, allowsExpensive in
            recorder.noteDownload(url, allowsExpensive: allowsExpensive)
            recorder.enter()
            defer { recorder.leave() }
            if let hostLatch = hostLatches[url.host ?? ""] {
                if ignoringCancellation.contains(url.host ?? "") {
                    await hostLatch.waitIgnoringCancellation()
                } else {
                    try await hostLatch.wait()
                }
            }
            if let latch, latchedHost == nil || latchedHost == url.host { try await latch.wait() }
            if let delay { try await Task.sleep(for: delay) }
            if fail || failingHost == url.host { throw TransportFailure() }
            return try EPGExternalFixtures.downloaded(EPGExternalFixtures.xmltv(count: count, titlePrefix: "Extern"))
        }
    }

    /// Ein Anbieter-Abruf, der nur aufschreibt und `outcome` liefert (oder am Riegel wartet).
    func provider(
        outcome: ProgrammeRefreshOutcome = .refreshed(programmeCount: 1), latch: CoordinatorLatch? = nil
    ) -> @Sendable (UUID, Bool) async throws -> ProgrammeRefreshOutcome {
        let recorder = recorder
        return { playlist, allowsExpensive in
            recorder.notePlaylist(playlist, allowsExpensive: allowsExpensive)
            recorder.enter()
            defer { recorder.leave() }
            if let latch { try await latch.wait() }
            return outcome
        }
    }

    func dependencies(
        provider: (@Sendable (UUID, Bool) async throws -> ProgrammeRefreshOutcome)? = nil,
        download: (@Sendable (URL, Int, Bool) async throws -> URL)? = nil,
        clock: (@Sendable () -> Date)? = nil,
        catchUp: (@Sendable ([SourceSnapshot]) async throws -> Int)? = nil,
        beforeReconcileStep: (@Sendable (EPGReconcileStep) async -> Void)? = nil,
        postReadOrderEvent: (@Sendable () -> Void)? = nil,
        beforeRevocation: (@Sendable () async -> Void)? = nil,
        afterReconcileReservation: (@Sendable () -> Void)? = nil
    ) -> EPGRefreshDependencies {
        let repository = device.repository
        let recorder = recorder
        var result = EPGRefreshDependencies(
            cache: cache,
            refreshProvider: provider ?? self.provider(),
            loadAddress: { try await repository.address(entryID: $0) },
            download: download ?? self.download(),
            clock: clock ?? { CoordinatorWorld.now },
            logSink: { recorder.noteLog($0) },
            catchUp: catchUp ?? { _ in 0 }
        )
        result.beforeReconcileStep = beforeReconcileStep
        result.postReadOrderEvent = postReadOrderEvent
        result.beforeRevocation = beforeRevocation
        result.afterReconcileReservation = afterReconcileReservation
        return result
    }

    func coordinator(
        provider: (@Sendable (UUID, Bool) async throws -> ProgrammeRefreshOutcome)? = nil,
        download: (@Sendable (URL, Int, Bool) async throws -> URL)? = nil,
        clock: (@Sendable () -> Date)? = nil,
        catchUp: (@Sendable ([SourceSnapshot]) async throws -> Int)? = nil,
        beforeReconcileStep: (@Sendable (EPGReconcileStep) async -> Void)? = nil,
        postReadOrderEvent: (@Sendable () -> Void)? = nil,
        beforeRevocation: (@Sendable () async -> Void)? = nil
    ) -> EPGRefreshCoordinator {
        EPGRefreshCoordinator(
            container: container,
            dependencies: dependencies(
                provider: provider, download: download, clock: clock, catchUp: catchUp,
                beforeReconcileStep: beforeReconcileStep, postReadOrderEvent: postReadOrderEvent,
                beforeRevocation: beforeRevocation
            )
        )
    }
}

/// Zwei Quellen mit festen Hosts; die erste hält am Riegel.
struct CoordinatorPair {
    let world: CoordinatorWorld
    let first: UUID
    let second: UUID
    let latch = CoordinatorLatch()
    static let firstHost = "erste.example.test"
    static let secondHost = "zweite.example.test"

    init() async throws {
        world = try CoordinatorWorld()
        first = try await world.addExternal(name: "Erste", host: CoordinatorPair.firstHost)
        second = try await world.addExternal(name: "Zweite", host: CoordinatorPair.secondHost)
    }

    /// Ein Koordinator, dessen Abruf der ersten Quelle am Riegel wartet.
    func coordinator() -> EPGRefreshCoordinator {
        world.coordinator(download: world.download(latch: latch, latchedHost: CoordinatorPair.firstHost))
    }
}

func coordinatorAwaitRunning(_ coordinator: EPGRefreshCoordinator, _ target: EPGRefreshTarget) async -> Bool {
    await coordinatorWaitUntil { await coordinator.queueSnapshot().running == target }
}

func coordinatorAwaitWishes(_ coordinator: EPGRefreshCoordinator, _ target: EPGRefreshTarget, _ count: Int) async -> Bool {
    await coordinatorWaitUntil { await coordinator.wishCount(for: target) == count }
}
