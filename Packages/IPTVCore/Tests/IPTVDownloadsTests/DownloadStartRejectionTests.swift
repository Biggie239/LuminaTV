import Foundation
import Testing
import IPTVModels
@testable import IPTVSync
@testable import IPTVDownloads

/// Der abgelehnte Start (B-624).
///
/// Bricht die Nutzerin ab oder löscht sie, während die Adressauflösung läuft, ist ihre Absicht
/// gespeichert und der Abbruch beim Transport angefordert — **bevor** es überhaupt einen
/// Systemauftrag gibt. `begin` lehnt den Start danach ab, und genau dann kommt zu diesem Versuch
/// nie wieder ein Ereignis: Der Transport meldet nur, was wirklich existiert hat.
///
/// Der abgelehnte Start ist damit selbst der Beweis, dass niemand mehr etwas melden wird. Wer
/// darauf wartet, lässt die Zeile für immer in `cancelling` bzw. `removing` stehen — beide gelten
/// als belegt, also stünde der einzige Transfer-Platz still und mit ihm die ganze Warteschlange.
@Suite struct DownloadStartRejectionTests {

    @Test func aRemovalDuringResolutionCompletesAndFreesTheSlot() async throws {
        let harness = try DownloadHarness()
        let task = Task { await harness.coordinator.run() }
        defer { harness.transport.finish(); task.cancel() }

        let removed = try await harness.enqueue(streamID: "wird-geloescht")
        let waiting = try await harness.enqueue(streamID: "wartet-dahinter")
        let gate = TestSignal()
        await harness.resolver.setGate(gate)

        async let starting: Void = harness.coordinator.networkClassChanged(.unrestricted)
        await waitUntil("Die Zeile wartet mitten im Auflösen") {
            (try? await harness.snapshot(removed.id))?.status == .preparing
        }

        #expect(await harness.coordinator.remove(id: removed.id) == .done)
        await gate.open()
        _ = await starting

        await waitUntil("Die gelöschte Zeile ist verschwunden") {
            (try? await harness.snapshot(removed.id)) == nil
        }
        // Der eigentliche Beleg: Der Platz ist wieder frei, der Wartende kommt zum Zug. Ohne den
        // Vollzug bliebe er ewig in der Warteschlange.
        await waitUntil("Der wartende Download startet") {
            (try? await harness.snapshot(waiting.id))?.status == .downloading
        }
        #expect(try await harness.snapshot(waiting.id)?.status == .downloading)
    }

    @Test func aFailingSourceLookupKeepsTheDownloadWaitingInsteadOfFailingIt() async throws {
        // „Gibt es nicht" und „konnte nicht nachsehen" sind zwei Antworten. Wird die zweite als
        // die erste gelesen, scheitert ein Download dauerhaft an einer Quelle, die unverändert
        // existiert — und die Nutzerin müsste ihn von Hand erneut anstoßen.
        let harness = try DownloadHarness()
        let task = Task { await harness.coordinator.run() }
        defer { harness.transport.finish(); task.cancel() }

        let sourceID = UUID()
        let row = try await harness.enqueue(sourceID: sourceID)
        await harness.sources.fail(sourceID)

        await harness.coordinator.networkClassChanged(.unrestricted)
        // Ohne dieses Warten prüfte der Test einen Zustand, den der Scheduler noch gar nicht
        // angefasst hat — und wäre auch ohne den Fix grün.
        // **Zwei Bedingungen nacheinander, und beide sind nötig.** Auf den Nachschlage-Zähler
        // allein zu warten feuert mitten im Nachschlagen; auf „kein Versuch mehr" allein zu
        // warten ist ab der ersten Sekunde erfüllt, weil eine wartende Zeile nie einen trägt.
        // Beides für sich ergäbe einen Test, der auch ohne den Fix grün meldet.
        await waitUntil("Die Quelle wurde nachgeschlagen") {
            await harness.sources.lookupCount >= 1
        }
        await waitUntil("Die Vorbereitung ist abgeschlossen") {
            guard let snapshot = try? await harness.snapshot(row.id) else { return false }
            return snapshot.status != .preparing
        }

        let after = try #require(try await harness.snapshot(row.id))
        #expect(after.status == .queued)
        #expect(after.currentAttemptID != nil)
        #expect(after.failureReason == nil)
        // Kein Systemauftrag, und vor allem kein Rundlauf: Der Durchlauf endet nach der Rückgabe.
        #expect(await harness.transport.begunAttempts.isEmpty)
        try await harness.expectNoStalledOccupiedRows()
    }

