import Foundation
import Testing
import IPTVModels
@testable import IPTVSync
@testable import IPTVDownloads

/// **Zweiter Teil des Verhaltensvertrags aus B-699 PR 1** — Transfer-Platz, terminale Barrieren,
/// verspätete Meldungen, Mobilfunkmarken und Dateien.
///
/// Eigener Dateischnitt, damit beide Teile unter der Längengrenze bleiben. Die Beweisregel steht
/// vollständig in `DownloadBehaviourAssuranceTests.swift` und gilt hier unverändert: nur
/// Endzustände, Slot-Belegung, ausgelöste Aufträge und reale Dateien; Dateipfade aus dem Snapshot,
/// nie im Test berechnet.
extension DownloadBehaviourAssuranceTests {

    // MARK: - Der eine Transfer-Platz

    @Test("Ein noch nicht terminal gemeldeter Altversuch hält den einzigen Transfer-Platz")
    func anUnsettledOlderAttemptKeepsTheOnlyTransferSlot() async throws {
        let registry = DownloadRegistry(modelContainer: try makeDownloadContainer())
        let winner = UUID()
        let busy = try await rowWithSupersededAttempt(winner, in: registry, streamID: "busy")
        let stale = try #require(
            try await registry.claimNextRunnable(networkClass: .unrestricted)
                .claimedRow?.currentAttemptID
        )
        try await registry.apply(.reconciledTaskMissing(attemptID: stale), to: busy.id)
        let holding = try #require(
            try await registry.claimNextRunnable(networkClass: .unrestricted)
                .claimedRow?.currentAttemptID
        )

        // Der erste Versuch gewinnt. Sein aktueller Konkurrent ist im System noch nicht terminal
        // gemeldet und wird dadurch zur Barriere; eine noch ältere verspätete Meldung darf diese
        // fremde Barriere nicht versehentlich mit freigeben.
        try await registry.apply(
            .fileStaged(attemptID: winner, containerExtension: "mp4"), to: busy.id
        )
        try await registry.apply(.stored(attemptID: winner, byteCount: 3_000), to: busy.id)

        let waiting = try await registry.enqueue(
            streamID: "waiting", sourceID: UUID(), kind: .vod, displayTitle: "Zweiter Film",
            containerExtension: "mp4"
        )

        guard case let .idle(reason, _) = try await registry.claimNextRunnable(
            networkClass: .unrestricted
        ) else {
            Issue.record("Solange ein Altversuch offen ist, darf nichts Neues starten.")
            return
        }
        #expect(reason == .slotOccupied)

        try await registry.apply(.taskCancelled(attemptID: stale), to: busy.id)
        try #require(
            try await transferSlotIsOccupied(in: registry),
            "Eine fremde verspätete Meldung darf die eigentliche Barriere nicht freigeben."
        )
        try await registry.apply(.taskCancelled(attemptID: holding), to: busy.id)

        let freed = try #require(
            try await registry.claimNextRunnable(networkClass: .unrestricted).claimedRow
        )
        #expect(freed.id == waiting.id)
    }

    // MARK: - Terminale Barrieren der Nutzerabsichten

    @Test("Ein Abbruch wartet auf seine Systemmeldung — auch über einen Neustart hinweg")
    func cancelHonoursItsTerminalBarrierAcrossARestart() async throws {
        let harness = try DownloadHarness(persistentStore: true)
        let row = try await harness.enqueue(streamID: "assurance-cancel")
        let attempt = UUID()
        try await harness.registry.apply(.claimed(attemptID: attempt), to: row.id)
        try await harness.registry.apply(
            .taskStarted(attemptID: attempt, expectedByteCount: nil), to: row.id
        )
        let waiting = try await harness.enqueue(streamID: "assurance-cancel-waiting")
        await harness.transport.setAlive([.wifiOnly: [attempt]])
        await harness.transport.setEmitsCancellationEvent(false)

        #expect(await harness.coordinator.cancel(id: row.id) == .done)
        #expect(await harness.transport.cancelledAttempts == [attempt])
        // Der Auftrag lebt noch: Solange das System seinen Abbruch nicht gemeldet hat, ist der
        // Download nicht abgeschlossen und der Platz gehört weiterhin ihm.
        #expect(try await harness.snapshot(row.id)?.status == .cancelling)
        try #require(
            try await transferSlotIsOccupied(in: harness.registry),
            "Der angeforderte Abbruch darf den Transfer-Platz noch nicht freigeben."
        )

        let zweiterLauf = try DownloadHarness(coldStartOf: harness)
        await zweiterLauf.transport.setAlive([.wifiOnly: [attempt]])
        await zweiterLauf.transport.setEmitsCancellationEvent(false)
        #expect(await zweiterLauf.coordinator.reconcile())
        #expect(await zweiterLauf.transport.cancelledAttempts == [attempt])
        #expect(try await zweiterLauf.snapshot(row.id)?.status == .cancelling)
        try #require(
            try await transferSlotIsOccupied(in: zweiterLauf.registry),
            "Die Abbruchbarriere muss den Transfer-Platz auch nach dem Kaltstart halten."
        )

        // Erst jetzt meldet das System seinen Abbruch — auf demselben Weg wie im Betrieb.
        await zweiterLauf.coordinator.handleTaskCancelled(attemptID: attempt)
        #expect(try await zweiterLauf.snapshot(row.id)?.status == .cancelled)
        let claimed = try #require(
            try await zweiterLauf.registry.claimNextRunnable(networkClass: .unrestricted)
                .claimedRow
        )
        #expect(claimed.id == waiting.id)
    }

    @Test("Ein Entfernen wartet auf seine Systemmeldung — auch über einen Neustart hinweg")
    func removeHonoursItsTerminalBarrierAcrossARestart() async throws {
        let harness = try DownloadHarness(persistentStore: true)
        let row = try await harness.enqueue(streamID: "assurance-remove")
        let attempt = UUID()
        try await harness.registry.apply(.claimed(attemptID: attempt), to: row.id)
        try await harness.registry.apply(
            .taskStarted(attemptID: attempt, expectedByteCount: nil), to: row.id
        )
        try harness.stage(attempt, byteCount: 1_500)
        let waiting = try await harness.enqueue(streamID: "assurance-remove-waiting")
        await harness.transport.setAlive([.wifiOnly: [attempt]])
        await harness.transport.setEmitsCancellationEvent(false)

        #expect(await harness.coordinator.remove(id: row.id) == .done)
        #expect(await harness.transport.cancelledAttempts == [attempt])
        #expect(try await harness.snapshot(row.id) != nil)
        try #require(
            try await transferSlotIsOccupied(in: harness.registry),
            "Die Löschabsicht darf den Transfer-Platz vor der Terminalmeldung nicht freigeben."
        )

        let zweiterLauf = try DownloadHarness(coldStartOf: harness)
        await zweiterLauf.transport.setAlive([.wifiOnly: [attempt]])
        await zweiterLauf.transport.setEmitsCancellationEvent(false)
        #expect(await zweiterLauf.coordinator.reconcile())
        #expect(await zweiterLauf.transport.cancelledAttempts == [attempt])
        #expect(try await zweiterLauf.snapshot(row.id) != nil)
        try #require(
            try await transferSlotIsOccupied(in: zweiterLauf.registry),
            "Die Löschbarriere muss den Transfer-Platz auch nach dem Kaltstart halten."
        )

        await zweiterLauf.coordinator.handleTaskCancelled(attemptID: attempt)
        #expect(try await zweiterLauf.snapshot(row.id) == nil)
        #expect(zweiterLauf.fileStore.stagedFileExists(attemptID: attempt) == false)
        let claimed = try #require(
            try await zweiterLauf.registry.claimNextRunnable(networkClass: .unrestricted)
                .claimedRow
        )
        #expect(claimed.id == waiting.id)
    }

    // MARK: - Verspätete Meldungen treffen nur ihren eigenen Versuch

    @Test("Eine verspätete Terminalmeldung trifft weder den neuen Versuch noch fremde Dateien")
    func aLateTerminalEventTouchesNeitherANewAttemptNorAForeignFile() async throws {
        let harness = try DownloadHarness()
        let older = UUID()
        let row = try await rowWithSupersededAttempt(older, in: harness.registry)
        let fremd = UUID()
        let other = try await rowWithSupersededAttempt(
            fremd, in: harness.registry, streamID: "fremd"
        )
        let current = UUID()
        try await harness.registry.apply(.claimed(attemptID: current), to: row.id)

        try harness.stage(older, byteCount: 1_100)
        try harness.stage(current, byteCount: 2_200)
        try harness.stage(fremd, byteCount: 900)

        // Die alte Meldung läuft durch dieselbe Terminalgrenze wie im Betrieb. Danach müssen
        // sowohl der aktuelle Versuch als auch die fremde Zeile noch wirklich abschließen können;
        // unveränderte Kennungen allein wären kein Beweis für ihre Unversehrtheit.
        await harness.coordinator.handleTransferFailed(
            attemptID: older, reason: .timedOut
        )
        #expect(harness.fileStore.stagedFileExists(attemptID: older) == false)

        await harness.coordinator.handleFileStaged(
            attemptID: current, containerExtension: "mp4"
        )
        let completed = try #require(try await harness.snapshot(row.id))
        #expect(completed.status == .completed)
        #expect(try storedByteCount(of: completed, in: harness) == 2_200)

        await harness.coordinator.handleFileStaged(
            attemptID: fremd, containerExtension: "mp4"
        )
        let otherCompleted = try #require(try await harness.snapshot(other.id))
        #expect(otherCompleted.status == .completed)
        #expect(try storedByteCount(of: otherCompleted, in: harness) == 900)
    }

    // MARK: - Die Mobilfunkmarken gehören ihrem Versuch

    @Test("Freigabe bleibt, Zurückstellung und Adressform gehören dem Versuch, der sie verdient hat")
    func theCellularMarksBelongToTheAttemptThatEarnedThem() async throws {
        let harness = try DownloadHarness()
        let runTask = Task { await harness.coordinator.run() }
        defer { harness.transport.finish(); runTask.cancel() }

        // B-719 PR 1: Der Heilweg greift schon am ERSTEN Start — kein roher Vorlauf mehr nötig.
        await harness.synthesizer.setNAT64Capable(true)
        await harness.redirects.setAnswers([
            DownloadRedirectProbe(
                statusCode: 302, location: "http://203.0.113.7:15001/assurance.mkv"
            )
        ])
        await harness.synthesizer.setResult("64:ff9b::cb00:7107")

        let row = try await harness.enqueue(
            streamID: "assurance-cellular", allowsCellular: true
        )
        await harness.coordinator.networkClassChanged(.expensive)
        await waitUntil("der Heilversuch nutzt die synthetisierte Adresse") {
            (try? await harness.snapshot(row.id))?.cellularSynthesized == true
        }
        let synthesizedAttempt = try #require(
            try await harness.snapshot(row.id)?.currentAttemptID
        )

        // Derselbe Netzfehler wird nur wegen der nachweislich verwendeten synthetisierten Adresse
        // zur sichtbaren Zurückstellung. Würde die Startmarke ignoriert, endete die Zeile hier im
        // Fehler und diese Zusicherung würde rot.
        //
        // **Unverändert seit B-719 PR 1** (ADR 0004, nicht Teil dieses Umbaus): Ein tatsächlich
        // synthetisiert übertragender Versuch, der auf der Leitung scheitert, wartet sofort sichtbar
        // auf WLAN — unabhängig davon, ob im teuren Netz zuerst geheilt oder zuerst roh versucht
        // wird. Der Heilweg hat hier bereits eine echte Adresse geliefert und einen echten
        // Transferversuch verdient; ihr Scheitern auf der Leitung ist dieselbe Auskunft wie vor
        // diesem PR. Symmetrisch zum stillen Fall bleibt nur der ANDERE: Scheitert stattdessen der
        // Heilversuch selbst (keine Adresse), fällt die Zeile im selben Zug auf roh zurück — dessen
        // eigenes Scheitern (still per Frist oder laut auf der Leitung) ist dann der erste Fehlschlag,
        // der wirklich beide Wege verbraucht (siehe `afterSpentHealing` in `stallsInsteadOfFailing`).
        harness.transport.emit(
            .transferFailed(attemptID: synthesizedAttempt, reason: .timedOut)
        )
        await waitUntil("die Zeile stellt sofort zurück") {
            (try? await harness.snapshot(row.id))?.cellularStalled == true
        }
        harness.transport.finish()
        await runTask.value

        let stalled = try #require(try await harness.snapshot(row.id))
        // Die dauerhafte Freigabe der Nutzerin überlebt; die Adressform des toten Versuchs nicht.
        #expect(stalled.allowsCellular)
        #expect(stalled.cellularStalled)
        #expect(stalled.cellularSynthesized == false)

        // Die Zurückstellung wirkt genau dort, wo sie verdient wurde: im teuren Netz.
        guard case let .idle(reason, _) = try await harness.registry.claimNextRunnable(
            networkClass: .expensive
        ) else {
            Issue.record("Eine zurückgestellte Zeile darf im teuren Netz nicht erneut starten.")
            return
        }
        #expect(reason == .noneRunnable)

        let fresh = try #require(
            try await harness.registry.claimNextRunnable(networkClass: .unrestricted).claimedRow
        )
        // Der frische Versuch erbt keine der beiden Marken — nur die Freigabe.
        #expect(fresh.allowsCellular)
        #expect(fresh.cellularStalled == false)
        #expect(fresh.cellularSynthesized == false)

        // Gegenprobe: Ein roher Versuch mit demselben Fehler darf nicht pauschal zurückgestellt
        // werden. Sonst bewiese der positive Fall nicht, dass gerade die Adressform ursächlich war.
        try await expectRawCellularTimeoutToFailInsteadOfStalling()
    }

    private func expectRawCellularTimeoutToFailInsteadOfStalling() async throws {
        let rawHarness = try DownloadHarness()
        let rawRow = try await rawHarness.enqueue(
            streamID: "assurance-cellular-raw", allowsCellular: true
        )
        let rawAttempt = UUID()
        try await rawHarness.registry.apply(.claimed(attemptID: rawAttempt), to: rawRow.id)
        try await rawHarness.registry.apply(
            .taskStarted(attemptID: rawAttempt, expectedByteCount: nil), to: rawRow.id
        )
        await rawHarness.coordinator.handleTransferFailed(
            attemptID: rawAttempt, reason: .timedOut
        )
        let rawFailure = try #require(try await rawHarness.snapshot(rawRow.id))
        #expect(rawFailure.status == .failed)
        #expect(rawFailure.cellularStalled == false)
    }

    // MARK: - Dateien: gültige bleiben, echte Waisen gehen

    @Test("Die gültige Enddatei überlebt den Neustart, echte Waisen verschwinden physisch")
    func aValidStoredFileSurvivesWhileTrueOrphansAreRemoved() async throws {
        let harness = try DownloadHarness(persistentStore: true)
        let row = try await harness.enqueue(streamID: "assurance-files")
        let attempt = UUID()
        try await harness.registry.apply(.claimed(attemptID: attempt), to: row.id)
        try await harness.registry.apply(
            .taskStarted(attemptID: attempt, expectedByteCount: nil), to: row.id
        )
        try harness.stage(attempt, byteCount: 3_400)
        await harness.coordinator.handleFileStaged(
            attemptID: attempt, containerExtension: "mp4"
        )
        let completed = try #require(try await harness.snapshot(row.id))
        #expect(completed.status == .completed)
        let storedPath = try #require(completed.relativeFilePath)

        // Zwei echte Waisen: eine Zwischenablage und eine Enddatei, zu denen es keine Zeile gibt.
        let orphanStaged = UUID()
        try harness.stage(orphanStaged, byteCount: 700)
        #expect(harness.fileStore.stagedFileExists(attemptID: orphanStaged))

        // **Die verwaiste Enddatei entsteht auf dem Weg, auf dem echte Waisen entstehen**: Ein
        // zweiter Download läuft regulär fertig, seine Zeile verschwindet, und die Dateiaufträge
        // aus derselben Transaktion werden nicht mehr ausgeführt — genau das Absturzfenster
        // zwischen dem Löschen der Zeile und dem Löschen der Datei. Der Test lernt dabei keine
        // Namenskonvention: Er liest den Pfad aus dem Snapshot und ignoriert den Rückgabewert.
        let doomed = try await harness.enqueue(streamID: "assurance-orphan")
        let doomedAttempt = UUID()
        try await harness.registry.apply(.claimed(attemptID: doomedAttempt), to: doomed.id)
        try await harness.registry.apply(
            .taskStarted(attemptID: doomedAttempt, expectedByteCount: nil), to: doomed.id
        )
        try harness.stage(doomedAttempt, byteCount: 800)
        await harness.coordinator.handleFileStaged(
            attemptID: doomedAttempt, containerExtension: "mp4"
        )
        let orphanStoredPath = try #require(
            try await harness.snapshot(doomed.id)?.relativeFilePath
        )
        _ = try await harness.registry.remove(id: doomed.id)
        #expect(try await harness.snapshot(doomed.id) == nil)
        #expect(harness.fileStore.storedFileExists(relativeFilePath: orphanStoredPath))

        let zweiterLauf = try DownloadHarness(coldStartOf: harness)
        #expect(await zweiterLauf.coordinator.reconcile())

        let persisted = try #require(try await zweiterLauf.snapshot(row.id))
        #expect(persisted.status == .completed)
        #expect(persisted.relativeFilePath == storedPath)
        #expect(try storedByteCount(of: persisted, in: zweiterLauf) == 3_400)
        #expect(zweiterLauf.fileStore.stagedFileExists(attemptID: orphanStaged) == false)
        #expect(
            zweiterLauf.fileStore.storedFileExists(relativeFilePath: orphanStoredPath) == false
        )
    }
}
