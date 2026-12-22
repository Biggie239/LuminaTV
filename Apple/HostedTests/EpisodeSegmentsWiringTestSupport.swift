import Foundation
import SwiftData
import Testing
import IPTVModels
@testable import IPTVSync
@testable import IPTVMetadata
@testable import IPTVPlayer_iOS

/// Gemeinsame Bausteine der Verdrahtungstests (B-907 PR 5b): der echte Dienst über einem In-Memory-Container,
/// ein Zähl-Transport ohne Netz und das **eine Freigabefenster** der App (`EpisodeSegmentClearance`).

/// Hält einen Abschnitt synchron fest: Der Haken meldet `arrived` und wartet auf `release()`. Läuft auf dem Thread
/// der haltenden Aufgabe (zum Beispiel im Inventar des Dienst-Actors); der Test selbst blockiert nie.
final class WiringHeldSection: @unchecked Sendable {
    private let arrivedSignal = DispatchSemaphore(value: 0)
    private let releaseSignal = DispatchSemaphore(value: 0)
    private let lock = NSLock()
    private var entries = 0
    private var arrived = false
    private let holdOnEntry: Int

    /// Hält beim `holdOnEntry`-ten Betreten (ab 1); frühere und spätere laufen durch.
    init(holdOnEntry: Int = 1) { self.holdOnEntry = holdOnEntry }

    /// Der Haken (vom Dienst gerufen).
    func enter() {
        let entry = lock.withLock { () -> Int in
            entries += 1
            return entries
        }
        guard entry == holdOnEntry else { return }
        lock.withLock { arrived = true }
        arrivedSignal.signal()
        releaseSignal.wait()
    }

    /// Wartet (gedeckelt), ohne den Test zu blockieren, bis ein Abschnitt festgehalten wird.
    func waitUntilArrived() async -> Bool {
        let arrivedSignal = arrivedSignal
        return await withCheckedContinuation { continuation in
            DispatchQueue.global().async {
                continuation.resume(returning: arrivedSignal.wait(timeout: .now() + 20) == .success)
            }
        }
    }

    /// `true`, sobald ein Abschnitt festgehalten wird (ohne Fortsetzung, zum Abfragen aus einer Warteschleife).
    var hasArrived: Bool { lock.withLock { arrived } }

    func release() { releaseSignal.signal() }
}