    @Test func aNetworkChangeRacingARemovalDoesNotStrandTheRow() async throws {
        // Netzwechsel und Löschauftrag treffen sich während der
        // Auflösung. Die Zeile steht dann auf `removing`, und die Rückgabe in die Warteschlange
        // prallt dort ab — früher blieb sie belegt zurück, obwohl `begin` nie gerufen wurde und
        // es folglich nie einen Auftrag gab, der sie beenden könnte.
        let harness = try DownloadHarness()
        let task = Task { await harness.coordinator.run() }
        defer { harness.transport.finish(); task.cancel() }

        let removed = try await harness.enqueue(streamID: "wlan-only", allowsCellular: false)
        let gate = TestSignal()
        await harness.resolver.setGate(gate)

        async let starting: Void = harness.coordinator.networkClassChanged(.unrestricted)
        await waitUntil("Die Zeile wartet mitten im Auflösen") {
            (try? await harness.snapshot(removed.id))?.status == .preparing
        }

        #expect(await harness.coordinator.remove(id: removed.id) == .done)
        // Erst jetzt fällt die Netzfreigabe weg — der Rückweg in die Warteschlange wird
        // versucht, während die Zeile bereits gelöscht werden soll.
        await harness.coordinator.networkClassChanged(.expensive)
        await gate.open()
        _ = await starting

        await waitUntil("Die gelöschte Zeile ist verschwunden") {
            (try? await harness.snapshot(removed.id)) == nil
        }
        try await harness.expectNoStalledOccupiedRows()
    }

    @Test func aRemovalOfAFinishingRowCompletesImmediately() async throws {
        // `fileStaged` war das einzige Terminalereignis dieses Auftrags — es kommt kein zweites.
        // Wer hier auf eine Meldung wartet, wartet für immer.
        let harness = try DownloadHarness()
        let row = try await harness.enqueue()
        let attempt = UUID()
        try await harness.registry.apply(.claimed(attemptID: attempt), to: row.id)
        try await harness.registry.apply(
            .taskStarted(attemptID: attempt, expectedByteCount: nil), to: row.id
        )
        try await harness.registry.apply(
            .fileStaged(attemptID: attempt, containerExtension: "mp4"), to: row.id
        )
        #expect(try await harness.snapshot(row.id)?.status == .finishing)

        #expect(await harness.coordinator.remove(id: row.id) == .done)

        #expect(try await harness.snapshot(row.id) == nil)
        try await harness.expectNoStalledOccupiedRows()
    }

    @Test func aRemovalSurvivesAFailingResolutionAndStillFreesTheSlot() async throws {
        // Der frühere Ausgang derselben Klasse: Scheitert die Auflösung, gibt es ebenfalls keinen
        // Systemauftrag — und `(.removing, .transferFailed)` hält den Zustand bewusst fest, weil
        // die Löschabsicht jede Meldung überleben soll. Ohne eigenen Vollzug wartet sie auf ein
        // Ereignis, das nie kommt.
        let harness = try DownloadHarness()
        let task = Task { await harness.coordinator.run() }
        defer { harness.transport.finish(); task.cancel() }

        let removed = try await harness.enqueue(streamID: "wird-geloescht")
        let waiting = try await harness.enqueue(streamID: "wartet-dahinter")
        let gate = TestSignal()
        await harness.resolver.setGate(gate)
        await harness.resolver.setResult(.failure(.invalidSource))

        async let starting: Void = harness.coordinator.networkClassChanged(.unrestricted)
        await waitUntil("Die Zeile wartet mitten im Auflösen") {
            (try? await harness.snapshot(removed.id))?.status == .preparing
        }

        #expect(await harness.coordinator.remove(id: removed.id) == .done)
        await gate.open()
        _ = await starting

        await waitUntil("Die gelöschte Zeile ist verschwunden") {
            (try? await harness.snapshot(removed.id)) == nil
        }
        await waitUntil("Der Wartende hat denselben Resolverfehler sichtbar erhalten") {
            (try? await harness.snapshot(waiting.id))?.status == .failed
        }
        await harness.resolver.setResult(.success(URL(string: "https://host.invalid/f.mp4")!))
        #expect(await harness.coordinator.retry(id: waiting.id) == .done)
        await waitUntil("Der wartende Download kommt zum Zug") {
            (try? await harness.snapshot(waiting.id))?.status == .downloading
        }
        #expect(try await harness.snapshot(removed.id) == nil)
    }

    @Test func aCancelDuringResolutionFreesTheSlotForTheNextDownload() async throws {
        // Der Geschwisterfall. `DownloadCoordinatorSchedulingTests` prüft, dass die Zeile selbst
        // in `cancelled` landet; hier geht es um die Folge für alle anderen.
        let harness = try DownloadHarness()
        let task = Task { await harness.coordinator.run() }
        defer { harness.transport.finish(); task.cancel() }

        let cancelled = try await harness.enqueue(streamID: "wird-abgebrochen")
        let waiting = try await harness.enqueue(streamID: "wartet-dahinter")
        let gate = TestSignal()
        await harness.resolver.setGate(gate)

        async let starting: Void = harness.coordinator.networkClassChanged(.unrestricted)
        await waitUntil("Die Zeile wartet mitten im Auflösen") {
            (try? await harness.snapshot(cancelled.id))?.status == .preparing
        }

        #expect(await harness.coordinator.cancel(id: cancelled.id) == .done)
        await gate.open()
        _ = await starting

        await waitUntil("Der wartende Download startet") {
            (try? await harness.snapshot(waiting.id))?.status == .downloading
        }
        let settled = try #require(try await harness.snapshot(cancelled.id))
        #expect(settled.status == .cancelled)
        #expect(settled.currentAttemptID != nil)
    }
}
