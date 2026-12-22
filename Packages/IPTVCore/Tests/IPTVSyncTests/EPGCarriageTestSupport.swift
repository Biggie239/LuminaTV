import Foundation
import Testing
import IPTVModels
@testable import IPTVSync

/// Schreibt auf, was die Systemzugriffe des Trägers erlebt haben (B-905 PR 9): angemeldet, abgeschlossen, angezeigt, die
/// Meldungen an die Koordinatoren — in der Reihenfolge, in der sie eintrafen.
final class CarriageLog: @unchecked Sendable {
    private let lock = NSLock()
    private var list: [String] = []
    private var shown: [EPGSyncCarrier.Display] = []

    var events: [String] { lock.withLock { list } }
    var displays: [EPGSyncCarrier.Display] { lock.withLock { shown } }

    func add(_ event: String) { lock.withLock { list.append(event) } }
    func show(_ display: EPGSyncCarrier.Display) { lock.withLock { shown.append(display) } }

    func count(prefix: String) -> Int { events.filter { $0.hasPrefix(prefix) }.count }

    /// Die Kennung der ersten Anmeldung.
    var firstSubmittedID: String? {
        events.first { $0.hasPrefix("submit:") }.map { String($0.dropFirst("submit:".count)) }
    }

    func index(of event: String) -> Int? { events.firstIndex(of: event) }

    func waitFor(prefix: String, count wanted: Int = 1) async -> Bool {
        await coordinatorWaitUntil { self.count(prefix: prefix) >= wanted }
    }
}

extension EPGBackgroundEnd {
    /// Name im Protokoll der Tests.
    var logName: String { self == .uncarriedRuns ? "uncarried" : "all" }
}

extension EPGSyncCarrier.Hooks {
    /// Systemzugriffe, die nur aufschreiben. `accept`: Ob die Anmeldung gelingt.
    static func recording(
        _ log: CarriageLog, accept: Bool = true,
        raise: @escaping @Sendable (EPGBackgroundEnd) -> Void = { _ in },
        notify: @escaping @Sendable (EPGBackgroundEnd) async -> Void = { _ in }
    ) -> EPGSyncCarrier.Hooks {
        EPGSyncCarrier.Hooks(
            submit: { id in
                log.add("submit:\(id)")
                return accept
            },
            complete: { id, success in log.add("complete:\(id):\(success)") },
            publish: { _, display in log.show(display) },
            raiseEpochs: { ending in
                raise(ending)
                log.add("raise:\(ending.logName)")
            },
            notifyBackground: { ending in
                await notify(ending)
                log.add("notify:\(ending.logName)")
            }
        )
    }
}

extension EPGRefreshCoordinator {
    /// Test-Einblick: Trägt der Lauf dieses Ziels ein Systemauftrag? `nil`: kein Lauf.
    func isCarriedForTest(_ target: EPGRefreshTarget) -> Bool? { jobs[target]?.isCarried }

    /// Test-Einblick: Ist die Aufgabe des Abgleichs abgebrochen? `nil`: Es läuft keiner.
    var reconcileIsCancelledForTest: Bool? { reconcileTask?.isCancelled }
}

/// Ein Koordinator mit Träger über zwei Quellen; die erste hält am Riegel. Die Systemzugriffe des Trägers sind mit dem
/// Koordinator verdrahtet wie in der App (`EPGSyncBackgroundRuntime` → `EPGCoordinatorEntry`).
struct CarriageHarness {
    let pair: CoordinatorPair
    let carrier: EPGSyncCarrier
    let coordinator: EPGRefreshCoordinator
    let log: CarriageLog
    var first: EPGRefreshTarget { .external(entryID: pair.first) }
    var second: EPGRefreshTarget { .external(entryID: pair.second) }
    var recorder: CoordinatorRecorder { pair.world.recorder }

