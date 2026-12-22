import Foundation
import Testing
import IPTVModels
@testable import IPTVSync
@testable import IPTVDownloads

/// **Nachschub, der im Hintergrund liegen geblieben ist** (B-684).
///
/// Apple behandelt jeden Auftrag, der startet, während die App nicht aktiv ist, als aufschiebbar —
/// unsere Angabe `isDiscretionary = false` wirkt dort nicht. Über Mobilfunk heisst das praktisch:
/// Es geht nicht weiter. Beim Aktivwerden werden genau diese Aufträge angehalten und über die
/// vorhandene Verdrängungstür ins Warten zurückgeführt; der Nachlauf startet sie dann bei
/// laufender App neu.
///
/// **Was diese Suite absichert, ist vor allem, was NICHT passieren darf** — ein laufender Transfer
/// darf nie neu beginnen, keine Zeile sich doppeln, und ein Vordergrundwechsel darf nicht bei
/// jedem Mal alles anstossen.
@Suite struct DownloadAppActivationTests {

    private func startDownloading(
        _ harness: DownloadHarness, aktivVorStart: Bool
    ) async throws -> (row: DownloadSnapshot, attempt: UUID) {
        let row = try await harness.enqueue(streamID: "movie-1")
        await harness.setAppActive(aktivVorStart)
        await harness.coordinator.networkClassChanged(.unrestricted)
        await harness.coordinator.schedulePass()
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

    /// **Der Kernfall:** Ein im Hintergrund begonnener Auftrag ohne empfangene Bytes wird beim
    /// Aktivwerden angehalten — genau einmal — und kehrt ins Warten zurück. Neu eingereiht wird
    /// dabei nichts: Es bleibt bei einer Zeile.
    @Test func aBackgroundAttemptWithoutBytesIsRestartedOnActivation() async throws {
        let harness = try DownloadHarness()
        let task = Task { await harness.coordinator.run() }
        defer { harness.transport.finish(); task.cancel() }

        let (row, attempt) = try await startDownloading(harness, aktivVorStart: false)
        await harness.transport.setReceivedByteCount(0, for: attempt)

        await harness.setAppActive(true)

        await waitUntil("Der liegen gebliebene Auftrag wird angehalten") {
            await harness.transport.cancelledAttempts.contains(attempt)
        }
        #expect(await harness.transport.cancelledAttempts.filter { $0 == attempt }.count == 1)
        // Keine zweite Zeile — dieselbe kehrt über ihren vorhandenen Übergang zurück.
        #expect(try await harness.registry.all().count == 1)
        #expect(try await harness.snapshot(row.id) != nil)
    }

    /// **Ein laufender Transfer wird nicht angefasst.** „Liegen geblieben" heisst belegbar null
    /// empfangene Bytes — nicht „läuft langsam". Der Transport meldet Bytes, also bleibt der
    /// Auftrag, und die Zurückstellung wird zurückgenommen.
    @Test func anAttemptWithBytesIsLeftAlone() async throws {
        let harness = try DownloadHarness()
        let task = Task { await harness.coordinator.run() }
        defer { harness.transport.finish(); task.cancel() }

        let (row, attempt) = try await startDownloading(harness, aktivVorStart: false)
        await harness.transport.setReceivedByteCount(4096, for: attempt)

        await harness.setAppActive(true)

        await waitUntil("Die Zeile laedt weiter") {
            (try? await harness.snapshot(row.id))??.status == .downloading
        }
        #expect(await harness.transport.cancelledAttempts.isEmpty)
    }

    /// **Ein im Vordergrund begonnener Auftrag steht nie im Merker.** Sonst würde bei jedem
    /// schnellen App-Wechsel ein gerade erst gestarteter, gesunder Transfer wieder abgeschossen —
    /// dessen erstes Byte braucht schliesslich einen Moment.
    @Test func aForegroundAttemptIsNeverTouchedByActivation() async throws {
        let harness = try DownloadHarness()
        let task = Task { await harness.coordinator.run() }
        defer { harness.transport.finish(); task.cancel() }

        let (row, attempt) = try await startDownloading(harness, aktivVorStart: true)
        await harness.transport.setReceivedByteCount(0, for: attempt)

        // Hintergrund und zurück — ein alltäglicher Wechsel.
        await harness.setAppActive(false)
        await harness.setAppActive(true)

        #expect(await harness.transport.cancelledAttempts.isEmpty)
        #expect(try await harness.snapshot(row.id)?.status == .downloading)
    }

    /// **Der Merker wird beim Nachholen verbraucht.** Eine zweite Aktiv-Meldung darf denselben
    /// Auftrag nicht noch einmal anstossen.
    @Test func asecondActivationDoesNothing() async throws {
        let harness = try DownloadHarness()
        let task = Task { await harness.coordinator.run() }
        defer { harness.transport.finish(); task.cancel() }

        let (_, attempt) = try await startDownloading(harness, aktivVorStart: false)
        await harness.transport.setReceivedByteCount(0, for: attempt)

        await harness.setAppActive(true)
        await waitUntil("Der erste Anstoss ist durch") {
            await harness.transport.cancelledAttempts.contains(attempt)
        }
        let nachErstem = await harness.transport.cancelledAttempts.count

        await harness.setAppActive(false)
        await harness.setAppActive(true)

        #expect(await harness.transport.cancelledAttempts.count == nachErstem)
    }

    /// **Eine verspätete alte Meldung darf den jüngsten Pegel nicht zurückdrehen.** Die App-Grenze
    /// versieht jede Phasenmeldung mit einer laufenden Nummer; lose Tasks dürfen danach in
    /// beliebiger Reihenfolge beim Actor eintreffen, ohne dessen Wahrheit zu vertauschen.
    @Test func anOlderActivityRevisionCannotOverwriteTheLatestPhase() async throws {
        let harness = try DownloadHarness()

        await harness.coordinator.setAppActive(true, revision: 2)
        await harness.coordinator.setAppActive(false, revision: 1)

        #expect(await harness.coordinator.isAppActive == true)
    }

    /// **Ohne Meldung gilt „nicht aktiv".** Das ist die sichere Richtung: Ein Auftrag, der ohne
    /// Wissen über die Lage entsteht, wird beim ersten Aktivwerden nachgeholt. Andersherum bliebe
    /// er für immer liegen.
    @Test func withoutAnyPhaseReportAnAttemptCountsAsDeferred() async throws {
        let harness = try DownloadHarness()
        let task = Task { await harness.coordinator.run() }
        defer { harness.transport.finish(); task.cancel() }

        // Bewusst OHNE vorherige Phasenmeldung.
        let row = try await harness.enqueue(streamID: "movie-1")
        await harness.coordinator.networkClassChanged(.unrestricted)
        await harness.coordinator.schedulePass()
        var attemptID: UUID?
        await waitUntil("Der Download startet") {
            guard let snapshot = try? await harness.snapshot(row.id),
                  snapshot.status == .downloading,
                  let attempt = snapshot.currentAttemptID else { return false }
            attemptID = attempt
            return true
        }
        let attempt = try #require(attemptID)
        await harness.transport.setReceivedByteCount(0, for: attempt)

        await harness.setAppActive(true)

        await waitUntil("Auch der ungemeldete Auftrag wird nachgeholt") {
            await harness.transport.cancelledAttempts.contains(attempt)
        }
    }

    // MARK: - Die Zusicherung hält unabhängig von der Reihenfolge

    /// **Aktivwerden mitten in der Auftragserzeugung.** Der Auftrag entsteht im Hintergrund, die
    /// App wird aktiv, während `begin` noch wartet, und erst danach läuft der Vermerk weiter.
    ///
    /// Vorher fiel dieser Fall durch beide Netze: Die Aktivmeldung fand den Versuch noch nicht
    /// vor, und der Vermerk danach las die inzwischen neue Lage — der aufschiebbare Auftrag wäre
    /// nie wieder angestossen worden.
    @Test func anActivationCrossingTaskCreationIsNotLost() async throws {
        let harness = try DownloadHarness()
        let tor = TestSignal()
        await harness.transport.setBeginGate(tor)
        let task = Task { await harness.coordinator.run() }
        defer { harness.transport.finish(); task.cancel() }

        _ = try await harness.enqueue(streamID: "movie-1")
        await harness.setAppActive(false)
        await harness.coordinator.networkClassChanged(.unrestricted)
        let startTask = Task { await harness.coordinator.schedulePass() }

        // Der Auftrag ist erzeugt, der Durchlauf hängt im Tor — genau das Fenster des Fundes.
        await waitUntil("Der Auftrag ist erzeugt") { await !harness.transport.begunAttempts.isEmpty }
        let attempt = try #require(await harness.transport.begunAttempts.first)
        await harness.transport.setReceivedByteCount(0, for: attempt)

        await harness.setAppActive(true)
        await tor.open()
        await startTask.value

        await waitUntil("Der im Hintergrund erzeugte Auftrag wird trotzdem nachgeholt") {
            await harness.transport.cancelledAttempts.contains(attempt)
        }
    }

    /// **Eine verspätete Zustellung darf die Einordnung nicht verfälschen**.
    ///
    /// Die App wandert in den Hintergrund, während die Start-Pipeline noch wartet. Die Meldung
    /// darüber ist unterwegs, hat den Koordinator aber noch nicht erreicht — sein gespiegelter
    /// Pegel sagt weiter „aktiv". Genau in dieser Lücke entsteht der Systemauftrag.
    ///
    /// Vorher entschied der Pegel, und der Auftrag galt fälschlich als vollwertig; die verspätete
    /// Meldung konnte die Marke nicht mehr nachtragen, und der Download hing bis zur
    /// 24-Stunden-Frist. Jetzt fragt die Erzeugung an der Quelle — und die weiss es bereits.
    @Test func aTaskCreatedAfterAnUndeliveredBackgroundReportCountsAsDeferred() async throws {
        let harness = try DownloadHarness()
        let tor = TestSignal()
        await harness.transport.setBeginCreationGate(tor)
        let task = Task { await harness.coordinator.run() }
        defer { harness.transport.finish(); task.cancel() }

        _ = try await harness.enqueue(streamID: "movie-1")
        await harness.setAppActive(true)
        // Die Netzmeldung stösst den Durchlauf selbst an — ein zweiter Anstoss fände keinen Platz.
        await harness.coordinator.networkClassChanged(.unrestricted)
        await waitUntil("Die Pipeline haengt vor der Auftragserzeugung") {
            await harness.transport.isWaitingBeforeTaskCreation
        }

        // **Nur die Quelle**, ohne Zustellung: Der Koordinator glaubt weiterhin, die App sei aktiv.
        harness.appPhase.set(active: false)
        #expect(await harness.coordinator.isAppActive == true)

        await tor.open()
        await waitUntil("Der Auftrag ist erzeugt") { await !harness.transport.begunAttempts.isEmpty }
        let attempt = try #require(await harness.transport.begunAttempts.first)
        await harness.transport.setReceivedByteCount(0, for: attempt)

        // Der Auftrag ist im Hintergrund entstanden — das naechste Aktivwerden holt ihn nach.
        await harness.setAppActive(true)
        await waitUntil("Der im Hintergrund entstandene Auftrag wird nachgeholt") {
            await harness.transport.cancelledAttempts.contains(attempt)
        }
    }

    /// **Bewegt sich die Lage während der Auftragserzeugung, gilt der Auftrag als aufschiebbar.**
    ///
    /// Eine einzelne Ablesung vor `begin` liesse dieses Fenster offen. Die Fehlerrichtung ist
    /// bewusst konservativ: Im Zweifel wird die Marke gesetzt, und sie kostet schlimmstenfalls den
    /// Neustart eines Auftrags ohne empfangene Bytes.
    @Test func aPhaseChangeDuringTaskCreationMarksTheTaskAsDeferred() async throws {
        let harness = try DownloadHarness()
        let tor = TestSignal()
        await harness.transport.setBeginGate(tor)
        let task = Task { await harness.coordinator.run() }
        defer { harness.transport.finish(); task.cancel() }

        _ = try await harness.enqueue(streamID: "movie-1")
        await harness.setAppActive(true)
        // Die Netzmeldung stösst den Durchlauf selbst an — ein zweiter Anstoss fände keinen Platz.
        await harness.coordinator.networkClassChanged(.unrestricted)
        await waitUntil("Der Auftrag entsteht gerade") { await !harness.transport.begunAttempts.isEmpty }
        let attempt = try #require(await harness.transport.begunAttempts.first)
        await harness.transport.setReceivedByteCount(0, for: attempt)

        // Hintergrund und zurück, WÄHREND der Auftrag entsteht: Die Lage ist am Ende dieselbe wie
        // am Anfang — bewegt hat sie sich trotzdem, und der Auftrag kann dabei entstanden sein.
        harness.appPhase.set(active: false)
        harness.appPhase.set(active: true)
        await tor.open()

        await harness.setAppActive(true)
        await waitUntil("Der waehrend des Wechsels entstandene Auftrag wird nachgeholt") {
            await harness.transport.cancelledAttempts.contains(attempt)
        }
    }

    /// **Kontrollzentrum ist keine Hintergrundpassage.** `.active` → `.inactive` löst eine neue
    /// Phasenmeldung aus, ändert die gemappte Lage aber nicht. Zählte die Nummer trotzdem weiter,
    /// gälte ein im Vordergrund entstehender Auftrag als aufschiebbar und würde beim Schliessen
    /// des Kontrollzentrums bei null Bytes abgebrochen — genau der Preis, den die Grenze
    /// `phase != .background` vermeiden soll.
    @Test func aForegroundOnlyPhaseReportDuringTaskCreationIsNotDeferred() async throws {
        let harness = try DownloadHarness()
        let tor = TestSignal()
        await harness.transport.setBeginGate(tor)
        let task = Task { await harness.coordinator.run() }
        defer { harness.transport.finish(); task.cancel() }

        let row = try await harness.enqueue(streamID: "movie-1")
        await harness.setAppActive(true)
        await harness.coordinator.networkClassChanged(.unrestricted)
        await waitUntil("Der Auftrag entsteht gerade") { await !harness.transport.begunAttempts.isEmpty }
        let attempt = try #require(await harness.transport.begunAttempts.first)
        await harness.transport.setReceivedByteCount(0, for: attempt)

        // Dieselbe gemappte Lage noch einmal — so kommt `.inactive` an der Quelle an.
        harness.appPhase.set(active: true)
        await tor.open()

        await waitUntil("Der Auftrag ist übernommen") {
            await harness.coordinator.activeAttempt?.id == attempt
        }
        #expect(await harness.coordinator.activeAttempt?.activationRestart == .notNeeded)

        await harness.setAppActive(true)
        #expect(await harness.transport.cancelledAttempts.isEmpty)
        // **Kein reines `snapshot` hier:** `beginAndRegister` vermerkt den laufenden Versuch
        // (worauf der `waitUntil` zwei Zeilen oben wartet), bevor `.downloading` persistiert wird
        // (`requeueIfStartIsNoLongerValid`, dann `recordStart` → `applyTerminalAndSettle`). Unter
        // Last kann diese Zeile die Reihe deshalb noch in `preparing` lesen — ein vorbestehendes
        // Rennfenster, unabhängig von B-735 PR 2.
        await waitUntil("Die Zeile ist als ladend persistiert") {
            (try? await harness.snapshot(row.id))?.status == .downloading
        }
    }

    /// **Aktivwerden vor dem Startabgleich — der Kaltstart-Fall.** Die App meldet ihre Lage, bevor
    /// der Koordinator den vorgefundenen Systemauftrag überhaupt kennt.
    ///
    /// Vorher verbrauchte sich die Meldung an einer leeren Merkerliste, und weil danach kein
    /// weiterer Wechsel kam, blieb der Auftrag für immer liegen — ausgerechnet der Alltagsfall,
    /// für den B-684 gebaut ist: Staffel eingereiht, Gerät gesperrt, App am Morgen geöffnet.
    @Test func anActivationBeforeStartupReconciliationStillRestartsTheAdoptedAttempt() async throws {
        let harness = try DownloadHarness()
        let ersterLauf = Task { await harness.coordinator.run() }
        let (row, attempt) = try await startDownloading(harness, aktivVorStart: false)
        harness.transport.finish()
        ersterLauf.cancel()

        // Zweiter Prozesslauf: dieselbe Registry, ein neuer Transport, in dem der Auftrag von
        // vorhin noch lebt — und bei null Bytes steht.
        let zweiterLauf = try DownloadHarness(reusing: harness)
        await zweiterLauf.transport.setAlive([.wifiOnly: [attempt]])
        await zweiterLauf.transport.setReceivedByteCount(0, for: attempt)

        // **Vor** dem Lauf gemeldet: Zu diesem Zeitpunkt kennt der Koordinator den Versuch nicht.
        await zweiterLauf.setAppActive(true)
        let task = Task { await zweiterLauf.coordinator.run() }
        defer { zweiterLauf.transport.finish(); task.cancel() }

        await waitUntil("Der uebernommene Auftrag wird nachgeholt") {
            await zweiterLauf.transport.cancelledAttempts.contains(attempt)
        }
        #expect(try await zweiterLauf.snapshot(row.id) != nil)
    }

    /// **Der zurückgenommene Neustart wiederholt sich nicht.** Kamen doch Bytes, ist die
    /// Zurückstellung widerlegt — und der Auftrag darf danach nicht bei jedem weiteren
    /// Aktivwerden erneut angehalten werden.
    @Test func anAttemptProvenAliveIsNotDeferredAgain() async throws {
        let harness = try DownloadHarness()
        let task = Task { await harness.coordinator.run() }
        defer { harness.transport.finish(); task.cancel() }

        let (row, attempt) = try await startDownloading(harness, aktivVorStart: false)
        await harness.transport.setReceivedByteCount(4096, for: attempt)

        await harness.setAppActive(true)
        await waitUntil("Die Zurueckstellung ist zurueckgenommen") {
            (try? await harness.snapshot(row.id))??.status == .downloading
        }

        await harness.setAppActive(false)
        await harness.setAppActive(true)

        #expect(await harness.transport.cancelledAttempts.isEmpty)
        #expect(try await harness.snapshot(row.id)?.status == .downloading)
    }

}
