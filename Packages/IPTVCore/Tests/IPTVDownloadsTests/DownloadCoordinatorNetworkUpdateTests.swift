import Foundation
import IPTVModels
import Testing
@testable import IPTVSync
@testable import IPTVDownloads

@Suite struct DownloadCoordinatorNetworkUpdateTests {

    /// **B-681: Eine unveränderte Pfadmeldung darf keinen Warteschlangen-Durchlauf auslösen.**
    ///
    /// Der Prüfhebel ist, dass `harness.enqueue` direkt in die Registry schreibt und dabei bewusst
    /// KEINEN Durchlauf anstößt — anders als die Intents des Koordinators. Eine danach
    /// eintreffende Meldung ist damit der einzige mögliche Auslöser, und die Zeile verrät, ob er
    /// gefeuert hat.
    ///
    /// Beide Richtungen in einem Test, damit die negative Hälfte nicht bloß beweist, dass der
    /// Mechanismus überhaupt nicht reagiert: Erst bleibt die Zeile bei gleicher Klasse liegen,
    /// dann startet sie bei einer echten Änderung.
    @Test func anUnchangedPathMessageStartsNothingButARealChangeDoes() async throws {
        let harness = try DownloadHarness()
        let task = Task { await harness.coordinator.run() }
        defer { harness.transport.finish(); task.cancel() }

        // **Erst einen vollständigen Download durchlaufen lassen.** Das ist kein Beiwerk, sondern
        // die Synchronisation: `run()` beendet seinen Startabgleich nebenläufig und stößt DANN
        // selbst einen Durchlauf an. Ohne diesen festen Punkt gewönne dieser späte Anstoß das
        // Rennen gegen das Einreihen unten, und der Test wäre grün oder rot nach Tagesform.
        // Danach steht fest: Der Koordinator ist bereit, die Netzlage ist gesetzt, der einzige
        // Transferplatz ist wieder frei.
        let warmup = try await harness.enqueue(streamID: "warmup", allowsCellular: true)
        await harness.coordinator.networkClassChanged(.expensive)
        await waitUntil("der Aufwärm-Download startet") {
            !(await harness.transport.begunAttempts).isEmpty
        }
        let attempt = try #require(await harness.transport.begunAttempts.first)
        try harness.stage(attempt)
        harness.transport.emit(.fileStaged(attemptID: attempt, containerExtension: "mp4"))
        await waitUntil("der Aufwärm-Download ist fertig") {
            (try? await harness.snapshot(warmup.id)?.status) == .completed
        }

        // Direkt in die Registry: Das schreibt nur die Zeile und stößt bewusst KEINEN Durchlauf an
        // — anders als die Intents des Koordinators. Damit ist die Pfadmeldung unten der einzige
        // mögliche Auslöser.
        let row = try await harness.enqueue(streamID: "movie-1", allowsCellular: true)
        #expect(try await harness.snapshot(row.id)?.status == .queued)

        // Dieselbe Klasse noch einmal — der Fall, der bisher rund 50-mal pro Sitzung einen vollen
        // Durchlauf über den gesamten Bestand ausgelöst hat.
        await harness.coordinator.networkClassChanged(.expensive)
        for _ in 0..<500 { await Task.yield() }
        #expect(
            try await harness.snapshot(row.id)?.status == .queued,
            "Eine unveränderte Pfadmeldung hat einen Durchlauf ausgelöst."
        )

