import Foundation
import SwiftData
import Testing
import IPTVModels
@testable import IPTVSync

/// B-905 PR 5c — Klasse: **Jede Schlüsselbund- und Bestandswirkung des Abgleichs prüft Besitz (aktueller
/// Koordinator), Einmaligkeit und Reset-Sperre an der Schreibstelle.**
///
/// Die Wege des Abgleichs und ihre Prüfung (`EPGReconciler.run`, eine Funktion `allowed`: Abbruch, Reset-Sperre samt
/// Epoche, Besitz):
/// 1. `removeCachesForDeletedSources` — vor dem Schritt (`allowed`); darunter die bestehende Prüfung unter dem Tor.
/// 2. Purge — `allowed` vor dem Schritt **und unmittelbar vor jedem Löschen** (`purgeVersions(before:)`).
/// 3. Nachzug — `allowed` vor dem Schritt; je Kandidat `Task.checkCancellation`, je Schreiben `ResetGate`.
/// 4. Räumen — `allowed` vor dem Schritt und vor jeder Playlist; darunter Auftragsprüfung und `saveUnlessResetting`.
/// 5. Abbruchschritt — `allowed` vor dem Schritt; die bedingte Kennungsersetzung unter dem Tor.
/// 6. Ereignis — `allowed` vor dem Schritt (nur Lesen).
/// 7. Wiederaufnahme beim Start — atomare Belegung (`EPGCoordinatorEntry`), ein Löschen verwaister Fassungen ist
///    auch unter einem Reset harmlos.
@Suite(.serialized) struct EPGReconcileOwnershipTests {
    // MARK: - Besitz: Containerwechsel A → B → A

    @Test func aReplacedCoordinatorCancelsItsReconcileAndNeverRunsParallelOnReturn() async throws {
        let first = try CoordinatorWorld()
        let second = try CoordinatorWorld()
        try await first.device.addDeletedSources(count: 2)
        let latch = CoordinatorLatch()
        let steps = ReconcileStepRecorder(backend: first.device.backend)
        // Der Abgleich von A hängt am Nachzug und bemerkt keinen Abbruch (wie ein Netz- oder Schlüsselbund-Wartepunkt).
        steps.onStep = { step in if step == .catchUp { await latch.waitIgnoringCancellation() } }
        let coordinatorA = EPGRefreshCoordinator.shared(
            container: first.container, dependencies: first.dependencies(beforeReconcileStep: steps.hook)
        )
        defer {
            latch.openUp()
            EPGRefreshCoordinator.release(container: first.container)
            EPGRefreshCoordinator.release(container: second.container)
        }
        await coordinatorA.requestReconcile(playlists: [])
        #expect(await coordinatorWaitUntil { steps.steps.contains(.catchUp) })

        // Wechsel zu B: A hält einen Abgleich, gilt also nicht als leer — er wird stillgelegt, nicht fallengelassen.
        let coordinatorB = EPGRefreshCoordinator.shared(container: second.container, dependencies: second.dependencies())
        #expect(coordinatorB !== coordinatorA)
        #expect(coordinatorA.isRetired)
        #expect(await coordinatorWaitUntil { await coordinatorA.reconcileCancelled })

        // Rückkehr zu A, während sein alter Lauf noch hängt: derselbe Koordinator, nie ein Nachfolger daneben.
        let again = EPGRefreshCoordinator.shared(container: first.container, dependencies: first.dependencies())
        #expect(again === coordinatorA)

        latch.openUp()
        #expect(await reconcileSettles(coordinatorA))
        #expect(!steps.steps.contains(.clear), "der alte Lauf geht nach dem Wechsel nicht weiter")
        #expect(await coordinatorA.reconcileMaxOverlap == 1)
        // Der wiederbelebte Koordinator arbeitet danach wieder.
        #expect(await reconcile(coordinatorA))
        #expect(steps.steps.contains(.clear))
    }

    @Test func aRetiredCoordinatorAcceptsNoNewReconcile() async throws {
        let first = try CoordinatorWorld()
        let second = try CoordinatorWorld()
        let latch = CoordinatorLatch()
        let steps = ReconcileStepRecorder()
        steps.onStep = { step in if step == .purge { await latch.waitIgnoringCancellation() } }
        let coordinatorA = EPGRefreshCoordinator.shared(
            container: first.container, dependencies: first.dependencies(beforeReconcileStep: steps.hook)
        )
        defer {
            latch.openUp()
            EPGRefreshCoordinator.release(container: first.container)
            EPGRefreshCoordinator.release(container: second.container)
        }
        await coordinatorA.requestReconcile(playlists: [])
        #expect(await coordinatorWaitUntil { steps.steps.contains(.purge) })
        _ = EPGRefreshCoordinator.shared(container: second.container, dependencies: second.dependencies())

        await coordinatorA.requestReconcile(playlists: [])
        latch.openUp()
        #expect(await reconcileSettles(coordinatorA))

        #expect(await coordinatorA.reconcileRunCount == 1, "ein ersetzter Koordinator nimmt keinen neuen Abgleich an")
    }

    // MARK: - Reset-Sperre unmittelbar vor dem Löschen (A-21)

    @Test func aResetBetweenTheEnumerationAndTheFirstDeletionStopsThePurge() async throws {
        let world = try CoordinatorWorld()
        try await world.device.addDeletedSources(count: 5)
        let gate = ActivityQuiesce()
        let once = ReconcileCallCounter()
        world.device.backend.setAfterAccounts {
            once.bump()
            if once.count == 1 { gate.engage() }
        }
        let coordinator = world.coordinator()

        await ActivityQuiesce.$current.withValue(gate) { await coordinator.requestReconcile(playlists: []) }
        #expect(await reconcileSettles(coordinator))

        #expect(world.device.backend.removalCalls == 0, "nach der Aufzählung begann ein Reset: kein Löschen")
        #expect(world.device.versionAccounts.count == 5)

        // Wiederholbar: Nach dem Reset löscht der nächste Durchlauf den Rest.
        gate.release()
        world.device.backend.setAfterAccounts(nil)
        #expect(await reconcile(coordinator))
        #expect(world.device.versionAccounts.isEmpty)
    }

    @Test func aResetDuringFurtherDeletionsStopsThePurgeAtTheNextOne() async throws {
        let world = try CoordinatorWorld()
        try await world.device.addDeletedSources(count: 6)
        let gate = ActivityQuiesce()
        let removals = ReconcileCallCounter()
        world.device.backend.setOnRemoval { _ in
            removals.bump()
            if removals.count == 3 {
                // Der Reset beginnt, während die dritte Löschung läuft (angemeldeter Block): `engage` wartet auf ihr Ende,
                // aber die Epoche steigt sofort — die vierte Löschung wird nicht mehr zugelassen.
                let before = gate.epoch
                DispatchQueue.global().async { gate.engage() }
                while gate.epoch == before { usleep(200) }
            }
        }
        let coordinator = world.coordinator()

        await ActivityQuiesce.$current.withValue(gate) { await coordinator.requestReconcile(playlists: []) }
        #expect(await reconcileSettles(coordinator))

        #expect(world.device.backend.removalCalls == 3, "nach dem Epochenwechsel keine weitere Löschung aus dem alten Lauf")
        #expect(world.device.versionAccounts.count == 3)
    }
}
