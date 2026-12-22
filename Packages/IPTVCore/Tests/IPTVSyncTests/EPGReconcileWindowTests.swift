import Foundation
import SwiftData
import Testing
import IPTVModels
@testable import IPTVSync

/// B-905 PR 5c — Klasse: **Die Prüfung sitzt hinter der letzten Wartestelle**, nie davor.
///
/// Alle Fenster, in denen zwischen Prüfung und Wirkung ein `await` (oder eine Sperre) liegen kann, und ihre Behandlung:
///
/// | Fenster | Behandlung | Test |
/// |---|---|---|
/// | Zulassung eines Abgleichs → Eintrag als aktiv (`scheduleReconcile`) | kein `await`; eine Sperre für Ersetzen, Anzahl der Läufe und Reservierung (`reserveReconcile`/`retireIfBusy`) | `aSwitchRightAfterTheReservation…`, `aReleaseRightAfterTheReservation…` |
/// | Ende des Abgleichs → vorgemerkte Wiederholung (`reconcileDidEnd`) | Reservierung bleibt gehalten, ersetzter Koordinator startet nichts | A-19 (`aRequestDuringARun…`) |
/// | Schritt 2 Purge: Prüfung → Löschung je Konto | beides in `performGuardedWrite(sinceEpoch:)`, ein Reset wartet auf die laufende Löschung | `anAdmittedDeletionMakesAResetWait…`, `aResetBetween…` |
/// | Schritt 5 Widerruf: Prüfung → Toreintritt (`revokeProgrammeOrder`) | nach beiden Toren erneut Besitz und Epoche (`whileAllowed`), erst dann bedingt ersetzen | `aRevocation…AfterAReplacement…`, `…AfterAResetEpoch…` |
/// | Schritt 1 Aufräumlauf, Schritt 3 Nachzug, Schritt 4 Räumen | Wirkung wird unter den Toren neu aus dem Zustand entschieden (idempotent, besitzfrei) und über `saveUnlessResetting`/`ResetGate` gesperrt — bestehende Wege, kein neues Fenster | A-04, A-12, A-14 |
/// | Start-Wiederaufnahme: Belegung → Aktorwechsel → Löschen | Belegung atomar vor dem ersten `await`; Löschen prüft In-Flight unmittelbar davor im selben synchronen Kern | A-22, A-23 |
/// | Reset-Port: Warten (`Task.sleep`) → erneute Aufzählung | jede Runde liest und prüft neu, nichts wird aus einer alten Runde gelöscht | A-25 |
@Suite(.serialized) struct EPGReconcileWindowTests {
    // MARK: - Zulassung und Eintrag als aktiv

    private final class Handoff: @unchecked Sendable {
        private let lock = NSLock()
        private var coordinator: EPGRefreshCoordinator?
        var returned: EPGRefreshCoordinator? {
            get { lock.withLock { coordinator } }
            set { lock.withLock { coordinator = newValue } }
        }
    }

    @Test func aSwitchRightAfterTheReservationNeverLosesTheReconcile() async throws {
        let first = try CoordinatorWorld()
        let second = try CoordinatorWorld()
        let handoff = Handoff()
        let steps = ReconcileStepRecorder(backend: first.device.backend)
        let dependencies = first.dependencies(beforeReconcileStep: steps.hook, afterReconcileReservation: {
            // Genau hier, nach der Zulassung und vor der Aufgabe: Wechsel zu B und zurück zu A.
            _ = EPGRefreshCoordinator.shared(container: second.container, dependencies: second.dependencies())
            handoff.returned = EPGRefreshCoordinator.shared(container: first.container, dependencies: first.dependencies())
        })
        let coordinatorA = EPGRefreshCoordinator.shared(container: first.container, dependencies: dependencies)
        defer {
            EPGRefreshCoordinator.release(container: first.container)
            EPGRefreshCoordinator.release(container: second.container)
        }

        await coordinatorA.requestReconcile(playlists: [])
        #expect(await reconcileSettles(coordinatorA))

        #expect(handoff.returned === coordinatorA, "A bleibt in der Registry: kein zweiter Koordinator für denselben Container")
        #expect(steps.steps.filter { $0 == .removeCaches }.count == 1, "genau ein Abgleich, nie zwei parallel")
        #expect(await coordinatorA.reconcileMaxOverlap == 1)
    }

    @Test func aReleaseRightAfterTheReservationNeverLosesTheReconcile() async throws {
        let first = try CoordinatorWorld()
        let handoff = Handoff()
        let steps = ReconcileStepRecorder()
        let dependencies = first.dependencies(beforeReconcileStep: steps.hook, afterReconcileReservation: {
            EPGRefreshCoordinator.release(container: first.container)
            handoff.returned = EPGRefreshCoordinator.shared(container: first.container, dependencies: first.dependencies())
        })
        let coordinatorA = EPGRefreshCoordinator.shared(container: first.container, dependencies: dependencies)
        defer { EPGRefreshCoordinator.release(container: first.container) }

        await coordinatorA.requestReconcile(playlists: [])
        #expect(await reconcileSettles(coordinatorA))

        #expect(handoff.returned === coordinatorA, "Freigeben und Zurückkehren trifft denselben Koordinator")
        #expect(await coordinatorA.reconcileMaxOverlap == 1)
    }

    // MARK: - Purge: angemeldete Löschung

