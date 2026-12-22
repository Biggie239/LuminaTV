import Foundation
import Testing
import IPTVModels
@testable import IPTVSync
@testable import IPTVDownloads

/// Die Fortschritts-Frist auf dem **teuren** Pfad, nach dem ersten Byte (B-735 PR 2) —
/// **Ausgang und Budget**: Rückkehr in die Warteschlange, sofortiger Neustart, das Rennen
/// zwischen Prüfung und Abbruch, und das Budget je Netz-Epoche.
///
/// Der Lebenszyklus der Wache (Schärfen, Zuschnitt, Nachschärfen, Räumen, Token-Guard,
/// Lesefehler) steht in der Schwesterdatei `DownloadProgressStallWatchTests`; beide teilen sich
/// die Aufbauten aus `DownloadProgressStallTestSupport`. Die Trennung folgt keiner technischen
/// Notwendigkeit, sondern der SwiftLint-Schwelle für Datei- und Typlänge — deshalb führt jede
/// Datei ihre eigene Namensliste, und beide zusammen ergeben wieder die volle Zusage.
///
/// **Soll:** Verstummt der Fluss auf dem teuren Pfad, kehrt die Zeile nach `queued` zurück und
/// startet regulär neu — **ohne** die Marke `cellularStalled`, damit sie im Mobilfunk sofort
/// wieder wählbar ist. Ein Requeue je Zeile und Netz-Epoche ist das Budget dieser Wache; ein
/// zäher, aber nie ganz stummer Pfad soll sich nicht endlos requeuen, sondern einmal ehrlich
/// scheitern.
///
/// **Namensliste dieser Datei** (Zusage, gegen die die Testanzahl gehalten wird):
/// 1. `aTransferThatWentSilentAfterBytesReturnsToTheQueue`
/// 2. `theRequeuedRowRestartsImmediatelyOnCellular`
/// 3. `aByteArrivingBetweenCheckAndCancellationWithdrawsTheRequeue`
/// 4. `theSecondSilenceInTheSameEpochIsNotRequeued`
/// 5. `aFreshEpochRestoresTheWatchBudget`
/// 6. `theRequeueLeavesTheHealingBudgetUntouched`
/// 7. `theProgressStallWatchMatchesTheFirstByteWindow`
/// 8. `theRequeueBudgetIsClearedWhenTheEpochRotates`
@Suite struct DownloadProgressStallRequeueTests {

    // MARK: - Stille nach Bestand kehrt in die Warteschlange zurück

    @Test func aTransferThatWentSilentAfterBytesReturnsToTheQueue() async throws {
        let fixture = try await armedProgressStallHarness()
        let harness = fixture.harness
        let task = fixture.task
        let row = fixture.row
        let attemptID = fixture.attemptID
        defer { harness.transport.finish(); task.cancel() }

        // Die Erste-Byte-Frist ist mit der Meldung erloschen; nur die Fortschritts-Frist steht.
        #expect(harness.deadlines.pendingCount == 1)

        await harness.deadlines.fire()

        await waitUntil("Zeile kehrt sichtbar in die Warteschlange zurück") {
            (try? await harness.snapshot(row.id))?.status == .queued
        }
        let waiting = try #require(try await harness.snapshot(row.id))
        // **Der ganze Punkt von B-735 PR 2:** keine Marke, damit die Zeile auf dem teuren Pfad
        // sofort wieder wählbar ist.
        #expect(waiting.cellularStalled == false)
        #expect(await harness.transport.cancelledAttempts.contains(attemptID))
        // **Kein `expectNoStalledOccupiedRows()` hier:** Anders als bei `cellularStalled == true`
        // ist diese Zeile sofort wieder wählbar — der Scheduler kann sie im selben Atemzug wie
        // den Abbruch neu beanspruchen, bevor dieser Test erneut liest. Die Invariante selbst
        // verifiziert `theRequeuedRowRestartsImmediatelyOnCellular`.
    }

    @Test func theRequeuedRowRestartsImmediatelyOnCellular() async throws {
        let fixture = try await armedProgressStallHarness()
        let harness = fixture.harness
        let task = fixture.task
        let row = fixture.row
        let attemptID = fixture.attemptID
        defer { harness.transport.finish(); task.cancel() }

        await harness.deadlines.fire()

        // **Kein „wartet auf WLAN":** Ohne Marke ist die Zeile auf dem teuren Pfad sofort wieder
        // startbar — kein Netzwechsel nötig, kein fremder Anlass.
        await waitUntil("Zeile startet erneut auf dem teuren Pfad") {
            guard let snapshot = try? await harness.snapshot(row.id) else { return false }
            return snapshot.status == .downloading && snapshot.currentAttemptID != attemptID
        }
        #expect(await harness.transport.begunAttempts.count == 2)
    }

