import Foundation
import Testing
import IPTVModels
@testable import IPTVSync
@testable import IPTVDownloads

/// B-679 ④: die Fortschrittsbilanz, an der **B-678** hängt.
///
/// Geprüft wird beides — die reine Schwellen-Regel und das Zählverhalten im Koordinator. Die
/// Protokollausgabe selbst bleibt wie überall nicht assertierbar.
@Suite struct DownloadProgressDiagnosticsTests {

    private struct AttemptNotStarted: Error {}

    // MARK: - Die Schwelle als reine Regel

    /// Vor dem ersten Schreibvorgang gibt es nichts zu bilanzieren. Ohne diese Bedingung ergäbe
    /// `0 % 64 == 0` gleich zu Beginn eine leere Zeile.
    @Test func theThresholdStaysSilentAtZero() {
        #expect(!DownloadPolicy.shouldLogProgressDiagnostics(persistedCount: 0))
    }

    /// Genau bei Vielfachen — dazwischen nicht.
    @Test func theThresholdFiresOnlyOnMultiples() {
        let every = DownloadPolicy.progressDiagnosticsEvery
        for count in 1..<every {
            #expect(!DownloadPolicy.shouldLogProgressDiagnostics(persistedCount: count))
        }
        #expect(DownloadPolicy.shouldLogProgressDiagnostics(persistedCount: every))
        #expect(!DownloadPolicy.shouldLogProgressDiagnostics(persistedCount: every + 1))
        #expect(DownloadPolicy.shouldLogProgressDiagnostics(persistedCount: every * 2))
        #expect(DownloadPolicy.shouldLogProgressDiagnostics(persistedCount: every * 10))
    }

