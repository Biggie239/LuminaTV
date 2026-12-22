import Foundation
import Testing
import IPTVModels
@testable import IPTVSync
@testable import IPTVDownloads

/// **Wem ein Nachzügler-Merker gehört** (B-719).
///
/// Der Merker behauptet „zu diesem Fehler ist eine Wechselmeldung unterwegs". Diese Tests halten
/// fest, dass er nur dem Fehler gehört, der die Zeile **tatsächlich** hat scheitern lassen — und
/// nicht einem abgehängten Altversuch, dessen Scheitern die Zeile unberührt ließ. Sonst reihte
/// eine spätere Pfadmeldung ein fremdes Scheitern wieder ein, und das kostete einen vollständigen
/// Neudownload.
///
/// Die Reihenfolge-Ränder desselben Mechanismus stehen in `DownloadNetworkSwitchOrderingTests`,
/// die Wiedereinreihung selbst in `DownloadNetworkSwitchRequeueTests`.
struct DownloadFailureMarkerOwnershipTests {

    /// **Ein abgehängter Altversuch hinterlässt keinen Merker.**
    ///
    /// Die Kette ist real und nicht konstruiert: Ein Versuch A überlebt als gehaltener Altversuch
    /// einen Kaltstart, der Scheduler prägt B, und As nachgereichter Dateibeweis befördert **A**
    /// zum Speicherkandidaten — B bleibt dabei der aktive Systemauftrag, wird aber von niemandem
    /// abgebrochen. Scheitert B jetzt transportseitig, ließ das die Zeile unberührt; sie steht
    /// weiter auf `finishing`.
    ///
    /// Vorher lag trotzdem ein Merker unter der Zeile. Scheiterte danach das Speichern von A, sah
    /// die verspätete Pfadmeldung eine `failed`-Zeile und reihte diesen **fremden** Fehler wieder
    /// ein: ein vollständiger Neudownload wegen eines Ablageproblems, das kein Netzwechsel war.
    @Test func derFehlerEinesAbgehaengtenAltversuchsHinterlaesstKeinenMerker() async throws {
        let harness = try DownloadHarness()
        let row = try await harness.enqueue(allowsCellular: true)
        let alt = UUID()
        // A überlebt als gehaltener Altversuch: verdrängt angefordert, Auftrag beim Kaltstart weg.
        try await harness.registry.apply(.claimed(attemptID: alt), to: row.id)
        try await harness.registry.apply(
            .taskStarted(attemptID: alt, expectedByteCount: nil), to: row.id
        )
        try await harness.registry.apply(.preemptionRequested(attemptID: alt), to: row.id)
        await harness.transport.setAlive([:])
        let task = Task { await harness.coordinator.run() }
        defer { harness.transport.finish(); task.cancel() }

        await harness.coordinator.networkClassChanged(.expensive)
        var aktiv: UUID?
        await waitUntil("Der Ersatzversuch läuft") {
            guard let snapshot = try? await harness.snapshot(row.id),
                  snapshot.status == .downloading, snapshot.currentAttemptID != alt else {
                return false
            }
            aktiv = snapshot.currentAttemptID
            return true
        }
        let neu = try #require(aktiv)

        // As Datei taucht nach: A wird Speicherkandidat, B bleibt der lebende Auftrag.
        try await harness.registry.apply(
            .fileStaged(attemptID: alt, containerExtension: "mp4"), to: row.id
        )
        #expect(try await harness.snapshot(row.id)?.status == .finishing)

        // Und jetzt scheitert B — an der Zeile ändert das nichts.
        harness.transport.emit(.transferFailed(attemptID: neu, reason: .networkUnavailable))
        await waitUntil("Der gescheiterte Altversuch ist verarbeitet") {
            await harness.coordinator.activeAttempt == nil
        }
        #expect(
            await harness.coordinator.pendingFailureRequeues.isEmpty,
            "Ein Fehler, der die Zeile gar nicht scheitern ließ, hat einen Merker hinterlassen."
        )

        // Das Speichern von A scheitert — ein fremder Grund, der nichts mit dem Netz zu tun hat.
        try await harness.registry.apply(
            .storeFailed(attemptID: alt, reason: .storageUnavailable), to: row.id
        )
        await harness.coordinator.networkClassChanged(.unrestricted)

