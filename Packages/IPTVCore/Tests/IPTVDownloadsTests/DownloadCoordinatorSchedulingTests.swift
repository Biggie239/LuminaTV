import Foundation
import Testing
import SwiftData
import IPTVModels
@testable import IPTVSync
@testable import IPTVDownloads

/// Der Scheduler als **idempotente Ableitung** aus Registry-Zustand plus Netzlage.
@Suite struct DownloadCoordinatorSchedulingTests {
    private struct AttemptNotStarted: Error {}

    private func startDownloading(
        _ harness: DownloadHarness, streamID: String = "movie-1", allowsCellular: Bool = false
    ) async throws -> (row: DownloadSnapshot, attempt: UUID) {
        let row = try await harness.enqueue(streamID: streamID, allowsCellular: allowsCellular)
        // B-681: wie im Ereignis-Helfer — der Anstoß ausdrücklich, nicht als Nebenwirkung einer
        // Pfadmeldung. Hier fiel es noch nicht auf, weil dieser Helfer je Test nur einmal läuft;
        // die Falle wäre erst dem Nächsten gestellt worden.
        await harness.coordinator.networkClassChanged(.unrestricted)
        await harness.coordinator.schedulePass()
        var attemptID: UUID?
        await waitUntil("Download für \(streamID) startet") {
            guard let snapshot = try? await harness.snapshot(row.id), snapshot.status == .downloading, let attempt = snapshot.currentAttemptID else { return false }
            attemptID = attempt; return true
        }
        guard let attempt = attemptID else { throw AttemptNotStarted() }
        return (row, attempt)
    }

    // MARK: - Ein Platz, atomar beansprucht

    @Test func neverTwoActiveTransfers() async throws {
        let harness = try DownloadHarness()
        let task = Task { await harness.coordinator.run() }
        defer { harness.transport.finish(); task.cancel() }

        _ = try await harness.enqueue(streamID: "movie-1")
        _ = try await harness.enqueue(streamID: "movie-2")

        // Zwei zeitgleiche Anstöße: Der Scheduler-Durchlauf muss trotzdem nur EINE Zeile
        // beanspruchen — die Atomarität liegt in `claimNextRunnable`, nicht in der Reihenfolge.
        //
        // B-681: Bewusst über `schedulePass()` statt über zwei gleiche Pfadmeldungen. Seit die
        // zweite, unveränderte Meldung keinen Durchlauf mehr auslöst, hätte der alte Aufbau still
        // nur noch EINEN Anstoß erzeugt — der Test hätte weiter bestanden und dabei aufgehört zu
        // prüfen, was sein Name sagt.
        await harness.coordinator.networkClassChanged(.unrestricted)
        async let firstPass: Void = harness.coordinator.schedulePass()
        async let secondPass: Void = harness.coordinator.schedulePass()
        _ = await (firstPass, secondPass)

        await waitUntil("Genau eine Zeile läuft") {
            let rows = (try? await harness.registry.all()) ?? []
            return rows.contains { $0.status == .downloading || $0.status == .preparing }
        }
        let rows = try await harness.registry.all()
        let active = rows.filter { $0.status == .downloading || $0.status == .preparing }
        let waiting = rows.filter { $0.status == .queued }
        #expect(active.count == 1)
        #expect(waiting.count == 1)
    }

    @Test func theOldestRunnableWinsAndWiFiOnlyIsSkippedOnExpensivePath() async throws {
        let harness = try DownloadHarness()
        let task = Task { await harness.coordinator.run() }
        defer { harness.transport.finish(); task.cancel() }

        let wifiOnly = try await harness.enqueue(streamID: "movie-1", allowsCellular: false)
        let cellular = try await harness.enqueue(streamID: "movie-2", allowsCellular: true)

        await harness.coordinator.networkClassChanged(.expensive)

        await waitUntil("Die Mobilfunk-Zeile startet, obwohl sie jünger ist") {
            let status = try? await harness.snapshot(cellular.id)?.status
            return status == .preparing || status == .downloading
        }
        let wifiRow = try #require(try await harness.snapshot(wifiOnly.id))
        #expect(wifiRow.status == .queued)
        let cellularRow = try #require(try await harness.snapshot(cellular.id))
        #expect(cellularRow.currentAttemptID != nil)
    }

