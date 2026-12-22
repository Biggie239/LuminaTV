import Testing
import Foundation
import Synchronization
@testable import IPTVSync

/// B-600 PR 2 — das prozessweite Tor, das EPG-Importe je Quelle serialisiert.
///
/// Getestet wird das Tor **isoliert**, ohne Store und ohne Import: Sein Vertrag ist reine
/// Reihenfolge, und die lässt sich deterministisch prüfen. Bewusst ohne Zeitbezug — Wartezeiten
/// werden über Signale gesteuert, nicht über die Uhr.
@Suite struct SourceWriteGateTests {

    /// Das von außen auslösbare Signal liegt in `TestSupport.swift` — zwei Suiten brauchen es.
    private typealias Signal = TestSignal

    /// Sammelt Ereignisse in Reihenfolge — der eigentliche Prüfgegenstand.
    private actor Journal {
        private(set) var entries: [String] = []
        func record(_ entry: String) { entries.append(entry) }
    }

    /// Fängt den Aufräum-Hop des Tors ein, statt ihn einzuplanen.
    ///
    /// Das Rennen ist genau das Fenster „Abbruch-Handler gefeuert, Ausreihen noch nicht
    /// auf dem Aktor". Von außen ist die Reihenfolge zweier Aktor-Nachrichten nicht erzwingbar — also
    /// wird hier die eine nichtdeterministische Komponente ersetzt und sonst nichts. Synchron
    /// (`Mutex`), weil die Naht aus dem synchronen Abbruch-Handler heraus aufgerufen wird.
    private final class CapturedCleanup: Sendable {
        private let pending = Mutex<[@Sendable () async -> Void]>([])

        /// Als `CleanupScheduler` in den `init` des Tors zu geben.
        var scheduler: SourceWriteGate.CleanupScheduler {
            { work in self.pending.withLock { $0.append(work) } }
        }

        var count: Int { pending.withLock { $0.count } }

        /// Führt die zurückgehaltenen Aufräum-Hops jetzt aus — der „verspätete" Fall.
        func runAll() async {
            let work = pending.withLock { queued -> [@Sendable () async -> Void] in
                defer { queued = [] }
                return queued
            }
            for item in work { await item() }
        }
    }

