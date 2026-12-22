import Foundation
import Testing
import IPTVModels
@testable import IPTVSync
@testable import IPTVDownloads

/// Die Zugangs-Wache (B-859): Schärfen je Netzklasse, Wachstum, Rennen und Räumen.
///
/// **Namensliste dieser Datei** (Zusage, gegen die die Testanzahl gehalten wird):
/// 1. `theWatchWaitsTwentySecondsOnAnUnrestrictedNetwork`
/// 2. `theWatchWaitsSixtySecondsOnAnExpensiveNetwork`
/// 3. `noWatchStandsBeforeTheFirstByte`
/// 4. `aGrowingTransferSurvivesTheWatchAndIsRearmed`
/// 5. `bytesArrivingDuringTheSuspensionWithdrawTheIntent`
/// 6. `aClassBoundaryDisarmsTheWatchAndItIsNotRearmed`
/// 7. `anExpiredWatchAfterABoundaryDoesNothing`
/// 8. `aTerminalEventDisarmsTheWatch`
/// 9. `onTheExpensivePathTheOldWatchFiringFirstStillSuspends`
/// 10. `onTheExpensivePathTheContentionWatchFiringFirstStillSuspends`
/// 11. `aGenuineNetworkChangeStillTakesTheHealingPath`
/// 12. `aWindowThatSpannedTheBackgroundDoesNotJudge`
/// 13. `aWindowExpiringBeforeTheBackgroundIsDeliveredDoesNotJudge`
/// 14. `theProgressStallWatchAlsoIgnoresABackgroundWindow`
/// 15. `goingToTheBackgroundDuringTheSuspensionKeepsTheTransferAndRearms`
/// 16. `goingToTheBackgroundDuringTheHealingCancelKeepsTheTransfer`
@Suite struct DownloadContentionWatchTests {

    private struct Armed {
        let harness: DownloadHarness
        let task: Task<Void, Never>
        let row: DownloadSnapshot
        let attempt: UUID
    }

    private func armed(on networkClass: DownloadNetworkClass) async throws -> Armed {
        let harness = try DownloadHarness(contentionWatch: true)
        let task = Task { await harness.coordinator.run() }
        let (row, attempt) = try await harness.startCellularDownload(on: networkClass)
        harness.transport.emit(
            .progressed(attemptID: attempt, byteCount: 1_000, expectedByteCount: nil)
        )
        await waitUntil("Die Wache steht") { harness.contentionDeadlines.pendingCount == 1 }
        return Armed(harness: harness, task: task, row: row, attempt: attempt)
    }

    @Test func theWatchWaitsTwentySecondsOnAnUnrestrictedNetwork() async throws {
        let fixture = try await armed(on: .unrestricted)
        defer { fixture.harness.transport.finish(); fixture.task.cancel() }
        #expect(fixture.harness.contentionDeadlines.lastArmedDuration == 20)
    }

    @Test func theWatchWaitsSixtySecondsOnAnExpensiveNetwork() async throws {
        let fixture = try await armed(on: .expensive)
        defer { fixture.harness.transport.finish(); fixture.task.cancel() }
        #expect(fixture.harness.contentionDeadlines.lastArmedDuration == 60)
    }

    @Test func noWatchStandsBeforeTheFirstByte() async throws {
        let harness = try DownloadHarness(contentionWatch: true)
        let task = Task { await harness.coordinator.run() }
        defer { harness.transport.finish(); task.cancel() }

        _ = try await harness.startCellularDownload(on: .unrestricted)

        // Ohne Byte ist Stillstand Sache der Erste-Byte-Frist, nicht dieser Wache.
        #expect(harness.contentionDeadlines.pendingCount == 0)
        #expect(harness.contentionDeadlines.armedCount == 0)
    }

    @Test func aGrowingTransferSurvivesTheWatchAndIsRearmed() async throws {
        let fixture = try await armed(on: .unrestricted)
        let harness = fixture.harness
        defer { harness.transport.finish(); fixture.task.cancel() }
        await harness.transport.setReceivedByteCount(4_000, for: fixture.attempt)

        await harness.contentionDeadlines.fire()

        let running = try #require(try await harness.snapshot(fixture.row.id))
        #expect(running.status == .downloading)
        #expect(running.suspensionReason == nil)
        #expect(await harness.transport.calls.contains(.suspend(fixture.attempt)) == false)
        #expect(harness.contentionDeadlines.pendingCount == 1)
        #expect(harness.contentionDeadlines.armedCount == 2)
    }