    // MARK: - Quellenlos

    @Test func aQueuedRowWithoutASourceFailsBeforeTheClaim() async throws {
        // Die öffentliche API kann eine quellenlose Zeile nicht anlegen (der Konstruktor
        // verlangt eine Kennung) — genau dieser Randfall (Quelle nachträglich verloren) ist aber
        // das, was die UNGEBUNDENE `.sourceUnavailable` in `oldestRunnable` abfängt, VOR jedem
        // Claim. Die Zeile wird deshalb direkt im Store erzeugt, wie `seedSource` es für Quellen
        // in `TestSupport.swift` tut.
        let container = try makeDownloadContainer()
        let context = ModelContext(container)
        let orphan = insertOfflineDownload(
            in: context, streamID: "orphan", sourceID: nil, displayTitle: "Verwaist"
        )
        try context.save()
        let orphanID = orphan.id

        let root = try makeTemporaryDirectory()
        let registry = DownloadRegistry(modelContainer: container)
        let fileStore = DownloadFileStore(root: root)
        let transport = DownloadTransportFake()
        let resolver = ResolverFake()
        let sources = SourceProviderFake()
        let coordinator = DownloadCoordinator(
            registry: registry, fileStore: fileStore, transport: transport,
            resolver: resolver, sources: sources, connectionLimits: ConnectionLimitProviderFake(),
            redirects: RedirectProbeFake(),
            // Dieser Test kennt keine App-Lage; „nicht aktiv" ist die sichere Vorgabe.
            appPhase: { DownloadAppPhase(isActive: false, revision: 0) },
            // Und keine Quelle für die Netzlage: Er meldet sie direkt, wie jeder Paket-Aufrufer.
            networkClass: { nil }
        )
        let task = Task { await coordinator.run() }
        defer { transport.finish(); task.cancel() }

        await coordinator.networkClassChanged(.unrestricted)

        await waitUntil("Die quellenlose Zeile scheitert") {
            (try? await registry.download(id: orphanID))?.status == .failed
        }
        let failed = try #require(try await registry.download(id: orphanID))
        #expect(failed.failureReason == .sourceUnavailable)
        #expect(failed.currentAttemptID != nil)
        // Ungebunden: Es gab nie einen Versuch, also auch keinen Aufruf von `transport.begin`.
        #expect(await transport.begunAttempts.isEmpty)
    }

    @Test func aResolveFailureAfterTheClaimIsABoundTransferFailure() async throws {
        let harness = try DownloadHarness()
        let task = Task { await harness.coordinator.run() }
        defer { harness.transport.finish(); task.cancel() }

        let row = try await harness.enqueue()
        // Die Quelle existierte beim Anlegen, ist aber jetzt verschwunden — das kann erst NACH
        // dem Claim auffallen, denn `enqueue` selbst prüft die Quelle nicht.
        await harness.sources.forget(row.sourceID!)

        await harness.coordinator.networkClassChanged(.unrestricted)

        await waitUntil("Gebundener Fehlschlag nach dem Claim") {
            (try? await harness.snapshot(row.id))?.status == .failed
        }
        let failed = try #require(try await harness.snapshot(row.id))
        #expect(failed.failureReason == .sourceUnavailable)
        #expect(failed.currentAttemptID != nil)
        // Auch hier begann nie ein Systemauftrag — der Vertrag betrifft nur den Registry-Übergang.
        #expect(await harness.transport.begunAttempts.isEmpty)
    }

    // MARK: - Abbruch während des Auflösens

