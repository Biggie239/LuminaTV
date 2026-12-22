import Foundation
import Testing
import IPTVModels
@testable import IPTVSync
@testable import IPTVDownloads

/// Die Fortschritts-Frist auf dem **teuren** Pfad, nach dem ersten Byte (B-735 PR 2) —
/// **Lebenszyklus**: Schärfen, Zuschnitt, Nachschärfen, Räumen, Token-Guard, Lesefehler.
///
/// Ausgang und Budget stehen in der Schwesterdatei `DownloadProgressStallRequeueTests`; beide
/// teilen sich die Aufbauten aus `DownloadProgressStallTestSupport`. Die Trennung folgt keiner
/// technischen Notwendigkeit, sondern der SwiftLint-Schwelle für Datei- und Typlänge — deshalb
/// führt jede Datei ihre eigene Namensliste, und beide zusammen ergeben wieder die volle Zusage.
///
/// **Der Defekt, den sie schließt:** Beim Wechsel WLAN → Mobilfunk wird ein laufender Transfer
/// korrekt nicht verdrängt — die Sitzung darf weiter übertragen. Aber danach schaute niemand mehr
/// hin: Die Erste-Byte-Frist fragt nur „ist je ein Byte angekommen?", und bei vorhandenem Bestand
/// lautet die Antwort „ja". Ein Transfer, der **nach** seinen ersten Bytes verstummt, lief damit
/// in die 24-Stunden-Frist aus B-682, während die Zeile sichtbar auf „Wird geladen" stand.
///
/// **Namensliste dieser Datei** (Zusage, gegen die die Testanzahl gehalten wird):
/// 1. `aGrowingTransferSurvivesTheWatchAndIsRearmed`
/// 2. `theFirstProgressReportArmsTheWatchExactlyOnce`
/// 3. `theWatchIsNotArmedOnAnUnrestrictedPath`
/// 4. `switchingToExpensiveWithExistingBytesArmsTheWatch`
/// 5. `switchingToExpensiveWithoutBytesLeavesTheFirstByteDeadlineInCharge`
/// 6. `aClassBoundaryDisarmsTheWatchAndInvalidatesThePermit`
/// 7. `aTerminalEventDisarmsTheWatch`
/// 8. `aStaleWatchCallbackDoesNotConsumeTheReplacement`
/// 9. `anUnreadableRowRearmsTheWatchInsteadOfAbandoningIt`
/// 10. `aWiFiOnlyPoolNeverCarriesTheWatch`
@Suite struct DownloadProgressStallWatchTests {

    // MARK: - Wachstum überlebt die Frist

    @Test func aGrowingTransferSurvivesTheWatchAndIsRearmed() async throws {
        let fixture = try await armedProgressStallHarness()
        let harness = fixture.harness
        let task = fixture.task
        let row = fixture.row
        let attemptID = fixture.attemptID
        defer { harness.transport.finish(); task.cancel() }

        await harness.transport.setReceivedByteCount(2_000, for: attemptID)
        await harness.deadlines.fire()

        let running = try #require(try await harness.snapshot(row.id))
        #expect(running.status == .downloading)
        #expect(running.currentAttemptID == attemptID)
        #expect(await harness.transport.cancelledAttempts.contains(attemptID) == false)
        #expect(harness.deadlines.pendingCount >= 1)
        #expect(harness.deadlines.lastArmedDuration == DownloadPolicy.progressStallTimeout)
    }

    // MARK: - Der Zuschnitt: einmal je Versuch, nur auf dem teuren Pfad

    @Test func theFirstProgressReportArmsTheWatchExactlyOnce() async throws {
        let fixture = try await armedProgressStallHarness(byteCount: 500)
        let harness = fixture.harness
        let task = fixture.task
        let attemptID = fixture.attemptID
        defer { harness.transport.finish(); task.cancel() }
        #expect(harness.deadlines.pendingCount == 1)

        harness.transport.emit(
            .progressed(attemptID: attemptID, byteCount: 2_000_000, expectedByteCount: nil)
        )
        await waitUntil("Zweiter Fortschritt meldet sich an der Anzeige") {
            await harness.progress.reports.last?.bytes == 2_000_000
        }
        // Die zweite Meldung schärft nicht erneut: Der Erste-Byte-Griff existiert nur einmal.
        #expect(harness.deadlines.pendingCount == 1)
    }