    @Test func bytesArrivingDuringTheSuspensionWithdrawTheIntent() async throws {
        let fixture = try await armed(on: .unrestricted)
        let harness = fixture.harness
        defer { harness.transport.finish(); fixture.task.cancel() }
        // Die Vorprüfung sieht Stille, der Abbruch im Transport-Block sieht Bytes.
        await harness.transport.setBytesArrivingAfterFirstQuery(9_000, for: fixture.attempt)

        await harness.contentionDeadlines.fire()

        await waitUntil("Die Absicht ist zurückgenommen") {
            (try? await harness.snapshot(fixture.row.id))?.status == .downloading
        }
        let running = try #require(try await harness.snapshot(fixture.row.id))
        #expect(running.suspensionReason == nil)
        #expect(await harness.transport.calls.contains(.suspend(fixture.attempt)) == false)
        #expect(harness.contentionDeadlines.pendingCount == 1, "Die Wache wacht weiter.")
    }

    @Test func aClassBoundaryDisarmsTheWatchAndItIsNotRearmed() async throws {
        let fixture = try await armed(on: .expensive)
        let harness = fixture.harness
        defer { harness.transport.finish(); fixture.task.cancel() }

        await harness.coordinator.networkClassChanged(.unrestricted)
        #expect(harness.contentionDeadlines.pendingCount == 0)

        // Weitere Meldungen schärfen sie nicht neu: Seit dem Beginn lag eine Grenze.
        harness.transport.emit(.progressed(
            attemptID: fixture.attempt, byteCount: 2_000_000, expectedByteCount: nil
        ))
        await waitUntil("Fortschritt erreicht die Anzeige") {
            await harness.progress.reports.last?.bytes == 2_000_000
        }
        #expect(harness.contentionDeadlines.pendingCount == 0)
    }

    @Test func anExpiredWatchAfterABoundaryDoesNothing() async throws {
        let fixture = try await armed(on: .unrestricted)
        let harness = fixture.harness
        defer { harness.transport.finish(); fixture.task.cancel() }
        await harness.transport.setReceivedByteCount(1_000, for: fixture.attempt)
        // Der Callback, dessen Schlaf schon vorbei ist, steht noch vor der Tür des Aktors.
        let detached = harness.contentionDeadlines.detachPending()

        await harness.coordinator.networkClassChanged(.expensive)
        await harness.contentionDeadlines.fireDetached(detached)

        let running = try #require(try await harness.snapshot(fixture.row.id))
        #expect(running.status == .downloading)
        #expect(await harness.transport.calls.contains(.suspend(fixture.attempt)) == false)
    }

    @Test func aTerminalEventDisarmsTheWatch() async throws {
        let fixture = try await armed(on: .unrestricted)
        let harness = fixture.harness
        defer { harness.transport.finish(); fixture.task.cancel() }

        harness.transport.emit(
            .transferFailed(attemptID: fixture.attempt, reason: .transferFailed)
        )

        await waitUntil("Die Wache ist abbestellt") { harness.contentionDeadlines.pendingCount == 0 }
    }

    // MARK: - Vorrang auf dem teuren Pfad

    /// Beide Wachen stehen, Byte-Stand unverändert, Fortsetzungsblock vorgesehen.
    private func bothWatchesArmed() async throws -> Armed {
        let fixture = try await armed(on: .expensive)
        let harness = fixture.harness
        // Die alte Fortschritts-Frist schärft mit der ersten Meldung ebenfalls.
        await waitUntil("Die alte Fortschritts-Frist steht") { harness.deadlines.pendingCount >= 1 }
        await waitUntil("Der Stand ist gespeichert") {
            (try? await harness.snapshot(fixture.row.id))?.byteCount == 1_000
        }
        await harness.transport.setReceivedByteCount(1_000, for: fixture.attempt)
        await harness.transport.setResumable(fixture.attempt)
        return fixture
    }