/// Hält Antworten des Zähl-Transports an, bis `open()` kommt (offen gehaltene Antwort).
actor WiringResponseGate {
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

/// Zählt Vorbereitung und Start; antwortet mit „nichts gefunden“. Es gibt kein Netz.
final class WiringCountingTransport: @unchecked Sendable {
    private let lock = NSLock()
    private var preparedCount = 0
    private var startedCount = 0
    private var gate: WiringResponseGate?
    private var responseData = Data(
        #"{"intro":null,"recap":null,"outro":null,"post_credits":null,"no_intro":false,"no_recap":false,"no_outro":false}"#.utf8
    )

    /// Ab jetzt antwortet der Transport erst nach `open()` des zurückgegebenen Tors.
    func holdResponses() -> WiringResponseGate {
        let held = WiringResponseGate()
        lock.withLock { gate = held }
        return held
    }

    /// Überschreibt die Antwortdaten für gezielte Tests (zum Beispiel ein echtes Intro-Segment).
    func setResponseData(_ data: Data) {
        lock.withLock { responseData = data }
    }

    var prepared: Int { lock.withLock { preparedCount } }
    var started: Int { lock.withLock { startedCount } }

    var transport: IntroDBTransport {
        IntroDBTransport { [self] _ in
            let (held, payload) = lock.withLock { () -> (WiringResponseGate?, Data) in
                preparedCount += 1
                return (gate, responseData)
            }
            return IntroDBTransport.Call(
                start: { [self] in lock.withLock { startedCount += 1 } },
                response: {
                    await held?.wait()
                    return IntroDBTransport.Response(statusCode: 200, data: payload)
                }
            )
        }
    }
}

struct WiringBed {
    let container: ModelContainer
    let counter = WiringCountingTransport()
    /// Das echte Fenster: online, Vordergrund, die Quelle `source` bestätigt (wie nach der Quellen-Naht).
    let clearance = EpisodeSegmentClearance()
    let enabled = WiringFlag(true)
    /// `true`: Das Lesen des Tabellen-Inventars in der Räumung scheitert.
    let inventoryFails = WiringFlag(false)
    /// Haken im Inventarzugriff des Dienstes (`action`): nicht blockierend, zum Beispiel eine Veröffentlichung oder ein
    /// Abbruch genau dann, wenn der Dienst räumt. (Ein blockierter Dienst blockierte hier den Hauptthread des Tests.)
    let inventoryHold = WiringHoldBox()
    let source = UUID()
    let defaults: UserDefaults
    let suite: String
    let service: EpisodeSegmentService

    init() throws {
        container = try ModelContainerFactory.makeInMemoryContainer()
        suite = "EpisodeSegmentsWiringHostedTests.\(UUID().uuidString)"
        guard let suiteDefaults = UserDefaults(suiteName: suite) else { throw CocoaError(.fileNoSuchFile) }
        defaults = suiteDefaults
        nonisolated(unsafe) let defaults = suiteDefaults
        let (clearance, enabled, inventoryFails, inventoryHold) = (clearance, enabled, inventoryFails, inventoryHold)
        service = EpisodeSegmentService(
            modelContainer: container, defaults: defaults, transport: counter.transport,
            isEnabled: { enabled.value }, clearance: clearance,
            beforeInventory: {
                inventoryHold.action?()
                if inventoryFails.value { throw CocoaError(.fileReadUnknown) }
            }
        )
        clearance.noteOnline(true)
        clearance.enterForeground(confirmedSources: [source])
    }

    /// Ist die Quelle für das Fenster offen (lokal)?
    func isOpen(_ id: UUID, _ need: EpisodeSegmentNeed = .local) -> Bool {
        clearance.isOpen(need, sourceID: id)
    }

    func tearDown() { defaults.removePersistentDomain(forName: suite) }

    func request(stream: String = "ep-1", withContext: Bool = true) -> EpisodeSegmentRequest {
        EpisodeSegmentRequest(
            sourceID: source, streamID: stream,
            reference: withContext ? EpisodeSegmentReference(imdbID: "tt0123456", season: 1, episode: 1) : nil
        )
    }

    @MainActor func fetch(_ request: EpisodeSegmentRequest) async {
        _ = await service.segments(for: request, permit: EpisodeSegmentPermitSource().permit())
    }

    /// Die Quellen der gespeicherten Zeitmarken-Zeilen.
    func rowSources() throws -> Set<UUID> {
        Set(try ModelContext(container).fetch(FetchDescriptor<CachedEpisodeSegments>()).map(\.sourceID))
    }

    func rowCount() throws -> Int {
        try ModelContext(container).fetchCount(FetchDescriptor<CachedEpisodeSegments>())
    }

    /// Wartet (ohne Uhr als Beweis), bis `condition` gilt; gedeckelt.
    @MainActor func eventually(_ condition: () -> Bool) async -> Bool {
        for _ in 0..<2_000 {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(5))
        }
        return false
    }

    /// Wartet, bis der Transport `count` Aufträge gestartet hat (Anfrage ist unterwegs).
    @MainActor func waitForStarts(_ count: Int) async -> Bool {
        for _ in 0..<2_000 {
            if counter.started >= count { return true }
            try? await Task.sleep(for: .milliseconds(5))
        }
        return false
    }

    /// Baut den Löschtrichter abseits des Hauptakteurs, damit gehaltene Abschnitte im Repository den Hauptthread
    /// eines Tests nicht blockieren.
    @MainActor func detachedFunnel(observer: SourceDeletionObserver) async -> SourceMutationFunnel {
        let container = container
        return await Task.detached {
            SourceMutationFunnel(
                container: container, store: ParentalSensitiveWriteJobsHostedTests.MemoryCredentialStore(),
                proceed: { true }, deletionObserver: observer
            )
        }.value
    }

    @MainActor func seededSourceAndFunnel(
        observer: SourceDeletionObserver
    ) async throws -> (id: UUID, funnel: SourceMutationFunnel) {
        let id = try await SourceRepository.make(modelContainer: container)
            .add(kind: .m3uURL, displayName: "Löschen", credentialRef: nil)
        clearance.publishSources([source, id])
        return (id, await detachedFunnel(observer: observer))
    }

    /// Führt eine lokale Löschung unter aktivem Reset aus — sie scheitert garantiert.
    @MainActor func failingDelete(funnel: SourceMutationFunnel, sourceID: UUID) async -> SourceDeleteResult {
        let quiesce = ActivityQuiesce()
        return await ActivityQuiesce.$current.withValue(quiesce) { () async -> SourceDeleteResult in
            quiesce.engage()
            defer { quiesce.release() }
            return await funnel.delete(sourceID: sourceID, credentialHint: nil)
        }
    }

    /// Startet eine offene Anfrage für `sourceID` hinter einem angehaltenen Antwort-Tor.
    @MainActor func startHeldRequest(for sourceID: UUID) async -> (Task<Void, Never>, WiringResponseGate) {
        let gate = counter.holdResponses()
        let task = Task { @MainActor in
            await self.fetch(EpisodeSegmentRequest(
                sourceID: sourceID, streamID: "ep-removed",
                reference: EpisodeSegmentReference(imdbID: "tt0123456", season: 1, episode: 1)
            ))
        }
        _ = await waitForStarts(1)
        return (task, gate)
    }

    /// Führt die Quellen-Naht einmal gegen den echten Container aus.
    @MainActor func runSeam() async -> EpisodeSegmentSourceSyncResult? {
        let container = container
        return await EpisodeSegmentSourceSync.run(
            service: service, clearance: clearance,
            readLiveSourceIDs: { try EpisodeSegmentSourceSync.liveSourceIDs(in: container) }
        )
    }

    /// Liest die echte Quellenliste aus SwiftData (enthält noch `doomed`), lässt den lokalen Löschweg im
    /// `SourceRepository` bis nach `.didEnd` vollständig durchlaufen (ohne MainActor-Wechsel über `proceed`) und
    /// gibt erst danach den veralteten Stand zurück. `returned` belegt dem Test, dass kein Lesefehler
    /// geworfen wurde.
    nonisolated static func readThenDeleteThroughDidEnd(
        container: ModelContainer,
        doomed: UUID,
        observer: SourceDeletionObserver,
        returned: WiringFlag
    ) throws -> Set<UUID> {
        let stale = try EpisodeSegmentSourceSync.liveSourceIDs(in: container)
        let deleted = DispatchSemaphore(value: 0)
        let outcome = WiringFlag(false)
        Task.detached {
            let result = try? await SourceRepository.make(modelContainer: container)
                .delete(id: doomed, proceed: nil, observer: observer)
            if case .removed = result { outcome.value = true }
            deleted.signal()
        }
        guard stale.contains(doomed), deleted.wait(timeout: .now() + 20) == .success, outcome.value else {
            throw CocoaError(.fileReadUnknown)
        }
        returned.value = true
        return stale
    }

    /// Hält eine offene Anfrage für `doomed` offen und prüft nach Rückkehr des veralteten Lesestands (vor jeder
    /// nachgelagerten Räumung), dass `doomed` zu bleibt, die offene Antwort nichts speichert und ein frischer Abruf
    /// weder startet noch bucht.
    @MainActor func verifyStaleReadKeepsDeletedClosed(
        doomed: UUID,
        openResponse: Task<Void, Never>,
        gate: WiringResponseGate
    ) async throws -> Bool {
        guard !isOpen(doomed) else { return false }
        await gate.open()
        await openResponse.value
        guard try !rowSources().contains(doomed) else { return false }
        await fetch(EpisodeSegmentRequest(
            sourceID: doomed, streamID: "ep-removed",
            reference: EpisodeSegmentReference(imdbID: "tt0123456", season: 1, episode: 1)
        ))
        let bookings = await service.dayCount()
        let sources = try rowSources()
        return counter.started == 1 && bookings == 1 && !sources.contains(doomed)
    }
}

final class WiringFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Bool
    init(_ value: Bool) { stored = value }
    var value: Bool {
        get { lock.withLock { stored } }
        set { lock.withLock { stored = newValue } }
    }
}

/// Der Halter des Inventar-Hakens (der Dienst entsteht vor dem Test; der Haken kommt erst später).
final class WiringHoldBox: @unchecked Sendable {
    private let lock = NSLock()
    private var storedAction: (@Sendable () -> Void)?

    /// Läuft im Inventarzugriff des Dienstes (nicht blockierend, zum Beispiel ein Abbruch genau dann, wenn der Dienst
    /// räumt).
    var action: (@Sendable () -> Void)? {
        get { lock.withLock { storedAction } }
        set { lock.withLock { storedAction = newValue } }
    }
}

/// Reicht den Abbruch eines Laufs an einen Haken weiter, der auf einem anderen Thread läuft (im Dienst).
final class WiringTaskHandle: @unchecked Sendable {
    private let lock = NSLock()
    private var task: Task<EpisodeSegmentSourceSyncResult?, Never>?

    func set(_ new: Task<EpisodeSegmentSourceSyncResult?, Never>) { lock.withLock { task = new } }
    func cancel() { lock.withLock { task }?.cancel() }
}