    @Test func theWatchIsNotArmedOnAnUnrestrictedPath() async throws {
        let fixture = try await armedProgressStallHarness(on: .unrestricted)
        let harness = fixture.harness
        let task = fixture.task
        defer { harness.transport.finish(); task.cancel() }
        // Im WLAN ist Stillstand kein Befund — dieselbe Regel wie bei der Erste-Byte-Frist.
        #expect(harness.deadlines.pendingCount == 0)
    }

    @Test func aWiFiOnlyPoolNeverCarriesTheWatch() async throws {
        let harness = try DownloadHarness()
        let task = Task { await harness.coordinator.run() }
        defer { harness.transport.finish(); task.cancel() }

        let row = try await harness.enqueue(allowsCellular: false)
        await harness.coordinator.networkClassChanged(.unrestricted)
        await waitUntil("WLAN-Transfer läuft") {
            (try? await harness.snapshot(row.id))?.status == .downloading
        }
        let attemptID = try #require(try await harness.snapshot(row.id)?.currentAttemptID)

        harness.transport.emit(
            .progressed(attemptID: attemptID, byteCount: 500, expectedByteCount: nil)
        )
        await waitUntil("Fortschritt ist verbucht") {
            (try? await harness.snapshot(row.id))?.byteCount == 500
        }
        // Eine WLAN-only-Sitzung trägt nie den Erste-Byte-Griff — es gibt also auch nichts, an
        // dem S1 anschlägt. Der Zuschnitt `pool == .allowsCellular` in `armProgressStallWatch`
        // greift zusätzlich ohnehin.
        #expect(harness.deadlines.pendingCount == 0)
    }

    // MARK: - Schärf-Anlass S2: der Klassenwechsel selbst

    @Test func switchingToExpensiveWithExistingBytesArmsTheWatch() async throws {
        let fixture = try await armedProgressStallHarness(
            on: .unrestricted, byteCount: 2_000_000
        )
        let harness = fixture.harness
        let task = fixture.task
        let attemptID = fixture.attemptID
        defer { harness.transport.finish(); task.cancel() }
        #expect(harness.deadlines.pendingCount == 0)
        await harness.transport.setReceivedByteCount(2_000_000, for: attemptID)

        await harness.coordinator.networkClassChanged(.expensive)

        // Zwei Fristen: die Erste-Byte-Frist (unbedingt geschärft) UND die Fortschritts-Frist
        // (S2, weil ein Bestand über null bekannt ist).
        #expect(harness.deadlines.pendingCount == 2)
    }

    @Test func switchingToExpensiveWithoutBytesLeavesTheFirstByteDeadlineInCharge() async throws {
        let harness = try DownloadHarness()
        let task = Task { await harness.coordinator.run() }
        defer { harness.transport.finish(); task.cancel() }

        _ = try await harness.startCellularDownload(on: .unrestricted)
        await harness.coordinator.networkClassChanged(.expensive)

        // Ohne Bestand ist allein die Erste-Byte-Frist zuständig — zwei Fristen auf denselben
        // Null-Byte-Fall wären eine zweite Beurteilung derselben Frage.
        #expect(harness.deadlines.pendingCount == 1)
        #expect(harness.deadlines.lastArmedDuration == DownloadPolicy.firstByteTimeout)
    }

    // MARK: - Die Erlaubnis gehört der Epoche

    @Test func aClassBoundaryDisarmsTheWatchAndInvalidatesThePermit() async throws {
        let fixture = try await armedProgressStallHarness()
        let harness = fixture.harness
        let task = fixture.task
        let row = fixture.row
        let attemptID = fixture.attemptID
        defer { harness.transport.finish(); task.cancel() }

        let gate = TestSignal()
        await harness.transport.setCancelGate(gate)
        let firing = Task { await harness.deadlines.fire() }
        await waitUntil("Der bedingte Abbruch wartet am Transport") {
            await harness.transport.isWaitingInCancel
        }
        // Der Wechsel weg von `expensive` entschärft die Fortschritts-Frist UND macht die
        // gerade wartende Erlaubnis ungültig — im selben Block, der auch den Byte-Stand liest.
        await harness.coordinator.networkClassChanged(.unrestricted)
        await gate.open()
        await firing.value

        let running = try #require(try await harness.snapshot(row.id))
        #expect(running.currentAttemptID == attemptID)
        #expect(running.status == .downloading)
        #expect(await harness.transport.cancelledAttempts.contains(attemptID) == false)
    }

