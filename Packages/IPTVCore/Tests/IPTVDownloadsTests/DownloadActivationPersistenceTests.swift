import Foundation
import Testing
import IPTVModels
@testable import IPTVSync
@testable import IPTVDownloads

/// Fehler an der dauerhaften Grenze des Aktivierungs-Neustarts. Getrennt von den Lifecycle-
/// Reihenfolgen, damit beide Suiten je eine Verantwortung und eine überschaubare Größe behalten.
@Suite struct DownloadActivationPersistenceTests {

    private func coordinator(
        for harness: DownloadHarness,
        activationOperations: DownloadActivationRestartOperationsFake
    ) -> DownloadCoordinator {
        DownloadCoordinator(
            registry: harness.registry,
            fileStore: harness.fileStore,
            transport: harness.transport,
            resolver: harness.resolver,
            sources: harness.sources,
            deadlines: harness.deadlines,
            redirects: harness.redirects,
            synthesizer: harness.synthesizer,
            removalRequest: { id in try await harness.registry.requestRemoval(id: id) },
            activationAttemptLookup: { attemptID in
                try await activationOperations.lookup(attemptID: attemptID)
            },
            activationRestartRequest: { attemptID, rowID in
                try await activationOperations.requestRestart(attemptID: attemptID, rowID: rowID)
            },
            activationWithdrawalRequest: { attemptID, rowID in
                try await activationOperations.requestWithdrawal(
                    attemptID: attemptID, rowID: rowID
                )
            }
        )
    }

