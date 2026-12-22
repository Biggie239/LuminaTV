import Foundation
import Synchronization
import Testing
import IPTVModels
@testable import IPTVSync
@testable import IPTVDownloads

/// **Die Korrektur ist kein terminales Systemereignis** (B-719).
///
/// Sie lief durch dieselbe Tür wie die Endereignisse des Transports — und deren Fehlschlag
/// vergiftet zu Recht den ganzen Lauf: Quittungen gesperrt, Scheduler angehalten, damit ein Lauf,
/// der nicht mehr sicher schreiben kann, nichts Neues startet.
///
/// Für die Korrektur ist das falsch. Ihr Fehlschlag lässt kein Systemereignis unverbucht; die Zeile
/// steht dauerhaft und widerspruchsfrei auf „Fehlgeschlagen", nur eben unkorrigiert. Über die
/// falsche Tür hielt sie trotzdem alles an: Der Wecker holte die Korrektur später nach, speicherte
/// sie auch — aber gestartet wurde nichts mehr, und weil der gescheiterte Transfer der einzige
/// aktive war, kam auch kein Ereignis mehr, das den Lauf beendet und den Neuaufbau ausgelöst hätte.
/// Die Zeile stand als „wartend" für immer still.
struct DownloadFailureCorrectionWriteTests {

    /// Der Schreibschritt der Korrektur als stellbare Naht — dieselbe Bauart wie die vorhandene
    /// Naht für den finalen Löschschritt, die im Koordinator wörtlich als Testnaht für
    /// Wiederholung und Quittungssperre dokumentiert ist.
    private final class CorrectionWriteFake: Sendable {
        private let failing = Mutex(true)
        private let registry: DownloadRegistry

        init(registry: DownloadRegistry) { self.registry = registry }

        func stopFailing() { failing.withLock { $0 = false } }

        var operation: DownloadCoordinator.FailureCorrectionOperation {
            { [self] id in
                if failing.withLock({ $0 }) { throw DownloadRegistryError.invalidCurrentAttempt }
                return try await registry.apply(.failureSupersededByNetworkChange, to: id)
            }
        }
    }

    /// **Ein gescheiterter Korrektur-Schreibvorgang sperrt den Scheduler nicht.**
    ///
    /// Der Beleg kehrt zurück, der Wecker löst ihn ein — und danach läuft die Zeile auch wirklich
    /// an. Genau das war der Bruch: Gespeichert wurde, gestartet nicht.
    @Test func einFehlgeschlagenerKorrekturSchreibpfadSperrtDenSchedulerNicht() async throws {
        let harness = try DownloadHarness()
        let schreibweg = CorrectionWriteFake(registry: harness.registry)
        let coordinator = harness.coordinator(failureCorrection: schreibweg.operation)
        let task = Task { await coordinator.run() }
        defer { harness.transport.finish(); task.cancel() }

        let row = try await harness.enqueue(allowsCellular: true)
        await harness.observeNetworkClass(.expensive, on: coordinator)
        await coordinator.schedulePass()
        var attemptID: UUID?
        await waitUntil("Download startet") {
            guard let snapshot = try? await harness.snapshot(row.id),
                  snapshot.status == .downloading else { return false }
            attemptID = snapshot.currentAttemptID
            return true
        }
        harness.transport.emit(
            .transferFailed(attemptID: try #require(attemptID), reason: .networkUnavailable)
        )
        await waitUntil("Zunächst als Fehler verbucht") {
            (try? await harness.snapshot(row.id))?.status == .failed
        }

        // Der Wechsel kommt — die Einlösung scheitert dreimal am Schreibweg.
        await harness.observeNetworkClass(.unrestricted, on: coordinator)
        #expect(
            await coordinator.claimedFailureRequeues.isEmpty == false,
            "Der Beleg muss nach dem erschöpften Schreibpfad zurückgelegt worden sein."
        )
        #expect(
            await coordinator.eventPersistenceFailed == false,
            "Eine gescheiterte Korrektur ist kein unverbuchtes Systemereignis."
        )

        // Die Registry erholt sich, der Wecker feuert.
        schreibweg.stopFailing()
        await harness.deadlines.fire()

        await waitUntil("Die Zeile läuft wieder an") {
            guard let status = (try? await harness.snapshot(row.id))?.status else { return false }
            return status == .preparing || status == .downloading
        }
        let danach = try #require(try await harness.snapshot(row.id))
        #expect(
            danach.status != .failed && danach.status != .queued,
            "Die Korrektur wurde gespeichert, aber der Scheduler blieb angehalten."
        )
        #expect(await coordinator.claimedFailureRequeues.isEmpty)
    }

    /// **Der Wecker darf sich nach einem zweiten Schreibfehler nicht selbst abbestellen.**
    ///
    /// `queueRetryFired` holt die Korrektur nach und stellt bei erneutem Fehlschlag einen neuen
    /// Wecker. Der anschließende leere Scheduler-Durchlauf sah bisher genau diese neue Epoche und
    /// bestellte den Griff ab. Der Beleg blieb liegen, bis irgendwann wieder das Netz wechselte.
    @Test func derWeckerUeberlebtDenZweitenErschoepftenKorrekturSchreibweg() async throws {
        let harness = try DownloadHarness()
        let schreibweg = CorrectionWriteFake(registry: harness.registry)
        let coordinator = harness.coordinator(failureCorrection: schreibweg.operation)
        let task = Task { await coordinator.run() }
        defer { harness.transport.finish(); task.cancel() }

        let row = try await harness.enqueue(allowsCellular: true)
        await harness.observeNetworkClass(.expensive, on: coordinator)
        await coordinator.schedulePass()
        var attemptID: UUID?
        await waitUntil("Download startet") {
            guard let snapshot = try? await harness.snapshot(row.id),
                  snapshot.status == .downloading else { return false }
            attemptID = snapshot.currentAttemptID
            return true
        }
        harness.transport.emit(
            .transferFailed(attemptID: try #require(attemptID), reason: .networkUnavailable)
        )
        await waitUntil("Zunächst als Fehler verbucht") {
            (try? await harness.snapshot(row.id))?.status == .failed
        }

        await harness.observeNetworkClass(.unrestricted, on: coordinator)
        #expect(await coordinator.claimedFailureRequeues.isEmpty == false)

        // Der Wecker feuert, der Schreibweg ist immer noch rot.
        await harness.deadlines.fire()
        #expect(
            await coordinator.claimedFailureRequeues.isEmpty == false,
            "Der Beleg muss nach dem zweiten Fehlschlag weiter offen sein."
        )
        #expect(
            harness.deadlines.pendingCount >= 1,
            "Der Wecker hat sich selbst abbestellt — die Korrektur wartet jetzt endlos."
        )

        schreibweg.stopFailing()
        await harness.deadlines.fire()
        await waitUntil("Die Zeile läuft nach der Erholung wieder an") {
            guard let status = (try? await harness.snapshot(row.id))?.status else { return false }
            return status == .preparing || status == .downloading
        }
        #expect(await coordinator.claimedFailureRequeues.isEmpty)
    }
}