    @Test func aCancelDuringResolutionDefeatsTheFollowUpStart() async throws {
        let harness = try DownloadHarness()
        let task = Task { await harness.coordinator.run() }
        defer { harness.transport.finish(); task.cancel() }

        let row = try await harness.enqueue()
        let gate = TestSignal()
        await harness.resolver.setGate(gate)

        async let starting: Void = harness.coordinator.networkClassChanged(.unrestricted)

        var attemptID: UUID?
        await waitUntil("Die Zeile wartet mitten im Auflösen") {
            guard let snapshot = try? await harness.snapshot(row.id),
                  snapshot.status == .preparing else { return false }
            attemptID = snapshot.currentAttemptID
            return true
        }
        let attempt = try #require(attemptID)

        let outcome = await harness.coordinator.cancel(id: row.id)
        #expect(outcome == .done)

        await gate.open()
        _ = await starting

        await waitUntil("Der gespeicherte Abbruch ist verarbeitet") {
            (try? await harness.snapshot(row.id))?.status == .cancelled
        }
        let cancelled = try #require(try await harness.snapshot(row.id))
        #expect(cancelled.status == .cancelled); #expect(cancelled.currentAttemptID != nil)
        // Die Abbruch-Sperre verhindert einen Systemauftrag nach dem Öffnen des Tors.
        let calls = await harness.transport.calls
        #expect(calls == [.cancel(attempt)])
    }

    // MARK: - Verdrängung

    @Test func preemptionOnlyHappensWhenItHelpsSomeone() async throws {
        let harness = try DownloadHarness()
        let task = Task { await harness.coordinator.run() }
        defer { harness.transport.finish(); task.cancel() }

        let (row, attempt) = try await startDownloading(harness, allowsCellular: false)

        await harness.coordinator.networkClassChanged(.expensive)

        // Lazy: Niemandem hülfe eine Verdrängung — kein Wartender, keine eigene Beförderung.
        // Der Auftrag bleibt liegen, samt seinem Versuch.
        let stillDownloading = try #require(try await harness.snapshot(row.id))
        #expect(stillDownloading.status == .downloading); #expect(stillDownloading.currentAttemptID == attempt)
        #expect(await harness.transport.cancelledAttempts.isEmpty)
    }

    @Test func aRejectedPreemptionCancelsNothing() async throws {
        let harness = try DownloadHarness()

        // Zeile AN DER REGISTRY, ohne den Coordinator, bis `downloading` durchsteuern — mit
        // demselben Versuch, den der Transport gleich als lebendig ausgibt. Der Startabgleich
        // adoptiert ihn dadurch als aktiven Versuch, ohne selbst etwas zu beanspruchen.
        let row = try await harness.enqueue(allowsCellular: false)
        let attempt = UUID()
        _ = try await harness.registry.apply(.claimed(attemptID: attempt), to: row.id)
        _ = try await harness.registry.apply(
            .taskStarted(attemptID: attempt, expectedByteCount: nil), to: row.id
        )
        await harness.transport.setAlive([.wifiOnly: [attempt]])

        let task = Task { await harness.coordinator.run() }
        defer { harness.transport.finish(); task.cancel() }

        // Beweis, dass der Startabgleich durch ist (er läuft VOR der Ereignisschleife): eine
        // Quittungsrunde ohne jede Vorbedingung kommt nur an, wenn die Schleife bereits liest.
        harness.transport.emit(.backgroundEventsFinished(pool: .allowsCellular))
        await waitUntil("Abgleich ist durch") {
            await harness.transport.calls.contains(.acknowledge(.allowsCellular))
        }

        // Die Zeile wandert am Coordinator VORBEI weiter zu `finishing` — sein zwischen-
        // gespeicherter aktiver Versuch (aus dem Abgleich) weiß davon noch nichts.
        _ = try await harness.registry.apply(
            .fileStaged(attemptID: attempt, containerExtension: "mp4"), to: row.id
        )
        // Eine zweite, wartende Zeile, für die eine Verdrängung POLICY-SEITIG lohnend wäre —
        // sie belegt, dass die Ablehnung am ZUSTAND liegt, nicht an der lazy-Regel.
        _ = try await harness.enqueue(streamID: "movie-2", allowsCellular: true)

        await harness.coordinator.networkClassChanged(.expensive)

        #expect(await harness.transport.cancelledAttempts.contains(attempt) == false)
        let stillFinishing = try #require(try await harness.snapshot(row.id))
        #expect(stillFinishing.status == .finishing)
        #expect(stillFinishing.currentAttemptID == attempt)
    }