    @Test func aByteArrivingBetweenCheckAndCancellationWithdrawsTheRequeue() async throws {
        let fixture = try await armedProgressStallHarness()
        let harness = fixture.harness
        let task = fixture.task
        let row = fixture.row
        let attemptID = fixture.attemptID
        defer { harness.transport.finish(); task.cancel() }
        // Die Vorprüfung sieht die Basislinie, der Abbruch sieht Bytes.
        await harness.transport.setBytesArrivingAfterFirstQuery(2_048, for: attemptID)

        await harness.deadlines.fire()

        await waitUntil("Der Transfer ist wiederbelebt") {
            (try? await harness.snapshot(row.id))?.status == .downloading
        }
        let running = try #require(try await harness.snapshot(row.id))
        #expect(running.currentAttemptID == attemptID)
        #expect(running.cellularStalled == false)
        #expect(await harness.transport.cancelledAttempts.contains(attemptID) == false)
    }

    // MARK: - Das Budget je Netz-Epoche

    @Test func theSecondSilenceInTheSameEpochIsNotRequeued() async throws {
        let fixture = try await requeuedProgressStallHarness()
        let harness = fixture.harness
        let task = fixture.task
        let row = fixture.row
        let secondAttempt = fixture.attemptID
        defer { harness.transport.finish(); task.cancel() }

        // **Der Neustart hat einen frischen Erste-Byte-Griff — S1 greift erneut.** Erst der
        // Ablauf endet diesmal in `budgetSpent`, nicht in einem zweiten Requeue.
        #expect(harness.deadlines.pendingCount == 1)
        await harness.deadlines.fire()

        let stillDownloading = try #require(try await harness.snapshot(row.id))
        #expect(stillDownloading.status == .downloading)
        #expect(stillDownloading.currentAttemptID == secondAttempt)
        #expect(await harness.transport.cancelledAttempts.contains(secondAttempt) == false)
    }

    @Test func aFreshEpochRestoresTheWatchBudget() async throws {
        let fixture = try await requeuedProgressStallHarness()
        let harness = fixture.harness
        let task = fixture.task
        let row = fixture.row
        let secondAttempt = fixture.attemptID
        defer { harness.transport.finish(); task.cancel() }

        await harness.deadlines.fire()
        // Budget dieser Epoche verbraucht: die Zeile bleibt `downloading` (siehe Test oben).
        let stillDownloading = try #require(try await harness.snapshot(row.id))
        #expect(stillDownloading.status == .downloading)

        // Eine frische Netz-Epoche stellt das Budget wieder her: Der übernächste Ablauf darf
        // wieder requeuen.
        await harness.transport.setReceivedByteCount(1_000, for: secondAttempt)
        await harness.coordinator.networkClassChanged(.unrestricted)
        await harness.coordinator.networkClassChanged(.expensive)
        #expect(harness.deadlines.pendingCount >= 1)

        await harness.deadlines.fire()

        await waitUntil("Zeile ist nach frischer Epoche wieder zurückgestellt") {
            (try? await harness.snapshot(row.id))?.status == .queued
        }
        let waiting = try #require(try await harness.snapshot(row.id))
        #expect(waiting.cellularStalled == false)
    }