    private func expectSuspendedAndNotRestarted(_ fixture: Armed) async throws {
        let harness = fixture.harness
        await waitUntil("Zeile wartet") {
            (try? await harness.snapshot(fixture.row.id))?.status == .suspended
        }
        await harness.coordinator.schedulePass()
        let waiting = try #require(try await harness.snapshot(fixture.row.id))
        #expect(waiting.status == .suspended)
        #expect(waiting.currentAttemptID == fixture.attempt)
        #expect(waiting.byteCount == 1_000)
        #expect(await harness.transport.holdsResumeData(fixture.attempt))
        #expect(await harness.transport.cancelledAttempts.isEmpty)
        #expect(await harness.transport.begunAttempts == [fixture.attempt], "Kein Neuanlauf ohne Freigabe.")

        _ = await harness.coordinator.retry(id: fixture.row.id)
        await waitUntil("Fortsetzung läuft") {
            (try? await harness.snapshot(fixture.row.id))?.status == .downloading
        }
        #expect(await harness.transport.begunWithResume == [fixture.attempt])
    }

    @Test func onTheExpensivePathTheOldWatchFiringFirstStillSuspends() async throws {
        let fixture = try await bothWatchesArmed()
        defer { fixture.harness.transport.finish(); fixture.task.cancel() }

        await fixture.harness.deadlines.fire()
        await fixture.harness.contentionDeadlines.fire()

        try await expectSuspendedAndNotRestarted(fixture)
    }

    @Test func onTheExpensivePathTheContentionWatchFiringFirstStillSuspends() async throws {
        let fixture = try await bothWatchesArmed()
        defer { fixture.harness.transport.finish(); fixture.task.cancel() }

        await fixture.harness.contentionDeadlines.fire()
        await fixture.harness.deadlines.fire()

        try await expectSuspendedAndNotRestarted(fixture)
    }

    @Test func aGenuineNetworkChangeStillTakesTheHealingPath() async throws {
        let harness = try DownloadHarness(contentionWatch: true)
        let task = Task { await harness.coordinator.run() }
        defer { harness.transport.finish(); task.cancel() }
        let (row, attempt) = try await harness.startCellularDownload(on: .unrestricted)
        // Das Netz wechselt unter dem Auftrag: Ab hier gilt der Heilweg aus B-735.
        await harness.coordinator.networkClassChanged(.expensive)
        harness.transport.emit(.progressed(attemptID: attempt, byteCount: 1_000, expectedByteCount: nil))
        await waitUntil("Fortschritt ist verbucht") {
            (try? await harness.snapshot(row.id))?.byteCount == 1_000
        }
        await harness.transport.setReceivedByteCount(1_000, for: attempt)
        #expect(harness.contentionDeadlines.pendingCount == 0, "Nach einer Grenze keine Zugangs-Wache.")

        await harness.deadlines.fire()

        // B-735 unverändert: Rückkehr in die Warteschlange, kein Wartezustand für die Nutzerin.
        await waitUntil("Zeile kehrt zurück") {
            (try? await harness.snapshot(row.id))?.status == .queued
        }
        #expect(await harness.transport.calls.contains(.suspend(attempt)) == false)
        #expect(await harness.transport.cancelledAttempts.contains(attempt))
    }

    // MARK: - Nur ein Fenster im Vordergrund ist ein Befund (B-920)

    /// Am Gerät: App im Hintergrund, später geöffnet — die Frist lief beim Öffnen sofort ab, und
    /// ein gesunder Download stand auf „Zugang wird gerade anderswo genutzt".
    @Test func aWindowThatSpannedTheBackgroundDoesNotJudge() async throws {
        let fixture = try await armed(on: .unrestricted)
        let harness = fixture.harness
        defer { harness.transport.finish(); fixture.task.cancel() }
        await harness.transport.setReceivedByteCount(1_000, for: fixture.attempt)
        await harness.setAppActive(false)
        await harness.setAppActive(true)

        await harness.contentionDeadlines.fire()

        let running = try #require(try await harness.snapshot(fixture.row.id))
        #expect(running.status == .downloading)
        #expect(await harness.transport.calls.contains(.suspend(fixture.attempt)) == false)
        #expect(harness.contentionDeadlines.pendingCount == 1, "Neues Fenster statt Urteil.")

        // Ein volles Fenster im Vordergrund ohne Bytes urteilt wie bisher.
        await harness.contentionDeadlines.fire()
        await waitUntil("Zeile wartet") {
            (try? await harness.snapshot(fixture.row.id))?.status == .suspended
        }
    }