    // MARK: - Unbekannte Netzlage

    @Test func nothingHappensWhileTheNetworkClassIsUnknown() async throws {
        let harness = try DownloadHarness()
        let task = Task { await harness.coordinator.run() }
        defer { harness.transport.finish(); task.cancel() }

        let sourceID = UUID()
        await harness.sources.register(sourceID)
        let row = try await harness.coordinator.requestDownload(DownloadRequest(
            streamID: "movie-1", sourceID: sourceID, kind: .vod, displayTitle: "Film"
        ))

        #expect(await harness.coordinator.currentNetworkClass == nil)
        #expect(await harness.transport.begunAttempts.isEmpty)
        #expect(await harness.resolver.callCount == 0)
        let stored = try #require(try await harness.snapshot(row.id))
        #expect(stored.status == .queued)
        #expect(stored.currentAttemptID != nil)
    }

    // MARK: - Nützlich

    @Test func retryAfterSourceLossFailsVisiblyAgain() async throws {
        let harness = try DownloadHarness()
        let task = Task { await harness.coordinator.run() }
        defer { harness.transport.finish(); task.cancel() }

        let row = try await harness.enqueue()
        await harness.sources.forget(row.sourceID!)
        await harness.coordinator.networkClassChanged(.unrestricted)
        await waitUntil("Erster Fehlschlag") {
            (try? await harness.snapshot(row.id))?.status == .failed
        }

        let outcome = await harness.coordinator.retry(id: row.id)
        #expect(outcome == .done)

        // Die Quelle ist weiterhin verschwunden — kein stiller Neuversuch, sondern derselbe,
        // sichtbare Fehlschlag noch einmal.
        await waitUntil("Zweiter, ebenso sichtbarer Fehlschlag") {
            (try? await harness.snapshot(row.id))?.status == .failed
        }
        let failedAgain = try #require(try await harness.snapshot(row.id))
        #expect(failedAgain.failureReason == .sourceUnavailable)
        #expect(failedAgain.currentAttemptID != nil)
    }

    @Test func claimSkipsFinishingRows() async throws {
        // Direkt an der Registry geprüft, ohne einen Coordinator-Lauf: Ein laufender
        // Startabgleich würde die `finishing`-Zeile sofort selbst auflösen (heilen oder
        // scheitern lassen) — das ist nicht Gegenstand dieses Tests, der nur die
        // Beanspruchungsregel selbst betrifft, auf der `schedulePass` aufbaut.
        let harness = try DownloadHarness()
        let finishingRow = try await harness.enqueue(streamID: "movie-1")
        let finishingAttempt = UUID()
        _ = try await harness.registry.apply(.claimed(attemptID: finishingAttempt), to: finishingRow.id)
        _ = try await harness.registry.apply(
            .taskStarted(attemptID: finishingAttempt, expectedByteCount: nil), to: finishingRow.id
        )
        _ = try await harness.registry.apply(
            .fileStaged(attemptID: finishingAttempt, containerExtension: "mp4"), to: finishingRow.id
        )
        let queuedRow = try await harness.enqueue(streamID: "movie-2")

        let claimed = try await harness.registry.claimNextRunnable(networkClass: .unrestricted).claimedRow

        let claimedRow = try #require(claimed)
        #expect(claimedRow.id == queuedRow.id)
        #expect(claimedRow.status == .preparing)
        let untouched = try #require(try await harness.registry.download(id: finishingRow.id))
        #expect(untouched.status == .finishing)
        #expect(untouched.currentAttemptID == finishingAttempt)
    }
}

// MARK: - Abschluss gegen Verdrängung (B-983)