        // Gegenprobe: Eine echte Änderung stößt weiterhin an. Ohne diese Hälfte bewiese der Test
        // nur, dass in diesem Aufbau ohnehin nichts mehr startet.
        await harness.coordinator.networkClassChanged(.unrestricted)
        await waitUntil("die echte Änderung startet den wartenden Download") {
            (try? await harness.snapshot(row.id)?.status) == .downloading
        }
    }

    /// **B-681: Ein vorübergehend gescheiterter Durchlauf sorgt selbst
    /// für seinen nächsten Anlauf.**
    ///
    /// Zwei Ausstiege lassen die Zeile bewusst in der Warteschlange und beenden den Durchlauf —
    /// ein werfender Claim und eine unlesbare Quelle. Sie verließen sich auf „irgendeinen späteren
    /// Anlass", und den lieferte bis B-681 unfreiwillig jede unveränderte Pfadmeldung. Ohne Ersatz
    /// stünde die Zeile unbegrenzt still, auch nachdem die Störung längst vorbei ist.
    ///
    /// Nachgestellt über die Quelle: Der Provider antwortet erst mit einem Fehler, danach normal.
    @Test func aTransientFailureArmsItsOwnRetry() async throws {
        let harness = try DownloadHarness()
        let task = Task { await harness.coordinator.run() }
        defer { harness.transport.finish(); task.cancel() }

        let sourceID = UUID()
        let row = try await harness.enqueue(
            streamID: "movie-1", sourceID: sourceID, allowsCellular: true
        )
        await harness.sources.fail(sourceID)

        await harness.coordinator.networkClassChanged(.unrestricted)
        await waitUntil("der Durchlauf ist an der Quelle gescheitert") {
            harness.deadlines.armedCount > 0
        }
        #expect(try await harness.snapshot(row.id)?.status == .queued)
        #expect(harness.deadlines.lastArmedDuration == DownloadCoordinator.queueRetryDelay)

        // Die Störung ist vorbei; der Wecker läuft ab und holt den Durchlauf zurück — ganz ohne
        // Zutun von aussen, das ist der Punkt.
        await harness.sources.recover(sourceID)
        await harness.deadlines.fire()
        await waitUntil("der Wiederanlauf startet den wartenden Download") {
            (try? await harness.snapshot(row.id)?.status) == .downloading
        }
    }

    /// **B-681: Ein Durchlauf ohne Störung bestellt den Wecker ab.**
    ///
    /// Sonst feuert er trotzdem und macht genau den vollen Bestandsdurchlauf, den B-681 abstellen
    /// wollte — und bei mehreren Störungen hintereinander bliebe je einer übrig.
    @Test func aSuccessfulPassCancelsAPendingRetry() async throws {
        let harness = try DownloadHarness()
        let task = Task { await harness.coordinator.run() }
        defer { harness.transport.finish(); task.cancel() }

        let sourceID = UUID()
        let row = try await harness.enqueue(
            streamID: "movie-1", sourceID: sourceID, allowsCellular: true
        )
        await harness.sources.fail(sourceID)

        await harness.coordinator.networkClassChanged(.unrestricted)
        await waitUntil("der Wiederanlauf ist geschärft") {
            harness.deadlines.pendingCount == 1
        }

        // Ein anderer Anlass erledigt die Zeile, bevor der Wecker ablaufen könnte.
        await harness.sources.recover(sourceID)
        await harness.coordinator.schedulePass()
        await waitUntil("die Zeile läuft") {
            (try? await harness.snapshot(row.id)?.status) == .downloading
        }

        #expect(
            harness.deadlines.pendingCount == 0,
            "Der Wiederanlauf blieb scharf, obwohl der Durchlauf ohne Störung endete."
        )
    }

    /// **B-681: Ein überholter Durchlauf bestellt einen fremden Wecker
    /// nicht ab.**
    ///
    /// Zwei Durchläufe können sich verschränken, weil der Koordinator seinen Aktor an jedem `await`
    /// freigibt. Liest einer „der Platz ist belegt", gibt ab, und stellt der andere in dieser Lücke
    /// wegen einer echten Störung den Wecker, dann nähme die bedingungslose Abbestellung der Zeile
    /// den einzigen Anlass, der sie je zurückgeholt hätte — sie stünde endlos.
    ///
    /// **Was dieser Test belegt und was nicht:** Die Verschränkung selbst ist hier nicht
    /// deterministisch herstellbar — die Registry ist ein echter SwiftData-Aktor ohne Anhaltepunkt,
    /// und ein Wettlauf-Test wäre nach Tagesform grün. Geprüft wird deshalb die Regel an ihrer
    /// eigenen Grenze: der Ausgang eines Durchlaufs, dessen Stand vor dem Wecker gelesen wurde.
    @Test func aStalePassMustNotCancelARetryArmedAfterItStarted() async throws {
        let harness = try DownloadHarness()
        let task = Task { await harness.coordinator.run() }
        defer { harness.transport.finish(); task.cancel() }

        // Der Stand, den ein Durchlauf zu Beginn sieht — noch vor jeder Störung.
        let epochBeforeTheFailure = await harness.coordinator.queueRetryEpoch

        let sourceID = UUID()
        _ = try await harness.enqueue(
            streamID: "movie-1", sourceID: sourceID, allowsCellular: true
        )
        await harness.sources.fail(sourceID)
        await harness.coordinator.networkClassChanged(.unrestricted)
        await waitUntil("der Wiederanlauf ist geschärft") {
            harness.deadlines.pendingCount == 1
        }

        // Der Ausgang des überholten Durchlaufs: ohne Störung beendet, aber mit einem Ergebnis aus
        // der Zeit VOR dem Wecker.
        await harness.coordinator.cancelQueueRetry(observedAt: epochBeforeTheFailure)
        #expect(
            harness.deadlines.pendingCount == 1,
            "Ein überholter Durchlauf hat den Wecker einer echten Störung abbestellt."
        )

        // Gegenprobe: Ein Durchlauf auf aktuellem Stand darf weiterhin abbestellen — sonst bewiese
        // die Hälfte darüber nur, dass gar nichts mehr abbestellt wird.
        let currentEpoch = await harness.coordinator.queueRetryEpoch
        await harness.coordinator.cancelQueueRetry(observedAt: currentEpoch)
        #expect(harness.deadlines.pendingCount == 0)
    }

    /// **B-681: Eine zweite Störung erneuert den Anspruch, auch wenn sie
    /// auf den schon stehenden Wecker fällt.**
    ///
    /// Der Wecker wird bewusst zusammengelegt — sonst stapelten sich bei anhaltender Störung die
    /// Fristen. Die Begründung ist deswegen aber nicht dieselbe: Ein Durchlauf, der vor der zweiten
    /// Störung begonnen hat, darf ihren Wecker nicht abbestellen. Zählte die Epoche nur das
    /// Stellen, dürfte er genau das.
    @Test func aCoalescedSecondFailureRenewsTheRetryClaim() async throws {
        let harness = try DownloadHarness()
        let task = Task { await harness.coordinator.run() }
        defer { harness.transport.finish(); task.cancel() }

        let sourceID = UUID()
        _ = try await harness.enqueue(
            streamID: "movie-1", sourceID: sourceID, allowsCellular: true
        )
        await harness.sources.fail(sourceID)
        await harness.coordinator.networkClassChanged(.unrestricted)
        await waitUntil("die erste Störung hat den Wecker gestellt") {
            harness.deadlines.pendingCount == 1
        }
        let epochAfterTheFirstFailure = await harness.coordinator.queueRetryEpoch

        // Zweite Störung an derselben, weiterhin unlesbaren Quelle.
        await harness.coordinator.schedulePass()
        #expect(
            harness.deadlines.pendingCount == 1,
            "Die zweite Störung hat einen zweiten Wecker gestapelt statt ihn zusammenzulegen."
        )

        // Der Ausgang eines Durchlaufs, der VOR der zweiten Störung begonnen hat.
        await harness.coordinator.cancelQueueRetry(observedAt: epochAfterTheFirstFailure)
        #expect(
            harness.deadlines.pendingCount == 1,
            "Der Anspruch der zweiten Störung galt als derselbe wie der der ersten."
        )
    }

    @Test func aVisibleSubscriberReceivesCurrentAndLaterNetworkClasses() async throws {
        let harness = try DownloadHarness()
        await harness.coordinator.networkClassChanged(.unrestricted)

        let updates = await harness.coordinator.networkClassUpdates()
        var iterator = updates.makeAsyncIterator()
        #expect(await iterator.next() == .unrestricted)

        await harness.coordinator.networkClassChanged(.expensive)

        #expect(await iterator.next() == .expensive)
    }

    @Test func theSameCoordinatorRestartsAfterAPersistenceStopWithoutLosingLeasesOrNetworkSubscribers() async throws {
        let harness = try DownloadHarness()
        let firstRun = Task { await harness.coordinator.run() }
        defer { harness.transport.finish(); firstRun.cancel() }

        let row = try await harness.enqueue()
        await harness.coordinator.networkClassChanged(.unrestricted)
        await waitUntil("der erste Versuch wurde gestartet") {
            !(await harness.transport.begunAttempts).isEmpty
        }
        let attempt = try #require(await harness.transport.begunAttempts.first)
        try harness.stage(attempt)
        harness.transport.emit(.fileStaged(attemptID: attempt, containerExtension: "mp4"))
        await waitUntil("die Datei ist fertig") {
            (try? await harness.snapshot(row.id)?.status) == .completed
        }
        let lease = await harness.coordinator.acquirePlaybackLease(id: row.id)
        guard case .acquired = lease else {
            Issue.record("Die fertige Datei muss vor dem Pipeline-Stopp geleast werden können.")
            return
        }

        let updates = await harness.coordinator.networkClassUpdates()
        var iterator = updates.makeAsyncIterator()
        #expect(await iterator.next() == .unrestricted)

        await harness.coordinator.markTerminalEventUnprocessed()
        harness.transport.emit(.backgroundEventsFinished(pool: .wifiOnly))
        await firstRun.value

        harness.transport.rotateEventStream()
        let secondRun = Task { await harness.coordinator.run() }
        harness.transport.emit(.backgroundEventsFinished(pool: .wifiOnly))
        await waitUntil("der frische Strom wird verarbeitet") {
            await harness.transport.calls.contains(.acknowledge(.wifiOnly))
        }
        await harness.coordinator.networkClassChanged(.expensive)
        #expect(await iterator.next() == .expensive)
        #expect(await harness.coordinator.hasPlaybackLease(id: row.id))

        harness.transport.finish()
        await secondRun.value
    }
}