        try? await Task.sleep(for: .milliseconds(200))
        let danach = try #require(try await harness.snapshot(row.id))
        #expect(
            danach.status == .failed,
            "Der Netzwechsel hat einen Speicherfehler wiedereingereiht — voller Neudownload."
        )
        #expect(danach.failureReason == .storageUnavailable)
    }

    /// **Ein Netzwechsel am abgehängten Auftrag darf ihn nicht als speicherbaren Rückfall legen.**
    ///
    /// `transferFailed` verwirft einen nicht-aktuellen Versuch. Der Netzwechsel erbt den
    /// Annahmebereich, endet aber in `queued` statt `failed` — ohne historisches Ende blieb B
    /// als Rückfall liegen. Scheiterte danach das Speichern von A, wurde B wieder aktuell:
    /// ein stiller Volldownload nach einem Ablagefehler.
    @Test func derNetzwechselVerwirftEinenAbgehaengtenAltversuch() async throws {
        let harness = try DownloadHarness()
        let row = try await harness.enqueue(allowsCellular: true)
        let alt = UUID()
        try await harness.registry.apply(.claimed(attemptID: alt), to: row.id)
        try await harness.registry.apply(
            .taskStarted(attemptID: alt, expectedByteCount: nil), to: row.id
        )
        try await harness.registry.apply(.preemptionRequested(attemptID: alt), to: row.id)
        await harness.transport.setAlive([:])
        let task = Task { await harness.coordinator.run() }
        defer { harness.transport.finish(); task.cancel() }

        await harness.coordinator.networkClassChanged(.expensive)
        var aktiv: UUID?
        await waitUntil("Der Ersatzversuch läuft") {
            guard let snapshot = try? await harness.snapshot(row.id),
                  snapshot.status == .downloading, snapshot.currentAttemptID != alt else {
                return false
            }
            aktiv = snapshot.currentAttemptID
            return true
        }
        let neu = try #require(aktiv)

        try await harness.registry.apply(
            .fileStaged(attemptID: alt, containerExtension: "mp4"), to: row.id
        )
        #expect(try await harness.snapshot(row.id)?.status == .finishing)

        await harness.coordinator.networkClassChanged(.unrestricted)
        harness.transport.emit(.transferFailed(attemptID: neu, reason: .networkUnavailable))
        await waitUntil("Der abgehängte Auftrag ist verarbeitet") {
            await harness.coordinator.activeAttempt == nil
        }

        try await harness.registry.apply(
            .storeFailed(attemptID: alt, reason: .storageUnavailable), to: row.id
        )
        let danach = try #require(try await harness.snapshot(row.id))
        #expect(
            danach.status == .failed,
            "Der Netzwechsel hat den Altversuch als speicherbaren Rückfall liegen gelassen."
        )
        #expect(danach.failureReason == .storageUnavailable)
        #expect(danach.retainedAttemptIDs.isEmpty)
    }

    /// **Ein Wechsel während der Auflösung gehört zu diesem Versuch.**
    ///
    /// Die Geburt wurde bisher erst unmittelbar vor `begin` gelesen. Wechselt die Box während
    /// der Auflösung — der Aktor ist dort schon frei —, trug der Auftrag die *neue* Grenze und
    /// sein Pfadwechsel-Fehler landete als endgültiges Scheitern. Die Geburt gehört an den
    /// Anfang der Pipeline, bevor der erste Wartepunkt liegt.
    @Test func einWechselWaehrendDerAufloesungReihtWiederEin() async throws {
        let harness = try DownloadHarness()
        let gate = TestSignal()
        await harness.resolver.setGate(gate)
        let task = Task { await harness.coordinator.run() }
        defer { harness.transport.finish(); task.cancel() }

        let row = try await harness.enqueue(allowsCellular: true)
        await harness.observeNetworkClass(.expensive)
        let scheduling = Task { await harness.coordinator.schedulePass() }
        await waitUntil("Die Pipeline steht in der Auflösung") {
            await harness.resolver.callCount >= 1
        }

        harness.networkSource.record(.unrestricted)
        await gate.open()
        await scheduling.value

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

        await waitUntil("Der gekappte Versuch ist beendet") {
            guard let snapshot = try? await harness.snapshot(row.id) else { return false }
            return snapshot.status != .downloading || snapshot.currentAttemptID != attemptID
        }
        let after = try #require(try await harness.snapshot(row.id))
        #expect(
            after.status != .failed,
            "Der Wechsel während der Auflösung wurde verschluckt — die Zeile scheitert endgültig."
        )
    }
}