extension DownloadCoordinatorSchedulingTests {
    /// Der Netzwechsel trifft ein, während die Fertigmeldung noch im Strom steht. Der Koordinator kann sie noch nicht
    /// kennen und fordert den Abbruch an; das ist erlaubt (`requestPreemption`: „angefordert, nicht vollzogen“).
    /// Zugesagt ist der Ausgang: **Der Abschluss schlägt den angeforderten Abbruch**, die Datei bleibt.
    ///
    /// Früher stand hier zusätzlich „es wird nie abgebrochen“. Das galt nur, wenn die Ereignisschleife das Rennen
    /// gegen den Netzwechsel gewann (B-983). Das Tor im Abbruch stellt die ungünstige Reihenfolge jetzt fest her.
    @Test func aStagedCompletionWinsOverAPreemption() async throws {
        let harness = try DownloadHarness()
        let task = Task { await harness.coordinator.run() }
        defer { harness.transport.finish(); task.cancel() }

        let (row, attempt) = try await startDownloading(harness, allowsCellular: false)
        // Der Transport hat die Datei schon vollständig übernommen, nur sein Ereignis fehlt noch.
        try harness.stage(attempt)
        let next = try await harness.enqueue(streamID: "mobile-next", allowsCellular: true)
        let gate = TestSignal()
        await harness.transport.setCancelGate(gate)
        let change = Task { await harness.coordinator.networkClassChanged(.expensive) }
        await waitUntil("Die Verdrängung ist angefordert") { await harness.transport.isWaitingInCancel }
        #expect(try await harness.snapshot(row.id)?.status == .preempting)

        harness.transport.emit(.fileStaged(attemptID: attempt, containerExtension: "mp4"))
        await waitUntil("Die bereits abgelegte Datei wird fertiggestellt") {
            (try? await harness.snapshot(row.id))?.status == .completed
        }

        // Erst jetzt wird der Abbruch ausgesprochen; seine Meldung darf am Ergebnis nichts mehr ändern.
        await gate.open()
        await change.value
        #expect(await harness.transport.cancelledAttempts == [attempt])
        harness.transport.emit(.backgroundEventsFinished(pool: .allowsCellular))
        await waitUntil("Die Abbruchmeldung ist verarbeitet") {
            await harness.transport.calls.contains(.acknowledge(.allowsCellular))
        }
        try await expectCompleted(row, attempt: attempt, in: harness)
        await waitUntil("Der Mobilfunk-Download rückt nach") {
            (try? await harness.snapshot(next.id))?.status == .downloading
        }
    }

    /// Die günstige Reihenfolge: Ist der Abschluss schon verbucht, fordert der Netzwechsel keinen Abbruch mehr an.
    @Test func aProcessedCompletionIsNotPreempted() async throws {
        let harness = try DownloadHarness()
        let task = Task { await harness.coordinator.run() }
        defer { harness.transport.finish(); task.cancel() }

        let (row, attempt) = try await startDownloading(harness, allowsCellular: false)
        try harness.stage(attempt)
        harness.transport.emit(.fileStaged(attemptID: attempt, containerExtension: "mp4"))
        await waitUntil("Die abgelegte Datei wird fertiggestellt") {
            (try? await harness.snapshot(row.id))?.status == .completed
        }
        let next = try await harness.enqueue(streamID: "mobile-next", allowsCellular: true)

        await harness.coordinator.networkClassChanged(.expensive)

        await waitUntil("Der Mobilfunk-Download rückt nach") {
            (try? await harness.snapshot(next.id))?.status == .downloading
        }
        #expect(await harness.transport.cancelledAttempts.isEmpty)
        try await expectCompleted(row, attempt: attempt, in: harness)
    }

    private func expectCompleted(
        _ row: DownloadSnapshot, attempt: UUID, in harness: DownloadHarness
    ) async throws {
        let completed = try #require(try await harness.snapshot(row.id))
        #expect(completed.status == .completed)
        #expect(completed.currentAttemptID == attempt)
        #expect(completed.relativeFilePath.map { harness.fileStore.storedFileExists(relativeFilePath: $0) } == true)
    }
}
