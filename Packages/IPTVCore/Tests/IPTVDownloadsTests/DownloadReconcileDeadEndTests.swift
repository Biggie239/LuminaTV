import Foundation
import SwiftData
import Testing
import IPTVModels
@testable import IPTVSync
@testable import IPTVDownloads

/// **Was ein gescheiterter Startabgleich hinterlassen darf — und was nicht** (B-719).
///
/// Gemessen am Gerät (2026-08-15): Downloads blieben stumm in der Warteschlange stehen, in jeder
/// Netzlage, auch frisch eingereihte; nur ein Neustart der App half. Die Signatur passt zu genau
/// einer Stelle: `run()` gibt den Scheduler ausschließlich nach einem erfolgreichen `reconcile()`
/// frei. Scheitert der Abgleich, lief die Ereignisschleife bisher trotzdem weiter — der Lauf blieb
/// also am Leben, ohne je wieder etwas starten zu können, und der Dienst baute nichts Neues auf,
/// weil sein Pipeline-Merker besetzt blieb.
///
/// Die Zusicherung hier ist deshalb bewusst **die Beendigung des Laufs**, nicht ein Retry im
/// Koordinator: Ein Abgleich, der zur Hälfte Übergänge geschrieben hat, darf nicht neben dem
/// Ereigniskonsum noch einmal anlaufen (Doppel-Adoption, zweiter Systemauftrag). Wer den Lauf
/// beendet, übergibt an den bestehenden, bereits durchdachten Neuaufbau-Pfad des Dienstes.
struct DownloadReconcileDeadEndTests {

    /// Kleiner Merker für „der Lauf ist zurückgekehrt" — `Task` selbst gibt das nicht her.
    private actor RunCompletion {
        private var done = false
        func mark() { done = true }
        func isDone() -> Bool { done }
    }

    /// Ein Abgleich, der an einer Zeile scheitert, beendet den Lauf, statt ihn stumm weiterlaufen
    /// zu lassen.
    ///
    /// Die präparierte Zeile steht auf `finishing` und hat ihre Zwischenablage-Datei, aber keinen
    /// Zielpfad. Der Abgleich schickt sie damit in die Abschluss-Pipeline, die ohne Ziel nichts
    /// befördern kann und `false` meldet — dieselbe Wirkung wie ein Lese- oder Schreibfehler an
    /// der Registry, nur ohne Fehlerinjektion in ein konkretes Repository.
    @Test func gescheiterterAbgleichBeendetDenLaufStattStummWeiterzulaufen() async throws {
        let harness = try DownloadHarness()
        let attemptID = UUID()
        try harness.stage(attemptID)

        let context = ModelContext(harness.registry.modelContainer)
        let download = insertOfflineDownload(in: context, streamID: "s1")
        let attempt = DownloadAttempt(downloadID: download.id, status: .finishing)
        attempt.attemptID = attemptID
        // Genau das Loch: Abschluss angeordnet, Ziel unbekannt.
        attempt.relativeFilePath = nil
        attempt.download = download
        download.attempts.append(attempt)
        download.currentAttemptID = attemptID
        try context.save()

        #expect(await harness.coordinator.reconcile() == false)

        let completion = RunCompletion()
        let runTask = Task { [coordinator = harness.coordinator] in
            await coordinator.run()
            await completion.mark()
        }
        defer { runTask.cancel() }

        // Kein fester Schlaf: gepollt bis zur Frist, damit der Test auf einem langsamen Läufer
        // nicht falsch-negativ wird und auf einem schnellen nicht unnötig wartet.
        var returned = false
        for _ in 0..<200 where !returned {
            try? await Task.sleep(for: .milliseconds(10))
            returned = await completion.isDone()
        }

        #expect(
            returned,
            """
            Der Lauf hängt nach einem gescheiterten Abgleich in der Ereignisschleife. Damit bleibt \
            der Scheduler für den Rest des Prozesses gesperrt, ohne Meldung und ohne zweiten \
            Anlauf — genau die Sackgasse aus B-719.
            """
        )
        #expect(await harness.coordinator.schedulerIsReady == false)
    }

    /// Der Ausgang unterscheidet die beiden Fälle, an denen der Wiederanlauf hängt.
    ///
    /// **Warum das kein Detail ist**: Am Ausgang entscheidet der Dienst, ob er den
    /// Ereignisstrom erneuert. Meldet ein Lauf fälschlich „nichts gelesen", liest ein zweiter
    /// Konsument auf einem teilgelesenen Strom — genau das, was der Transport verbietet. Meldet er
    /// fälschlich „gelesen", geht ein gepuffertes Terminalereignis verloren und seine Zeile bleibt
    /// als „unterbrochen" auf einem Beweis sitzen, der nie mehr kommt.
    @Test func derAusgangUnterscheidetGelesenVonUngelesen() async throws {
        let harness = try DownloadHarness()
        let attemptID = UUID()
        try harness.stage(attemptID)

        let context = ModelContext(harness.registry.modelContainer)
        let download = insertOfflineDownload(in: context, streamID: "s1")
        let attempt = DownloadAttempt(downloadID: download.id, status: .finishing)
        attempt.attemptID = attemptID
        attempt.relativeFilePath = nil
        attempt.download = download
        download.attempts.append(attempt)
        download.currentAttemptID = attemptID
        try context.save()

        let outcomes = OutcomeRecorder()
        await harness.coordinator.run(onStopped: { outcome in
            Task { await outcomes.record(outcome) }
        })
        // Der Abgleich scheitert: Es wurde nichts gelesen, der Strom muss überleben.
        var recorded = await outcomes.all()
        for _ in 0..<100 where recorded.isEmpty {
            try? await Task.sleep(for: .milliseconds(10))
            recorded = await outcomes.all()
        }
        #expect(recorded == [.stoppedBeforeConsumingEvents])
    }

    /// Die Gegenprobe: Ein Lauf, der bis zum Ereigniskonsum kommt, meldet „gelesen" — und der
    /// Dienst erneuert den Strom dann wie bisher.
    @Test func einLaufMitKonsumMeldetGelesen() async throws {
        let harness = try DownloadHarness()
        let outcomes = OutcomeRecorder()
        let runTask = Task { [coordinator = harness.coordinator] in
            await coordinator.run(onStopped: { outcome in
                Task { await outcomes.record(outcome) }
            })
        }
        // Der Abgleich über den leeren Bestand gelingt; danach steht der Scheduler.
        var ready = false
        for _ in 0..<200 where !ready {
            try? await Task.sleep(for: .milliseconds(10))
            ready = await harness.coordinator.schedulerIsReady
        }
        #expect(ready, "Der Abgleich über einen leeren Bestand muss gelingen.")
        runTask.cancel()

        var recorded = await outcomes.all()
        for _ in 0..<200 where recorded.isEmpty {
            try? await Task.sleep(for: .milliseconds(10))
            recorded = await outcomes.all()
        }
        #expect(recorded == [.stoppedAfterConsumingEvents])
    }

    /// Sammelt die gemeldeten Ausgänge über die `@Sendable`-Grenze des Rückrufs.
    private actor OutcomeRecorder {
        private var outcomes: [DownloadRunOutcome] = []
        func record(_ outcome: DownloadRunOutcome) { outcomes.append(outcome) }
        func all() -> [DownloadRunOutcome] { outcomes }
    }
}