    /// Die Zustellung der App-Lage läuft lose; beim Fortsetzen kann die Frist vor ihr abgelaufen
    /// sein. Gefragt wird deshalb die Quelle.
    @Test func aWindowExpiringBeforeTheBackgroundIsDeliveredDoesNotJudge() async throws {
        let fixture = try await armed(on: .unrestricted)
        let harness = fixture.harness
        defer { harness.transport.finish(); fixture.task.cancel() }
        await harness.transport.setReceivedByteCount(1_000, for: fixture.attempt)
        harness.appPhase.set(active: false)

        await harness.contentionDeadlines.fire()

        let running = try #require(try await harness.snapshot(fixture.row.id))
        #expect(running.status == .downloading)
        #expect(await harness.transport.calls.contains(.suspend(fixture.attempt)) == false)
    }

    @Test func theProgressStallWatchAlsoIgnoresABackgroundWindow() async throws {
        let fixture = try await bothWatchesArmed()
        let harness = fixture.harness
        defer { harness.transport.finish(); fixture.task.cancel() }
        await harness.setAppActive(false)
        await harness.setAppActive(true)

        await harness.deadlines.fire()

        let running = try #require(try await harness.snapshot(fixture.row.id))
        #expect(running.status == .downloading)
        #expect(await harness.transport.calls.contains(.suspend(fixture.attempt)) == false)
        #expect(await harness.transport.cancelledAttempts.isEmpty)
    }

    /// Wird die Hintergrundmeldung erst zugestellt, während der Abbruch am Transport
    /// wartet, entzieht sie ihm die Erlaubnis — und die Wache steht danach wieder.
    @Test func goingToTheBackgroundDuringTheSuspensionKeepsTheTransferAndRearms() async throws {
        let fixture = try await armed(on: .unrestricted)
        let harness = fixture.harness
        defer { harness.transport.finish(); fixture.task.cancel() }
        await harness.transport.setReceivedByteCount(1_000, for: fixture.attempt)
        let gate = TestSignal()
        await harness.transport.setCancelGate(gate)
        let firing = Task { await harness.contentionDeadlines.fire() }
        await waitUntil("Der Transport wartet vor der Zurückstellung") {
            await harness.transport.isWaitingInCancel
        }

        await harness.setAppActive(false)
        await gate.open()
        await firing.value

        await waitUntil("Die Absicht ist zurückgenommen") {
            (try? await harness.snapshot(fixture.row.id))?.status == .downloading
        }
        #expect(await harness.transport.calls.contains(.suspend(fixture.attempt)) == false)
        #expect(harness.contentionDeadlines.pendingCount == 1, "Die Wache steht wieder.")
    }

    /// Der Heilweg der Fortschritts-Frist (ohne Zugangs-Wache) hält dieselbe Regel.
    @Test func goingToTheBackgroundDuringTheHealingCancelKeepsTheTransfer() async throws {
        let fixture = try await armedProgressStallHarness()
        let harness = fixture.harness
        defer { harness.transport.finish(); fixture.task.cancel() }
        await harness.transport.setReceivedByteCount(1_000, for: fixture.attemptID)
        let gate = TestSignal()
        await harness.transport.setCancelGate(gate)
        let firing = Task { await harness.deadlines.fire() }
        await waitUntil("Der bedingte Abbruch wartet am Transport") {
            await harness.transport.isWaitingInCancel
        }

        await harness.setAppActive(false)
        await gate.open()
        await firing.value

        await waitUntil("Der Transfer läuft weiter") {
            (try? await harness.snapshot(fixture.row.id))?.status == .downloading
        }
        #expect(await harness.transport.cancelledAttempts.contains(fixture.attemptID) == false)
    }
}