    /// `accept`: Die Anmeldung des Systemauftrags gelingt. `notifyGate`: Der Abbruch selbst wartet an diesem Riegel
    /// (eine nachgereichte Hintergrundmeldung). `beforeReconcileStep`: Haken des Abgleichs.
    init(
        accept: Bool = true, notifyGate: CoordinatorLatch? = nil,
        beforeReconcileStep: (@Sendable (EPGReconcileStep) async -> Void)? = nil
    ) async throws {
        let pair = try await CoordinatorPair()
        let carrier = EPGSyncCarrier(isOffered: { true })
        var dependencies = pair.world.dependencies(
            download: pair.world.download(latch: pair.latch, latchedHost: CoordinatorPair.firstHost),
            beforeReconcileStep: beforeReconcileStep
        )
        dependencies.carrier = carrier
        let coordinator = EPGRefreshCoordinator(container: pair.world.container, dependencies: dependencies)
        let log = CarriageLog()
        carrier.install(.recording(
            log, accept: accept,
            raise: { coordinator.markBackground(ending: $0) },
            notify: { _ in
                await notifyGate?.waitIgnoringCancellation()
                await coordinator.applyBackgroundFloors()
            }
        ))
        self.pair = pair
        self.carrier = carrier
        self.coordinator = coordinator
        self.log = log
    }

    /// Ein getragener Handstart wie der Knopf: unter einem Trageschein, die Epoche der Art beim Auslösen.
    func carriedSync(_ target: EPGRefreshTarget) -> Task<EPGRunResult?, Never> {
        let (carrier, coordinator) = (carrier, coordinator)
        return Task {
            await carrier.carry(
                epoch: { coordinator.admissionEpoch(carried: true) },
                work: { since in await coordinator.syncNow(target, since: since, carried: true) }
            ) ?? nil
        }
    }

    /// „Alle jetzt“ wie der Knopf.
    func carriedSyncAll() -> Task<[EPGRunReport]?, Never> {
        let (carrier, coordinator) = (carrier, coordinator)
        return Task {
            await carrier.carry(
                epoch: { coordinator.admissionEpoch(carried: true) },
                work: { since in (try? await coordinator.syncAllNow(activePlaylist: nil, since: since, carried: true)) ?? [] }
            )
        }
    }

    /// Ein offener Trageschein, der nichts tut, bis `release` geöffnet wird.
    func holdLease() -> (release: CoordinatorLatch, task: Task<Void, Never>) {
        let latch = CoordinatorLatch()
        let carrier = carrier
        return (latch, Task { _ = await carrier.carry { try? await latch.wait() } })
    }

    /// Wie `holdLease`, kehrt aber erst zurück, wenn der Schein zugelassen ist und zählt (die Arbeit unter dem Schein hat
    /// begonnen). Ohne dieses Warten könnte ein anderer Schein enden, bevor dieser zählt. `nil`, wenn der
    /// Schein innerhalb der Frist nicht zugelassen wurde; die Aufgabe läuft dann ins Leere und wird abgebrochen.
    func holdAdmittedLease() async -> (release: CoordinatorLatch, task: Task<Void, Never>)? {
        let (release, admitted) = (CoordinatorLatch(), CoordinatorLatch())
        let carrier = carrier
        let task = Task {
            _ = await carrier.carry {
                admitted.openUp()
                try? await release.wait()
            }
        }
        guard await coordinatorWaitUntil({ admitted.isOpen }) else {
            task.cancel()
            return nil
        }
        return (release, task)
    }

    /// Das System startet den angemeldeten Auftrag.
    @discardableResult
    func attach() async -> String? {
        guard await log.waitFor(prefix: "submit:"), let id = log.firstSubmittedID else {
            Issue.record("der Auftrag wurde nicht angemeldet")
            return nil
        }
        #expect(carrier.systemDidStart(id: id), "der Auftrag wird angenommen")
        return id
    }

    func idle() async -> Bool {
        let coordinator = coordinator
        return await coordinatorWaitUntil {
            let snapshot = await coordinator.queueSnapshot()
            return snapshot.running == nil && snapshot.queued.isEmpty
        }
    }

    /// Wartet, bis die Meldung an die Koordinatoren (Abbruch) gelaufen ist.
    func waitForNotify(_ ending: EPGBackgroundEnd) async -> Bool { await log.waitFor(prefix: "notify:\(ending.logName)") }
}