    /// Die Regel kommt ohne Uhr aus — derselbe Grund wie bei `progressWriteDelta`: Ein Zeitfenster
    /// würde die Tests ins Warten zwingen und ihre Reproduzierbarkeit kosten.
    @Test func theThresholdIsPurelyCountBased() {
        #expect(
            DownloadPolicy.shouldLogProgressDiagnostics(persistedCount: 64)
                == DownloadPolicy.shouldLogProgressDiagnostics(persistedCount: 64)
        )
    }

    // MARK: - Das Zählverhalten im Betrieb

    private func startDownloading(_ harness: DownloadHarness) async throws -> (row: DownloadSnapshot, attempt: UUID) {
        let row = try await harness.enqueue(streamID: "movie-1", allowsCellular: false)
        await harness.coordinator.networkClassChanged(.unrestricted)
        var attemptID: UUID?
        await waitUntil("Download startet") {
            guard let snapshot = try? await harness.snapshot(row.id),
                  snapshot.status == .downloading else { return false }
            attemptID = snapshot.currentAttemptID
            return true
        }
        guard let attempt = attemptID else { throw AttemptNotStarted() }
        return (row, attempt)
    }

    /// **Die Zählung entsteht mit der ersten Meldung, nicht mit dem Start.**
    ///
    /// Das ist der Kern des Entwurfs nach sechs Funden derselben Klasse: Solange nichts gemeldet
    /// wurde, gibt es nichts zu bilanzieren — und damit auch keine Startseite, die man relativ zu
    /// einem Aktorwechsel falsch platzieren könnte.
    @Test func theBalanceBeginsWithTheFirstReport() async throws {
        let harness = try DownloadHarness()
        let task = Task { await harness.coordinator.run() }
        defer { harness.transport.finish(); task.cancel() }
        let (row, attempt) = try await startDownloading(harness)

        #expect(await harness.coordinator.progressCounters.isEmpty)

        harness.transport.emit(.progressed(
            attemptID: attempt, byteCount: 700_000, expectedByteCount: nil
        ))
        await waitUntil("Erste Meldung verbucht") {
            (try? await harness.snapshot(row.id))?.byteCount == 700_000
        }

        let counters = try #require(await harness.coordinator.progressCounters[attempt])
        #expect(counters.seen == 1)
        #expect(counters.persisted == 1)
        #expect(counters.startedAtBytes == 700_000)
    }

    /// **Der eigentliche Befund für B-678:** `seen` zählt jede gelieferte Meldung, `persisted` nur
    /// die tatsächlich geschriebenen. Ihr Verhältnis zeigt, wie viel die Koaleszenz abfängt.
    @Test func seenCountsEveryReportWhilePersistedCountsOnlyWrites() async throws {
        let harness = try DownloadHarness()
        let task = Task { await harness.coordinator.run() }
        defer { harness.transport.finish(); task.cancel() }
        let (row, attempt) = try await startDownloading(harness)

        // Zehn Meldungen mit je 100 kB Zuwachs: Erst ab einem Megabyte lohnt ein Schreibvorgang,
        // die erste zählt immer.
        for step in 1...10 {
            harness.transport.emit(.progressed(
                attemptID: attempt, byteCount: Int64(step) * 100_000, expectedByteCount: nil
            ))
        }
        await waitUntil("Erste Meldung geschrieben") {
            (try? await harness.snapshot(row.id))?.byteCount == 100_000
        }
        await waitUntil("Alle zehn Meldungen gezählt") {
            await harness.coordinator.progressCounters[attempt]?.seen == 10
        }

        let counters = try #require(await harness.coordinator.progressCounters[attempt])
        #expect(counters.seen == 10)
        // Nur die erste — die übrigen neun bleiben unter dem Megabyte-Delta.
        #expect(counters.persisted == 1)
        #expect(counters.byteCount == 100_000)
        #expect(counters.startedAtBytes == 100_000)
    }

    /// **Jede Meldung zählt auf ihren eigenen Versuch.**
    ///
    /// Mit einem einzelnen Zähler war ständig zu entscheiden, wem er gerade gehört — und jede
    /// Antwort darauf hat einen Nachbarfall offengelassen. Je Versuch ein Eintrag macht die Frage
    /// gegenstandslos: Eine fremde Meldung verfälscht keine fremde Bilanz, sie führt ihre eigene.
    @Test func eachAttemptKeepsItsOwnBalance() async throws {
        let harness = try DownloadHarness()
        let task = Task { await harness.coordinator.run() }
        defer { harness.transport.finish(); task.cancel() }
        let (row, attempt) = try await startDownloading(harness)
        let stranger = UUID()
        // **Beträge relativ zur Schreibschwelle**, nicht als feste Zahlen: Dieser Test prüft, dass
        // jeder Versuch seine eigene Bilanz führt — nicht, wo die Schwelle liegt. Als Literale
        // hing er still an ihr und fiel um, als B-678 sie von einem auf fünfzig Megabyte hob.
        let delta = DownloadPolicy.progressWriteDelta
        let erster = delta
        let zweiter = delta * 2

        harness.transport.emit(.progressed(
            attemptID: attempt, byteCount: erster, expectedByteCount: nil
        ))
        await waitUntil("Eigene Meldung verbucht") {
            (try? await harness.snapshot(row.id))?.byteCount == erster
        }
        harness.transport.emit(.progressed(
            attemptID: stranger, byteCount: delta * 9, expectedByteCount: nil
        ))
        harness.transport.emit(.progressed(
            attemptID: attempt, byteCount: zweiter, expectedByteCount: nil
        ))
        await waitUntil("Zweite eigene Meldung verbucht") {
            (try? await harness.snapshot(row.id))?.byteCount == zweiter
        }

        let own = try #require(await harness.coordinator.progressCounters[attempt])
        #expect(own.seen == 2)
        #expect(own.persisted == 2)
        // Der Fremde führt seine eigene Bilanz — und hat die fremde nicht angefasst.
        let other = try #require(await harness.coordinator.progressCounters[stranger])
        #expect(other.seen == 1)
        #expect(other.persisted == 0)
        #expect(other.startedAtBytes == delta * 9)
    }

    /// Die terminale Meldung schließt den Abschnitt ab — und nur den ihres eigenen Versuchs.
    @Test func aTerminalEventClosesOnlyItsOwnBalance() async throws {
        let harness = try DownloadHarness()
        let task = Task { await harness.coordinator.run() }
        defer { harness.transport.finish(); task.cancel() }
        let (row, attempt) = try await startDownloading(harness)
        let stranger = UUID()

        harness.transport.emit(.progressed(
            attemptID: attempt, byteCount: 2_000_000, expectedByteCount: nil
        ))
        harness.transport.emit(.progressed(
            attemptID: stranger, byteCount: 500_000, expectedByteCount: nil
        ))
        await waitUntil("Beide Bilanzen offen") {
            await harness.coordinator.progressCounters.count == 2
        }

        harness.transport.emit(.transferFailed(attemptID: attempt, reason: .timedOut))
        await waitUntil("Zeile gescheitert") {
            (try? await harness.snapshot(row.id))?.status == .failed
        }
        await waitUntil("Eigene Bilanz abgeschlossen") {
            await harness.coordinator.progressCounters[attempt] == nil
        }
        #expect(await harness.coordinator.progressCounters[stranger] != nil)
    }

    /// Ein Versuch, der nie eine Meldung sah, hinterlässt keine Zählung — eine Nullbilanz wäre
    /// Rauschen, und mit der beobachtungsgetriebenen Erzeugung entsteht sie gar nicht erst.
    @Test func anAttemptWithoutAnyReportLeavesNoCounters() async throws {
        let harness = try DownloadHarness()
        let task = Task { await harness.coordinator.run() }
        defer { harness.transport.finish(); task.cancel() }
        let (row, attempt) = try await startDownloading(harness)

        harness.transport.emit(.transferFailed(attemptID: attempt, reason: .networkUnavailable))
        await waitUntil("Zeile gescheitert") {
            (try? await harness.snapshot(row.id))?.status == .failed
        }
        #expect(await harness.coordinator.progressCounters.isEmpty)
    }

    /// **Ein übernommener Hintergrund-Transfer wird gezählt**.
    ///
    /// Der Normalfall, nicht der Sonderfall: Ein Download überlebt den Neustart der App. Mit der
    /// beobachtungsgetriebenen Erzeugung braucht das keinen eigenen Anstoß mehr — seine erste
    /// Meldung legt die Bilanz an, und `startedAtBytes` zeigt, dass sie mittendrin beginnt.
    @Test func anAdoptedTransferIsCountedFromItsFirstReport() async throws {
        let harness = try DownloadHarness()
        let row = try await harness.enqueue(streamID: "movie-1")
        let attempt = UUID()
        _ = try await harness.registry.apply(.claimed(attemptID: attempt), to: row.id)
        _ = try await harness.registry.apply(
            .taskStarted(attemptID: attempt, expectedByteCount: nil), to: row.id
        )
        await harness.transport.setAlive([.wifiOnly: [attempt]])

        let task = Task { await harness.coordinator.run() }
        defer { harness.transport.finish(); task.cancel() }
        await waitUntil("Startabgleich hat den lebenden Auftrag übernommen") {
            let status = try? await harness.snapshot(row.id)?.status
            return status == .downloading
        }

        harness.transport.emit(.progressed(
            attemptID: attempt, byteCount: 800_000_000, expectedByteCount: nil
        ))
        await waitUntil("Meldung des übernommenen Auftrags gezählt") {
            await harness.coordinator.progressCounters[attempt]?.seen == 1
        }

        let counters = try #require(await harness.coordinator.progressCounters[attempt])
        // Der Einstieg mittendrin ist beobachtet, nicht behauptet.
        #expect(counters.startedAtBytes == 800_000_000)
    }

    /// **Auch ein Auftrag, der beim Neustart schon im Abbruch steckt, wird gezählt**.
    ///
    /// Steht die Zeile auf `cancelling`, lebt ihr Systemauftrag weiter und meldet bis zu seinem
    /// Ende. Ein Zustandsfilter existiert nicht mehr — die Meldung selbst legt ihre Bilanz an.
    @Test func aLiveAttemptInCancellingStateIsCountedToo() async throws {
        let harness = try DownloadHarness()
        let row = try await harness.enqueue(streamID: "movie-1")
        let attempt = UUID()
        _ = try await harness.registry.apply(.claimed(attemptID: attempt), to: row.id)
        _ = try await harness.registry.apply(
            .taskStarted(attemptID: attempt, expectedByteCount: nil), to: row.id
        )
        _ = try await harness.registry.apply(.userRequestedCancel, to: row.id)
        #expect(try await harness.snapshot(row.id)?.status == .cancelling)
        await harness.transport.setAlive([.wifiOnly: [attempt]])
        await harness.transport.setEmitsCancellationEvent(false)

        let task = Task { await harness.coordinator.run() }
        defer { harness.transport.finish(); task.cancel() }

        harness.transport.emit(.progressed(
            attemptID: attempt, byteCount: 4_000_000, expectedByteCount: nil
        ))
        await waitUntil("Gepufferte Meldung gezählt") {
            await harness.coordinator.progressCounters[attempt]?.seen == 1
        }
    }

    /// **Ein Abbruchwunsch beendet die Bilanz nicht — erst die letzte Meldung tut das**.
    @Test func aCancelRequestDoesNotEndTheBalanceBeforeTheLastReport() async throws {
        let harness = try DownloadHarness()
        await harness.transport.setEmitsCancellationEvent(false)
        let task = Task { await harness.coordinator.run() }
        defer { harness.transport.finish(); task.cancel() }
        let (row, attempt) = try await startDownloading(harness)

        harness.transport.emit(.progressed(
            attemptID: attempt, byteCount: 1_500_000, expectedByteCount: nil
        ))
        await waitUntil("Erste Meldung verbucht") {
            (try? await harness.snapshot(row.id))?.byteCount == 1_500_000
        }

        _ = await harness.coordinator.cancel(id: row.id)
        #expect(await harness.coordinator.progressCounters[attempt] != nil)

        harness.transport.emit(.progressed(
            attemptID: attempt, byteCount: 3_000_000, expectedByteCount: nil
        ))
        await waitUntil("Nachzügler gezählt") {
            await harness.coordinator.progressCounters[attempt]?.seen == 2
        }

        harness.transport.emit(.taskCancelled(attemptID: attempt))
        await waitUntil("Bilanz abgeschlossen") {
            await harness.coordinator.progressCounters[attempt] == nil
        }
    }

    /// Jede der drei Endmeldungen schließt ab, der Fortschritt und der Sitzungsmarker nicht.
    @Test func onlyTerminalEventsEndAnAttempt() {
        let attemptID = UUID()
        #expect(DownloadTransportEvent.fileStaged(
            attemptID: attemptID, containerExtension: "mp4"
        ).terminalAttemptID == attemptID)
        #expect(DownloadTransportEvent.transferFailed(
            attemptID: attemptID, reason: .timedOut
        ).terminalAttemptID == attemptID)
        #expect(DownloadTransportEvent.taskCancelled(attemptID: attemptID).terminalAttemptID == attemptID)
        #expect(DownloadTransportEvent.progressed(
            attemptID: attemptID, byteCount: 1, expectedByteCount: nil
        ).terminalAttemptID == nil)
        #expect(DownloadTransportEvent.backgroundEventsFinished(pool: .wifiOnly).terminalAttemptID == nil)
    }
}