    @Test func theRequeueLeavesTheHealingBudgetUntouched() async throws {
        // **Verhaltenstest, keine Interna:** Das Budget der Fortschritts-Frist
        // (`progressStallRequeues`) ist ein anderes als das Heil-Budget (`healingEpoch`). Ein
        // Requeue durch die Fortschritts-Frist darf das Heil-Budget weder zurücksetzen (kein
        // zweiter Heilversuch, keine zweite Anbieter-Kette) noch blockieren (der Neustart läuft
        // trotzdem).
        //
        // B-719 PR 1 heilt schon beim ersten Start im teuren Netz — einen rohen Vorlauf gibt es
        // dafür nicht mehr. Die Fähigkeit steht deshalb von Anfang an; der erste Versuch heilt
        // sofort, bekommt Fortschritt, verstummt danach und wird durch die Fortschritts-Frist
        // requeued. Weil diese Zeile ihren einen Heilversuch dieser Epoche (B-739) mit dem ersten
        // Versuch schon verbraucht hat, läuft der Neustart nach dem Requeue roh — genau daran
        // zeigt sich, dass das Heil-Budget unberührt blieb: kein zweiter Übersetzungsversuch, und
        // der Neustart bleibt trotzdem nicht liegen.
        let harness = try DownloadHarness()
        let task = Task { await harness.coordinator.run() }
        defer { harness.transport.finish(); task.cancel() }

        await harness.synthesizer.setNAT64Capable(true)
        await harness.redirects.setAnswers([
            DownloadRedirectProbe(statusCode: 302, location: "http://203.0.113.7:15001/f.mkv")
        ])
        await harness.synthesizer.setResult("64:ff9b::cb00:7107")

        let (row, attemptID1) = try await harness.startCellularDownload(on: .expensive)
        let started = try #require(try await harness.snapshot(row.id))
        #expect(started.cellularSynthesized == true)

        harness.transport.emit(
            .progressed(attemptID: attemptID1, byteCount: 1_000, expectedByteCount: nil)
        )
        await waitUntil("Erster Fortschritt ist verbucht") {
            (try? await harness.snapshot(row.id))?.byteCount == 1_000
        }

        // Der geheilte Versuch bleibt danach ohne weiteren Fortschritt stumm — genau der Fall, den
        // die Fortschritts-Frist beantwortet.
        await harness.deadlines.fire()
        await waitUntil("Der Neustart nach dem Requeue läuft") {
            guard let snapshot = try? await harness.snapshot(row.id) else { return false }
            return snapshot.status == .downloading && snapshot.currentAttemptID != attemptID1
        }

        let restarted = try #require(try await harness.snapshot(row.id))
        #expect(restarted.status == .downloading)
        #expect(restarted.cellularSynthesized == false)
        #expect(await harness.synthesizer.requestedLiterals.count == 1)
    }

    // MARK: - Räumung beim Epochenwechsel

    /// **Warum hier ausnahmsweise interner Zustand gelesen wird:** Die Räumung von
    /// `progressStallRequeues` beim Epochenwechsel ist **verhaltensäquivalent** zum unbereinigten
    /// Zustand — ein Eintrag mit einer alten `DownloadHealingGeneration` ist beim nächsten
    /// Vergleich (`progressStallRequeues[row.id] == healingEpoch.generation`) ohnehin inert, weil
    /// die aktuelle Generation nie wieder zurückspringt. Ein reiner Verhaltenstest sähe also in
    /// beiden Fällen — geräumt oder nicht geräumt — dasselbe Verhalten und könnte die Regression
    /// (unbegrenztes Wachstum der Tabelle über die Laufzeit der App) nicht unterscheiden. Deshalb
    /// liest dieser Test `progressStallRequeues` direkt; das ist erlaubt, weil `@testable import
    /// IPTVSync` importiert wird und das Feld `internal var` auf dem Aktor ist.
    ///
    /// **Warum ein Durchlauf genügt:** Die Beschränktheit der Tabelle folgt aus der Räumung an der
    /// einen Rotationsstelle (`rotateHealingEpoch()`) — nicht aus wiederholter Beobachtung über
    /// viele Zeilen oder Epochen. Ein Test mit hundert Zeilen und mehreren Rotationen würde dieselbe
    /// Codestelle nur mehrfach treffen und wäre teurer, ohne zusätzlich etwas zu beweisen.
    @Test func theRequeueBudgetIsClearedWhenTheEpochRotates() async throws {
        let fixture = try await armedProgressStallHarness()
        let harness = fixture.harness
        let task = fixture.task
        let row = fixture.row
        defer { harness.transport.finish(); task.cancel() }

        await harness.deadlines.fire()

        await waitUntil("Zeile kehrt sichtbar in die Warteschlange zurück") {
            (try? await harness.snapshot(row.id))?.status == .queued
        }
        #expect(await harness.coordinator.progressStallRequeues.count == 1)

        // Ein echter Klassenwechsel dreht die Netz-Epoche und muss die Tabelle räumen.
        await harness.coordinator.networkClassChanged(.unrestricted)

        #expect(await harness.coordinator.progressStallRequeues.isEmpty)
    }

    // MARK: - Die Konstante

    @Test func theProgressStallWatchMatchesTheFirstByteWindow() {
        #expect(DownloadPolicy.progressStallTimeout == 60)
        #expect(DownloadPolicy.progressStallTimeout < DownloadPolicy.transferResourceTimeout)
    }
}