    @Test func aTerminalEventDisarmsTheWatch() async throws {
        let fixture = try await armedProgressStallHarness()
        let harness = fixture.harness
        let task = fixture.task
        let row = fixture.row
        let attemptID = fixture.attemptID
        defer { harness.transport.finish(); task.cancel() }
        #expect(harness.deadlines.pendingCount == 1)

        harness.transport.emit(.transferFailed(attemptID: attemptID, reason: .timedOut))
        // **Nicht auf eine geänderte `currentAttemptID` warten:** Ein gewöhnliches Scheitern ohne
        // Rückfallkandidaten lässt die Kennung an der Zeile stehen — nur der Status wechselt.
        await waitUntil("Der Versuch ist beendet") {
            (try? await harness.snapshot(row.id))?.status == .failed
        }
        // Sonst feuerte ein verwaister Griff gegen den Nachfolger.
        #expect(harness.deadlines.pendingCount == 0)
        await harness.deadlines.fire()
        #expect(try await harness.snapshot(row.id)?.status == .failed)
    }

    @Test func aStaleWatchCallbackDoesNotConsumeTheReplacement() async throws {
        let fixture = try await armedProgressStallHarness()
        let harness = fixture.harness
        let task = fixture.task
        let row = fixture.row
        let attemptID = fixture.attemptID
        defer { harness.transport.finish(); task.cancel() }

        let stale = harness.deadlines.detachPending()
        #expect(stale.isEmpty == false)

        await harness.transport.setReceivedByteCount(1_000, for: attemptID)
        await harness.coordinator.networkClassChanged(.unrestricted)
        await harness.coordinator.networkClassChanged(.expensive)
        #expect(harness.deadlines.pendingCount >= 1)

        await harness.deadlines.fireDetached(stale)

        let stillRunning = try #require(try await harness.snapshot(row.id))
        #expect(stillRunning.currentAttemptID == attemptID)
        #expect(stillRunning.status == .downloading)
        #expect(await harness.transport.cancelledAttempts.contains(attemptID) == false)

        await harness.deadlines.fire()
        await waitUntil("Zeile kehrt nach der echten Frist in die Warteschlange zurück") {
            (try? await harness.snapshot(row.id))?.status == .queued
        }
    }

    @Test func anUnreadableRowRearmsTheWatchInsteadOfAbandoningIt() async throws {
        let harness = try DownloadHarness()
        let operations = DownloadActivationRestartOperationsFake(registry: harness.registry)
        let coordinator = progressStallLookupCoordinator(for: harness, lookup: operations)
        let task = Task { await coordinator.run() }
        defer { harness.transport.finish(); task.cancel() }
        // Im Vordergrund begonnen: Die Frist urteilt nur über ein aktives Fenster (B-920).
        await harness.setAppActive(true, on: coordinator)

        let row = try await harness.enqueue(allowsCellular: true)
        await coordinator.networkClassChanged(.expensive)
        await waitUntil("Mobilfunk-Transfer läuft") {
            (try? await harness.snapshot(row.id))?.status == .downloading
        }
        let attemptID = try #require(try await harness.snapshot(row.id)?.currentAttemptID)
        harness.transport.emit(
            .progressed(attemptID: attemptID, byteCount: 1_000, expectedByteCount: nil)
        )
        await waitUntil("Erster Fortschritt ist verbucht") {
            (try? await harness.snapshot(row.id))?.byteCount == 1_000
        }
        await operations.failNextLookups(1)

        await harness.deadlines.fire()

        let stillRunning = try #require(try await harness.snapshot(row.id))
        #expect(stillRunning.currentAttemptID == attemptID)
        #expect(stillRunning.status == .downloading)
        #expect(await harness.transport.cancelledAttempts.contains(attemptID) == false)
        #expect(harness.deadlines.pendingCount >= 1)

        await harness.deadlines.fire()
        await waitUntil("Der stumme Transfer ist nach dem zweiten Anlauf zurückgestellt") {
            (try? await harness.snapshot(row.id))?.status == .queued
        }
    }
}
