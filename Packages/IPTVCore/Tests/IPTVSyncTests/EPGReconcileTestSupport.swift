import Foundation
import SwiftData
import IPTVModels
@testable import IPTVSync

/// Gerüst für die Tests des Abgleichs (B-905 PR 5c): gelöschte Quellen aus iCloud-Zeilen, Fassungen direkt im
/// Schlüsselbund, ein Schrittschreiber und das Warten auf einen leeren Abgleich — immer mit Frist.
extension EPGDevice {
    /// Legt `count` gelöschte Quellen an, wie CloudKit sie lieferte (`create` und `delete`, ohne Fassung), und
    /// schreibt je Quelle `versionsEach` Fassungen **direkt** ins Schlüsselbund (späte oder verwaiste Fassungen).
    @discardableResult
    func addDeletedSources(count: Int, versionsEach: Int = 1) async throws -> [(entry: UUID, versions: [UUID])] {
        var rows: [EPGChangeRow] = []
        var created: [(entry: UUID, versions: [UUID])] = []
        for index in 0..<count {
            let entry = UUID()
            rows.append(epgRow(.create, entry, at: Double(index), name: "Alt \(index)", version: UUID(), flag: true, index: index))
            rows.append(epgRow(.delete, entry, counter: 1, at: Double(index) + 0.5))
            created.append((entry, (0..<versionsEach).map { _ in injectVersion(entry: entry) }))
        }
        try await deliver(rows)
        return created
    }

    /// Eine Fassung ohne Zeile — wie eine, die ein anderes Gerät eben erst übertragen hat.
    @discardableResult
    func injectVersion(entry: UUID, address: String = "https://spaet.example.test/guide.xml") -> UUID {
        let version = UUID()
        backend.inject(account: EPGAddressAccount.version(entryID: entry, version: version), data: Data(address.utf8))
        return version
    }

    func hasVersion(_ entry: UUID, _ version: UUID) -> Bool {
        backend.snapshot()[EPGAddressAccount.version(entryID: entry, version: version)] != nil
    }

    var versionAccounts: [String] { ((try? backend.accounts()) ?? []).filter { $0.hasPrefix(EPGAddressAccount.versionPrefix) } }

    /// Anzahl der Sendungszeilen unter dieser Kennung — auch unsichtbare. Frischer Kontext.
    func programmeRows(_ storeID: UUID) throws -> Int {
        let owner: UUID? = storeID
        return try ModelContext(container).fetchCount(
            FetchDescriptor<CachedProgramme>(predicate: #Predicate { $0.sourceID == owner })
        )
    }
}

extension AdoptionFixture {
    /// Ein Koordinator auf dem Gerät dieser Playlist — mit Attrappen für Netz und Anbieter und dem Cache der Fixture
    /// (Freigabeschalter offen, Adressspeicher dieses Geräts).
    func coordinator(
        catchUp: (@Sendable ([SourceSnapshot]) async throws -> Int)? = nil,
        beforeReconcileStep: (@Sendable (EPGReconcileStep) async -> Void)? = nil,
        postReadOrderEvent: (@Sendable () -> Void)? = nil,
        beforeRevocation: (@Sendable () async -> Void)? = nil,
        download: (@Sendable (URL, Int, Bool) async throws -> URL)? = nil,
        provider: (@Sendable (UUID, Bool) async throws -> ProgrammeRefreshOutcome)? = nil,
        loadAddress: (@Sendable (UUID) async throws -> String?)? = nil
    ) -> EPGRefreshCoordinator {
        let repository = device.repository
        var dependencies = EPGRefreshDependencies(
            cache: cache,
            refreshProvider: provider ?? { _, _ in .nothingToWrite },
            loadAddress: loadAddress ?? { try await repository.address(entryID: $0) },
            download: download ?? { _, _, _ in
                try EPGExternalFixtures.downloaded(EPGExternalFixtures.xmltv(count: 2, titlePrefix: "Extern"))
            },
            clock: { EPGExternalFixtures.now },
            logSink: { _ in },
            catchUp: catchUp ?? { _ in 0 }
        )
        dependencies.beforeReconcileStep = beforeReconcileStep
        dependencies.postReadOrderEvent = postReadOrderEvent
        dependencies.beforeRevocation = beforeRevocation
        return EPGRefreshCoordinator(container: container, dependencies: dependencies)
    }

    /// Schaltet den Anbieter dieser Playlist ausdrücklich aus: R2 ist fällig, solange der Bestand Sendungen hält.
    func switchProviderOff() async throws {
        try await device.repository.setProviderEnabled(playlist: playlist.id, enabled: false)
    }
}

/// Schreibt auf, welche Schritte eines Abgleichs gelaufen sind und wie oft das Schlüsselbund bis dahin aufgezählt wurde.
final class ReconcileStepRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var stepList: [EPGReconcileStep] = []
    private var enumerations: [EPGReconcileStep: Int] = [:]
    private var removals: [EPGReconcileStep: Int] = [:]
    private let backend: MemoryEPGAddressAccounts?
    var onStep: (@Sendable (EPGReconcileStep) async -> Void)?

    init(backend: MemoryEPGAddressAccounts? = nil) { self.backend = backend }

    var steps: [EPGReconcileStep] { lock.withLock { stepList } }
    /// Aufzählungen des Schlüsselbunds, die bis zum **Beginn** dieses Schritts im Gang waren.
    func enumerationsBefore(_ step: EPGReconcileStep) -> Int? { lock.withLock { enumerations[step] } }
    func removalsBefore(_ step: EPGReconcileStep) -> Int? { lock.withLock { removals[step] } }

    var hook: @Sendable (EPGReconcileStep) async -> Void {
        { [self] step in
            lock.withLock {
                stepList.append(step)
                enumerations[step] = backend?.accountsCalls
                removals[step] = backend?.removalCalls
            }
            await onStep?(step)
        }
    }
}

/// Wartet (mit Frist), bis der Abgleich des Koordinators leer ist.
func reconcileSettles(_ coordinator: EPGRefreshCoordinator, timeout: Duration = .seconds(20)) async -> Bool {
    await coordinatorWaitUntil(timeout: timeout) { await coordinator.isReconcileIdle }
}

/// Fordert einen Abgleich an und wartet mit Frist auf sein Ende.
@discardableResult
func reconcile(_ coordinator: EPGRefreshCoordinator, playlists: [SourceSnapshot] = []) async -> Bool {
    await coordinator.requestReconcile(playlists: playlists)
    return await reconcileSettles(coordinator)
}

/// Ein Zähler, den ein `@Sendable`-Haken füllen darf.
final class ReconcileCallCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0
    func bump() { lock.withLock { value += 1 } }
    var count: Int { lock.withLock { value } }
}