    private final class OnceGate: @unchecked Sendable {
        private let entered = DispatchSemaphore(value: 0)
        private let hold = DispatchSemaphore(value: 0)
        private let lock = NSLock()
        private var count = 0
        private var done = false
        func visit() {
            let first = lock.withLock { () -> Bool in
                count += 1
                return count == 1
            }
            guard first else { return }
            entered.signal()
            _ = hold.wait(timeout: .now() + 20)
        }
        func waitUntilEntered() -> Bool { entered.wait(timeout: .now() + 10) == .success }
        func letGo() { hold.signal() }
        var finished: Bool {
            get { lock.withLock { done } }
            set { lock.withLock { done = newValue } }
        }
    }

    @Test func anAdmittedDeletionMakesAResetWaitForItsEnd() async throws {
        let world = try CoordinatorWorld()
        try await world.device.addDeletedSources(count: 4)
        let gate = ActivityQuiesce()
        let stop = OnceGate()
        world.device.backend.setOnRemoval { _ in stop.visit() }
        let steps = ReconcileStepRecorder(backend: world.device.backend)
        let coordinator = world.coordinator(beforeReconcileStep: steps.hook)
        await ActivityQuiesce.$current.withValue(gate) { await coordinator.requestReconcile(playlists: []) }
        let entered = await Task.detached { stop.waitUntilEntered() }.value
        let runs = await coordinator.reconcileRunCount
        #expect(entered, "die erste Löschung ist angemeldet und läuft (Schritte: \(steps.steps), Läufe: \(runs))")

        // Der Reset beginnt jetzt: Er muss auf die laufende Löschung warten (angemeldeter Schreibblock).
        DispatchQueue.global().async {
            gate.engage()
            stop.finished = true
        }
        try await Task.sleep(for: .milliseconds(200))
        #expect(!stop.finished, "der Reset wartet auf die laufende Löschung")

        stop.letGo()
        #expect(await coordinatorWaitUntil { stop.finished })
        #expect(await reconcileSettles(coordinator))
        #expect(world.device.backend.removalCalls == 1, "danach keine weitere Löschung aus dem alten Lauf")
    }

    // MARK: - Widerruf: erneute Prüfung nach dem Warten auf das Tor

    private final class Reached: @unchecked Sendable {
        private let lock = NSLock()
        private var flag = false
        var isSet: Bool { lock.withLock { flag } }
        func set() { lock.withLock { flag = true } }
    }

    private struct RunningRevocation {
        let coordinator: EPGRefreshCoordinator
        let task: Task<EPGRunResult?, Never>
        let old: EPGAdmittedOrderBox.Order
    }

    private func runningRevocation(
        _ world: CoordinatorWorld, entry: UUID, latch: CoordinatorLatch, atWindow: @escaping @Sendable () async -> Void
    ) async throws -> RunningRevocation {
        let coordinator = world.coordinator(download: world.download(latch: latch), beforeRevocation: atWindow)
        let task = Task { await coordinator.syncNow(.external(entryID: entry)) }
        #expect(await coordinatorAwaitRunning(coordinator, .external(entryID: entry)))
        #expect(await coordinatorWaitUntil { await coordinator.runningAdmittedOrder() != nil })
        let old = try #require(await coordinator.runningAdmittedOrder())
        try await world.device.repository.setEnabled(entryID: entry, enabled: false)
        return RunningRevocation(coordinator: coordinator, task: task, old: old)
    }

    @Test func aRevocationNeverReplacesTheOrderAfterAReplacementOfTheCoordinator() async throws {
        let world = try CoordinatorWorld()
        let entry = try await world.addExternal()
        let latch = CoordinatorLatch()
        let holder = Handoff()
        let rig = try await runningRevocation(world, entry: entry, latch: latch) {
            // Zwischen Schritterlaubnis und Schreibblock: Der Koordinator wird abgelöst (ohne dass der Registry-Abbruch
            // schon lief — die Registry plant ihn nur als Aktor-Aufgabe ein).
            holder.returned?.markRetired(true)
            try? await world.device.repository.setEnabled(entryID: entry, enabled: true)
        }
        holder.returned = rig.coordinator

        #expect(await reconcile(rig.coordinator))

        #expect(try world.attempt(of: entry).id == rig.old.attemptID, "unveränderte Kennung: der abgelöste Abgleich schreibt keine")
        latch.openUp()
        _ = await rig.task.value
    }

    @Test func aRevocationNeverReplacesTheOrderAfterAResetEpoch() async throws {
        let world = try CoordinatorWorld()
        let entry = try await world.addExternal()
        let latch = CoordinatorLatch()
        let gate = ActivityQuiesce()
        let rig = try await runningRevocation(world, entry: entry, latch: latch) {
            // Ein Reset beginnt und endet zwischen Schritterlaubnis und Schreibblock: nur die Epoche verrät es.
            gate.engage()
            gate.release()
            try? await world.device.repository.setEnabled(entryID: entry, enabled: true)
        }

        await ActivityQuiesce.$current.withValue(gate) { await rig.coordinator.requestReconcile(playlists: []) }
        #expect(await reconcileSettles(rig.coordinator))

        #expect(try world.attempt(of: entry).id == rig.old.attemptID, "unveränderte Kennung nach dem Epochenwechsel")
        latch.openUp()
        _ = await rig.task.value
    }
}