    @Test func secondImportOfTheSameSourceWaitsForTheFirst() async throws {
        let gate = SourceWriteGate()
        let sourceID = UUID()
        let firstMayFinish = Signal()
        let firstHasStarted = Signal()
        let journal = Journal()

        let first = Task {
            try await SourceWriteGate.withExclusiveAccess(sourceID: sourceID, on: gate) {
                await journal.record("erster betritt")
                await firstHasStarted.open()
                await firstMayFinish.wait()
                await journal.record("erster verlässt")
            }
        }

        await firstHasStarted.wait()
        let second = Task {
            try await SourceWriteGate.withExclusiveAccess(sourceID: sourceID, on: gate) {
                await journal.record("zweiter betritt")
            }
        }

        // Der zweite MUSS warten — belegt über den Zustand des Tors, nicht über eine Wartezeit.
        await waitUntil("der zweite Import stellt sich in die Schlange") {
            await gate.state(sourceID: sourceID).waiting == 1
        }
        await journal.record("zweiter wartet")

        await firstMayFinish.open()
        try await first.value
        try await second.value

        #expect(await journal.entries == [
            "erster betritt", "zweiter wartet", "erster verlässt", "zweiter betritt"
        ])
    }

    /// Verschiedene Quellen dürfen sich NICHT gegenseitig blockieren — sonst würde ein langer Import
    /// der einen Quelle jeden anderen aufhalten.
    @Test func differentSourcesRunInParallel() async throws {
        let gate = SourceWriteGate()
        let firstSource = UUID()
        let secondSource = UUID()
        let firstMayFinish = Signal()
        let firstHasStarted = Signal()
        let secondHasFinished = Signal()

        let first = Task {
            try await SourceWriteGate.withExclusiveAccess(sourceID: firstSource, on: gate) {
                await firstHasStarted.open()
                await firstMayFinish.wait()
            }
        }
        await firstHasStarted.wait()

        let second = Task {
            try await SourceWriteGate.withExclusiveAccess(sourceID: secondSource, on: gate) {
                await secondHasFinished.open()
            }
        }

        // Läuft durch, obwohl die erste Quelle das Tor noch hält.
        await secondHasFinished.wait()
        try await second.value

        await firstMayFinish.open()
        try await first.value
    }

    /// Bricht ein **wartender** Aufrufer ab, darf seine Continuation nicht
    /// lecken und die Kette nicht zerreißen — der nächste Wartende muss den Platz trotzdem erben.
    @Test func cancellingAWaiterDoesNotBreakTheQueue() async throws {
        let gate = SourceWriteGate()
        let sourceID = UUID()
        let firstMayFinish = Signal()
        let firstHasStarted = Signal()
        let thirdHasEntered = Signal()

        let first = Task {
            try await SourceWriteGate.withExclusiveAccess(sourceID: sourceID, on: gate) {
                await firstHasStarted.open()
                await firstMayFinish.wait()
            }
        }
        await firstHasStarted.wait()

        let waiter = Task {
            try await SourceWriteGate.withExclusiveAccess(sourceID: sourceID, on: gate) { "nie erreicht" }
        }
        await waitUntil("der erste Wartende steht in der Schlange") {
            await gate.state(sourceID: sourceID).waiting >= 1
        }

        let third = Task {
            try await SourceWriteGate.withExclusiveAccess(sourceID: sourceID, on: gate) {
                await thirdHasEntered.open()
            }
        }
        await waitUntil("der zweite Wartende steht in der Schlange") {
            await gate.state(sourceID: sourceID).waiting >= 2
        }

        waiter.cancel()
        await #expect(throws: CancellationError.self) { try await waiter.value }
        // Der Abgebrochene ist aus der Schlange verschwunden, der Dritte steht noch.
        await waitUntil("der Abgebrochene ist aus der Schlange verschwunden") {
            await gate.state(sourceID: sourceID).waiting == 1
        }

        await firstMayFinish.open()
        try await first.value
        await thirdHasEntered.wait()
        try await third.value

        let state = await gate.state(sourceID: sourceID)
        #expect(state.isBusy == false, "das Tor ist am Ende frei")
        #expect(state.waiting == 0)
    }

    /// Ein Fehler im Arbeitsblock muss das Tor freigeben — sonst blockierte die Quelle für den Rest
    /// der Sitzung.
    @Test func failureInsideTheCriticalSectionReleasesTheGate() async throws {
        struct Boom: Error {}
        let gate = SourceWriteGate()
        let sourceID = UUID()

        await #expect(throws: Boom.self) {
            try await SourceWriteGate.withExclusiveAccess(sourceID: sourceID, on: gate) { throw Boom() }
        }

        let state = await gate.state(sourceID: sourceID)
        #expect(state.isBusy == false)
        // Und ein Folge-Import kommt durch.
        let value = try await SourceWriteGate.withExclusiveAccess(sourceID: sourceID, on: gate) { 42 }
        #expect(value == 42)
    }

    /// Bricht ein Wartender GENAU dann ab, wenn der Halter freigibt, wird er
    /// normal fortgesetzt — `withTaskCancellationHandler` prüft nach erfolgreichem Body nichts nach.
    /// Er darf trotzdem nicht arbeiten (der Schreibpfad hätte keinen Abbruchpunkt), und er muss den
    /// geerbten Platz weiterreichen statt ihn zu verschlucken.
    @Test func waiterCancelledInTheHandoffRaceDoesNotRunItsWork() async throws {
        let cleanup = CapturedCleanup()
        let gate = SourceWriteGate(scheduleCleanup: cleanup.scheduler)
        let sourceID = UUID()
        let firstMayFinish = Signal()
        let firstHasStarted = Signal()
        let thirdHasEntered = Signal()
        let journal = Journal()

        let first = Task {
            try await SourceWriteGate.withExclusiveAccess(sourceID: sourceID, on: gate) {
                await firstHasStarted.open()
                await firstMayFinish.wait()
            }
        }
        await firstHasStarted.wait()

        let waiter = Task {
            try await SourceWriteGate.withExclusiveAccess(sourceID: sourceID, on: gate) {
                await journal.record("abgebrochener Wartender hat importiert")
            }
        }
        await waitUntil("der erste Wartende steht in der Schlange") {
            await gate.state(sourceID: sourceID).waiting >= 1
        }

        let third = Task {
            try await SourceWriteGate.withExclusiveAccess(sourceID: sourceID, on: gate) {
                await thirdHasEntered.open()
            }
        }
        await waitUntil("der zweite Wartende steht in der Schlange") {
            await gate.state(sourceID: sourceID).waiting >= 2
        }

        // Abbrechen, ohne dass das Ausreihen greift — genau so steht das Rennfenster offen.
        waiter.cancel()
        await waitUntil("der Abbruch-Handler hat den Aufräum-Hop eingeplant") { cleanup.count == 1 }
        #expect(
            await gate.state(sourceID: sourceID).waiting == 2,
            "der Abgebrochene steht noch in der Schlange — sonst prüfte der Test das Rennen nicht"
        )

        // Jetzt gibt der Halter frei und vererbt den Platz an den Abgebrochenen.
        await firstMayFinish.open()
        try await first.value

        await #expect(throws: CancellationError.self) { try await waiter.value }
        #expect(await journal.entries.isEmpty, "ein abgebrochener Wartender darf nicht importieren")

        // Der Platz wurde weitergegeben, nicht verschluckt.
        await thirdHasEntered.wait()
        try await third.value
        let state = await gate.state(sourceID: sourceID)
        #expect(state.isBusy == false, "das Tor ist am Ende frei")
        #expect(state.waiting == 0)
    }

    /// Der verspätete Aufräum-Hop darf nach der Weitergabe nichts mehr anrichten. Ein doppeltes
    /// Resume ließe die `CheckedContinuation` abstürzen — die Harmlosigkeit ist hier also belegt,
    /// nicht behauptet.
    @Test func lateWaiterRemovalAfterHandoffIsHarmless() async throws {
        let cleanup = CapturedCleanup()
        let gate = SourceWriteGate(scheduleCleanup: cleanup.scheduler)
        let sourceID = UUID()
        let firstMayFinish = Signal()
        let firstHasStarted = Signal()

        let first = Task {
            try await SourceWriteGate.withExclusiveAccess(sourceID: sourceID, on: gate) {
                await firstHasStarted.open()
                await firstMayFinish.wait()
            }
        }
        await firstHasStarted.wait()

        let waiter = Task {
            try await SourceWriteGate.withExclusiveAccess(sourceID: sourceID, on: gate) { "nie erreicht" }
        }
        await waitUntil("der erste Wartende steht in der Schlange") {
            await gate.state(sourceID: sourceID).waiting >= 1
        }

        waiter.cancel()
        await waitUntil("der Abbruch-Handler hat den Aufräum-Hop eingeplant") { cleanup.count == 1 }
        await firstMayFinish.open()
        try await first.value
        await #expect(throws: CancellationError.self) { try await waiter.value }

        // Erst JETZT das nachgelagerte Ausreihen — nach Weitergabe und Freigabe.
        await cleanup.runAll()

        let state = await gate.state(sourceID: sourceID)
        #expect(state.isBusy == false, "der verspätete Aufräum-Hop ändert nichts")
        #expect(state.waiting == 0)
        // Und die Quelle bleibt benutzbar.
        let value = try await SourceWriteGate.withExclusiveAccess(sourceID: sourceID, on: gate) { 7 }
        #expect(value == 7)
    }
}