    private func startDownloading(
        _ harness: DownloadHarness, coordinator: DownloadCoordinator
    ) async throws -> (row: DownloadSnapshot, attempt: UUID) {
        let row = try await harness.enqueue(streamID: "movie-1")
        await coordinator.setAppActive(false)
        await coordinator.networkClassChanged(.unrestricted)
        await coordinator.schedulePass()
        var attemptID: UUID?
        await waitUntil("Der Download startet") {
            guard let snapshot = try? await harness.snapshot(row.id),
                  snapshot.status == .downloading,
                  let attempt = snapshot.currentAttemptID else { return false }
            attemptID = attempt
            return true
        }
        return (row, try #require(attemptID))
    }

    /// Ein vorübergehend unlesbarer Bestand darf die einzige Neustart-Absicht nicht verbrauchen.
    /// Der bestehende Queue-Wecker versucht dieselbe Zusicherung nach der Störung erneut.
    @Test func aTransientLookupFailureRetriesTheActivationRestart() async throws {
        let harness = try DownloadHarness()
        let operations = DownloadActivationRestartOperationsFake(registry: harness.registry)
        let coordinator = coordinator(for: harness, activationOperations: operations)
        let task = Task { await coordinator.run() }
        defer { harness.transport.finish(); task.cancel() }

        let (_, attempt) = try await startDownloading(harness, coordinator: coordinator)
        await harness.transport.setReceivedByteCount(0, for: attempt)
        await operations.failNextLookups(1)

        await coordinator.setAppActive(true)

        #expect(await harness.transport.cancelledAttempts.isEmpty)
        #expect(await coordinator.activeAttempt?.activationRestart == .needed)
        #expect(harness.deadlines.pendingCount == 1)

        // Ein normaler, sauberer Scheduler-Durchlauf löst den fehlgeschlagenen Aktivierungs-
        // Übergang nicht. Er darf dessen einzigen Wiederanlauf deshalb nicht abbestellen.
        await coordinator.schedulePass()
        #expect(harness.deadlines.pendingCount == 1)

        await harness.deadlines.fire()

        await waitUntil("Der Neustart wird nach dem Lesefehler wiederholt") {
            await harness.transport.cancelledAttempts.contains(attempt)
        }
    }

    /// Auch drei ausgeschöpfte Schreibversuche sind kein endgültiges Verwerfen der Absicht. Der
    /// nächste gedeckelte Queue-Anlauf probiert die persistente Zustandsänderung erneut.
    @Test func aTransientWriteFailureRetriesTheActivationRestart() async throws {
        let harness = try DownloadHarness()
        let operations = DownloadActivationRestartOperationsFake(registry: harness.registry)
        let coordinator = coordinator(for: harness, activationOperations: operations)
        let task = Task { await coordinator.run() }
        defer { harness.transport.finish(); task.cancel() }

        let (_, attempt) = try await startDownloading(harness, coordinator: coordinator)
        await harness.transport.setReceivedByteCount(0, for: attempt)
        await operations.failNextRestartRequests(3)

        await coordinator.setAppActive(true)

        #expect(await harness.transport.cancelledAttempts.isEmpty)
        #expect(await coordinator.activeAttempt?.activationRestart == .needed)
        #expect(harness.deadlines.pendingCount == 1)

        await harness.deadlines.fire()

        await waitUntil("Der Neustart wird nach dem Schreibfehler wiederholt") {
            await harness.transport.cancelledAttempts.contains(attempt)
        }
    }

    /// Die Zeile darf inzwischen Mobilfunk erlauben, ohne dass der bereits laufende WLAN-Auftrag
    /// seine tatsächliche Session wechselt. Der Rückweg muss diese Systemwahrheit behalten.
    @Test func aWithdrawnActivationRestartKeepsTheActualSessionPool() async throws {
        let harness = try DownloadHarness()
        let task = Task { await harness.coordinator.run() }
        defer { harness.transport.finish(); task.cancel() }

        let (row, attempt) = try await startDownloading(
            harness, coordinator: harness.coordinator
        )
        await harness.coordinator.allowCellularForWaitingDownloads()
        #expect(try await harness.snapshot(row.id)?.allowsCellular == true)
        await harness.transport.setReceivedByteCount(4_096, for: attempt)

        await harness.setAppActive(true)

        #expect(await harness.coordinator.activeAttempt?.pool == .wifiOnly)
        #expect(try await harness.snapshot(row.id)?.status == .downloading)
    }

    // MARK: - Gewöhnliche Verdrängungs-Rücknahme

    /// **Die Nachhol-Marke überlebt eine Rücknahme, die keine Bytes gesehen hat.**
    ///
    /// `recordPreemptionWithdrawal` ist die gemeinsame Nachbedingung. Der Aktivierungsweg
    /// erreicht sie erst, nachdem `cancelIfWithoutBytes` Bytes nachgewiesen hat. Der
    /// gewöhnliche Verdrängungsweg erreicht sie auch, wenn der Bestand nach dem Speichern
    /// unlesbar ist oder der Wartende in der Lücke verschwindet — ohne jeden Byte-Check.
    /// Würde die Marke dort fallen, bliebe ein Null-Byte-Auftrag im Hintergrund liegen,
    /// bis die 24-Stunden-Frist greift. Genau das ist der Alltagsfall von B-684.
    @Test func anOrdinaryPreemptionWithdrawalKeepsTheActivationRestartIntent() async throws {
        let harness = try DownloadHarness()
        let task = Task { await harness.coordinator.run() }
        defer { harness.transport.finish(); task.cancel() }

        let (row, attempt) = try await startDownloading(
            harness, coordinator: harness.coordinator
        )
        await harness.transport.setReceivedByteCount(0, for: attempt)
        #expect(await harness.coordinator.activeAttempt?.activationRestart == .needed)

        try await harness.registry.apply(.preemptionRequested(attemptID: attempt), to: row.id)
        let withdrawn = await harness.coordinator.withdrawPreemption(
            try #require(try await harness.snapshot(row.id)),
            attemptID: attempt,
            pool: .wifiOnly
        )
        #expect(withdrawn)
        #expect(try await harness.snapshot(row.id)?.status == .downloading)
        #expect(await harness.coordinator.activeAttempt?.activationRestart == .needed)

        await harness.coordinator.setAppActive(true)
        #expect(await harness.transport.cancelledAttempts == [attempt])
    }

    /// **Die Frist, die Bytes gesehen hat, verbraucht die Marke.**
    ///
    /// Die Erste-Byte-Frist teilt sich die Rücknahme mit der gewöhnlichen Verdrängung. Kommen
    /// zwischen Prüfung und Abbruch doch Bytes, ist die Nachhol-Absicht widerlegt — dieselbe
    /// Aussage wie auf dem Aktivierungsweg. Bliebe die Marke stehen, speicherte das nächste
    /// Aktivwerden eine zweite Verdrängung; scheitert deren Rücknahme, bleibt ein gesunder
    /// Transfer auf `preempting` und lehnt Fortschritt ab.
    @Test func aFirstByteDeadlineThatProvesProgressConsumesTheActivationRestartIntent() async throws {
        let harness = try DownloadHarness()
        let task = Task { await harness.coordinator.run() }
        defer { harness.transport.finish(); task.cancel() }

        let row = try await harness.enqueue(streamID: "movie-1", allowsCellular: true)
        await harness.coordinator.setAppActive(false)
        await harness.coordinator.networkClassChanged(.expensive)
        var attemptID: UUID?
        await waitUntil("Der Mobilfunk-Download startet") {
            guard let snapshot = try? await harness.snapshot(row.id),
                  snapshot.status == .downloading,
                  let attempt = snapshot.currentAttemptID else { return false }
            attemptID = attempt
            return true
        }
        let attempt = try #require(attemptID)
        #expect(await harness.coordinator.activeAttempt?.activationRestart == .needed)

        await harness.transport.setBytesArrivingAfterFirstQuery(4_096, for: attempt)
        await harness.deadlines.fire()
        await waitUntil("Die Zurueckstellung ist zurueckgenommen") {
            (try? await harness.snapshot(row.id))?.status == .downloading
        }

        #expect(await harness.coordinator.activeAttempt?.activationRestart == .notNeeded)
        #expect(try await harness.snapshot(row.id)?.currentAttemptID == attempt)

        await harness.coordinator.setAppActive(true)
        #expect(await harness.transport.cancelledAttempts.isEmpty)
        #expect(try await harness.snapshot(row.id)?.status == .downloading)
        #expect(await harness.coordinator.activeAttempt?.activationRestart == .notNeeded)
    }

    /// Kommen zwischen Neustart-Anforderung und Abbruch doch Bytes, muss die Rücknahme dauerhaft
    /// gelingen. Ein vorübergehender Schreibfehler darf weder die Absicht noch den Platz verlieren.
    @Test func aFailedActivationWithdrawalIsRetried() async throws {
        let harness = try DownloadHarness()
        let operations = DownloadActivationRestartOperationsFake(registry: harness.registry)
        let coordinator = coordinator(for: harness, activationOperations: operations)
        let task = Task { await coordinator.run() }
        defer { harness.transport.finish(); task.cancel() }

        let (row, attempt) = try await startDownloading(harness, coordinator: coordinator)
        await harness.transport.setReceivedByteCount(4_096, for: attempt)
        await operations.failNextWithdrawalRequests(3)

        await coordinator.setAppActive(true)

        #expect(try await harness.snapshot(row.id)?.status == .preempting)
        #expect(await coordinator.activeAttempt?.activationRestart == .withdrawalNeeded)
        #expect(harness.deadlines.pendingCount == 1)

        await harness.deadlines.fire()

        #expect(try await harness.snapshot(row.id)?.status == .downloading)
        #expect(await coordinator.activeAttempt?.activationRestart == .notNeeded)
        #expect(await coordinator.activeAttempt?.pool == .wifiOnly)
    }

    // MARK: - Rückkehr in den Hintergrund während des Neustarts

    /// **Die andere Hälfte derselben Regel.** Bei AKTIVER App ist der Wecker der einzige Rückweg
    /// einer liegen gebliebenen Neustart-Absicht — ein sauber beendeter Auswahl-Durchlauf darf ihn
    /// dann nicht abbestellen.
    ///
    /// Beide Hälften stehen bewusst nebeneinander: Genau an dieser Unterscheidung war die Regel
    /// schon einmal in zwei auseinanderlaufende Fassungen zerfallen — die eine schützte den Wecker
    /// auch bei inaktiver App, wo er nichts ausrichtet, und liess einen störungsfreien
    /// Hintergrund-Durchlauf mit einem scharfen Wecker zurück.
    @Test func aSuccessfulPassMustNotCancelTheRetryOfAPendingActivationRestart() async throws {
        let harness = try DownloadHarness()
        let operations = DownloadActivationRestartOperationsFake(registry: harness.registry)
        let coordinator = coordinator(for: harness, activationOperations: operations)
        let task = Task { await coordinator.run() }
        defer { harness.transport.finish(); task.cancel() }

        let (_, attempt) = try await startDownloading(harness, coordinator: coordinator)
        await harness.transport.setReceivedByteCount(0, for: attempt)
        await operations.failNextRestartRequests(3)

        await coordinator.setAppActive(true)
        #expect(await coordinator.activeAttempt?.activationRestart == .needed)
        #expect(harness.deadlines.pendingCount == 1)

        // Ein sauberer Auswahl-Durchlauf bei aktiver App — er darf den Rückweg der Absicht nicht
        // mitnehmen.
        await coordinator.schedulePass()
        #expect(harness.deadlines.pendingCount == 1)
    }

    /// **Wandert die App zurück in den Hintergrund, bevor irgendetwas gespeichert ist, wird der
    /// Neustart abgebrochen — und die Absicht bleibt unverbraucht.**
    ///
    /// Ohne diesen Abstieg liefe der Neustart durch, obwohl sein Ergebnis von vornherein
    /// gegenstandslos wäre: Der Ersatzauftrag entstünde wieder im Hintergrund und wäre wieder
    /// aufschiebbar. Entscheidend ist die zweite Hälfte des Tests — die Absicht darf dabei nicht
    /// verloren gehen, sonst hinge der Download bis zur 24-Stunden-Frist.
    @Test func anActivationRestartAbortedByReturningInactivityKeepsTheIntent() async throws {
        let harness = try DownloadHarness()
        let operations = DownloadActivationRestartOperationsFake(registry: harness.registry)
        let coordinator = coordinator(for: harness, activationOperations: operations)
        let task = Task { await coordinator.run() }
        defer { harness.transport.finish(); task.cancel() }

        let (row, attempt) = try await startDownloading(harness, coordinator: coordinator)
        await harness.transport.setReceivedByteCount(0, for: attempt)

        // Das Tor hält den Durchlauf im Nachschlag an — vor jedem dauerhaften Schritt.
        let tor = TestSignal()
        await operations.setLookupGate(tor)
        let aktivierung = Task { await coordinator.setAppActive(true) }
        await waitUntil("Der Neustart haengt im Nachschlag") {
            await operations.isWaitingInLookup
        }

        // Und genau jetzt geht die App zurück in den Hintergrund.
        await coordinator.setAppActive(false)
        await tor.open()
        await aktivierung.value

        // Nichts gespeichert, nichts abgebrochen — und die Absicht liegt unverbraucht bereit.
        #expect(await harness.transport.cancelledAttempts.isEmpty)
        #expect(try await harness.snapshot(row.id)?.status == .downloading)
        #expect(await coordinator.activeAttempt?.activationRestart == .needed)

        // Die Probe aufs Exempel: Das nächste Aktivwerden holt ihn nach.
        await coordinator.setAppActive(true)
        #expect(await harness.transport.cancelledAttempts == [attempt])
    }

    /// **Das verbleibende Fenster heilt sich selbst.** Fällt der Wechsel in den Hintergrund erst
    /// in den Schreibvorgang, wird der Abbruch vollendet — er ist die Vollendung einer bereits
    /// dauerhaft gespeicherten Absicht und darf nicht mehr zurückgenommen werden.
    ///
    /// Der Ersatzauftrag entsteht dann zwar wieder im Hintergrund, liest seine Lage aber erneut
    /// und trägt die Neustart-Absicht damit von Neuem. Verloren geht nichts; das nächste
    /// Aktivwerden holt auch ihn nach.
    @Test func aReplacementBegunInactiveAfterALateCancelKeepsTheRestartIntent() async throws {
        let harness = try DownloadHarness()
        let operations = DownloadActivationRestartOperationsFake(registry: harness.registry)
        let coordinator = coordinator(for: harness, activationOperations: operations)
        let task = Task { await coordinator.run() }
        defer { harness.transport.finish(); task.cancel() }

        let (row, attempt) = try await startDownloading(harness, coordinator: coordinator)
        await harness.transport.setReceivedByteCount(0, for: attempt)

        // Diesmal hängt der Durchlauf NACH der Lageprüfung, im Schreibvorgang.
        let tor = TestSignal()
        await operations.setRestartRequestGate(tor)
        let aktivierung = Task { await coordinator.setAppActive(true) }
        await waitUntil("Der Neustart haengt im Schreibvorgang") {
            await operations.isWaitingInRestartRequest
        }
        await coordinator.setAppActive(false)
        await tor.open()
        await aktivierung.value

        // Der Abbruch wird vollendet — die Zeile kehrt ins Warten zurück und startet neu.
        #expect(await harness.transport.cancelledAttempts == [attempt])
        await waitUntil("Der Ersatz laeuft") {
            guard let snapshot = try? await harness.snapshot(row.id),
                  snapshot.status == .downloading,
                  let ersatz = snapshot.currentAttemptID else { return false }
            return ersatz != attempt
        }
        // **Der Kern:** Der Ersatz trägt die Absicht von Neuem, weil er im Hintergrund entstand.
        #expect(await coordinator.activeAttempt?.activationRestart == .needed)
    }

    /// **Die Rücknahme kennt die Lage der App bewusst nicht.** Ist die Verdrängung erst einmal
    /// gespeichert und der Auftrag überträgt Bytes, muss die Zeile aus `preempting` heraus —
    /// unabhängig davon, ob die App gerade im Vordergrund steht. Sonst bliebe sie stehen.
    @Test func aDeferredWithdrawalStillCompletesWhileInactive() async throws {
        let harness = try DownloadHarness()
        let operations = DownloadActivationRestartOperationsFake(registry: harness.registry)
        let coordinator = coordinator(for: harness, activationOperations: operations)
        let task = Task { await coordinator.run() }
        defer { harness.transport.finish(); task.cancel() }

        let (row, attempt) = try await startDownloading(harness, coordinator: coordinator)
        await harness.transport.setReceivedByteCount(4_096, for: attempt)
        // Drei Fehlschläge erschöpfen die eingebaute Wiederholung — erst dann bleibt die Absicht
        // wirklich liegen und wartet auf den Wecker.
        await operations.failNextWithdrawalRequests(3)

        await coordinator.setAppActive(true)
        #expect(await coordinator.activeAttempt?.activationRestart == .withdrawalNeeded)

        // Zurück in den Hintergrund — die Rücknahme muss trotzdem gelingen.
        await coordinator.setAppActive(false)
        await harness.deadlines.fire()

        #expect(try await harness.snapshot(row.id)?.status == .downloading)
        #expect(await coordinator.activeAttempt?.activationRestart == .notNeeded)
    }
}
