import Foundation
import Testing
import IPTVModels
@testable import IPTVSync
@testable import IPTVDownloads

/// **Der Verhaltensvertrag vor dem Umbau auf ein einheitliches Versuchsmodell (B-699, PR 1).**
///
/// Diese Suite beschreibt, was die Nutzerin von den Downloads erwarten darf — und zwar so, dass
/// die Beschreibung den Umbau überlebt. Sie ist der Beweis dafür, dass B-699 die Architektur
/// ändert und nicht das Produkt.
///
/// ## Die Beweisregel
///
/// Ein Zusicherungstest ist nur dann ein Beweis, wenn er nach dem Umbau **unverändert** grün ist.
/// Deshalb gilt hier verbindlich:
///
/// - **Erlaubt** sind Aussagen über den Endzustand eines abgeklungenen Ablaufs, über die Belegung
///   des einen Transfer-Platzes, über die tatsächlich ausgelösten Transport- und Abbruchaufträge
///   und über real existierende oder real fehlende Dateien auf dem Datenträger.
/// - **Verboten** sind Aussagen über interne Zwischenzustände auf dem Weg dorthin, über die
///   Alias-Repräsentation, über `obligations` und über die Menge gehaltener Versuche als
///   Selbstzweck. Genau diese Aussagen brechen, sobald es zwei neue interne Zustände gibt.
/// - **Dateipfade werden aus dem Snapshot gelesen, nie im Test berechnet.** Ein Test, der den
///   Dateinamen selbst aus einer Versuchskennung zusammensetzt, hängt an einer Konvention, die
///   B-699 ausdrücklich zur alleinigen Hoheit der Registry erklärt.
/// - **Wer einen Neustart behauptet, öffnet den Store wirklich neu** (`DownloadHarness`
///   `persistentStore:` plus `coldStartOf:`). Ein weiterlebender SwiftData-Kontext zeigt auch eine
///   Änderung, die nie gespeichert wurde — und genau diese Vergesslichkeit soll der Vertrag fangen.
///
/// Die Ausgangslagen entstehen bewusst über `DownloadRegistry.apply` und `claimNextRunnable`.
/// Das ist die eine Schreibtür des Kerns und bleibt es über B-699 hinaus; sie ist damit die
/// stabilste verfügbare Schnittstelle, um einen Zustand herzustellen, ohne über den Weg dorthin
/// etwas zu behaupten.
///
/// Muss einer dieser Tests in PR 2 oder PR 3 angepasst werden, ist das ein Stoppgrund und kein
/// Anlass zum Nachbessern: Entweder wurde die Beweisregel bei der Formulierung verletzt, oder das
/// sichtbare Verhalten hat sich wirklich geändert.
///
/// Die Fälle stammen aus `DownloadRetainedAttemptTests` und `DownloadInterruptedEvidenceTests`.
/// Dort prüfen sie zusätzlich die **heutige** Repräsentation; das ist für den Ist-Zustand
/// wertvoll und stirbt mit ihr. Hier bleibt nur, was auch danach noch wahr sein muss.
@Suite struct DownloadBehaviourAssuranceTests {

    // MARK: - Gemeinsame Vorbereitung

    /// Die Bytezahl der Enddatei — **über den Pfad aus dem Snapshot**, nie über einen berechneten
    /// Namen. Wo dieser Pfad entsteht, ist Sache der Registry und nicht Gegenstand dieser Suite.
    func storedByteCount(
        of snapshot: DownloadSnapshot, in harness: DownloadHarness
    ) throws -> Int64 {
        let path = try #require(
            snapshot.relativeFilePath, "Ein fertiger Download muss seine Enddatei benennen."
        )
        return harness.fileStore.storedByteCount(relativeFilePath: path)
    }

    /// Eine Zeile mit einem bereits überholten Versuch — der Ausgangspunkt fast aller Fälle hier.
    func rowWithSupersededAttempt(
        _ attemptID: UUID, in registry: DownloadRegistry, streamID: String = "assurance"
    ) async throws -> DownloadSnapshot {
        let row = try await registry.enqueue(
            streamID: streamID, sourceID: UUID(), kind: .vod, displayTitle: "Film",
            containerExtension: "mp4"
        )
        try await registry.apply(.claimed(attemptID: attemptID), to: row.id)
        return try #require(try await registry.apply(
            .reconciledTaskMissing(attemptID: attemptID), to: row.id
        ).snapshot)
    }

    /// Beobachtet den einen Transfer-Platz ausschließlich über seine öffentliche Zuteilung:
    /// `true` bedeutet, dass eine wartende Zeile gerade ausdrücklich wegen des belegten Platzes
    /// nicht beansprucht wurde. Ein bloßer sichtbarer Zeilenstatus wäre dafür kein Beweis.
    func transferSlotIsOccupied(in registry: DownloadRegistry) async throws -> Bool {
        guard case let .idle(reason, _) = try await registry.claimNextRunnable(
            networkClass: .unrestricted
        ) else { return false }
        return reason == .slotOccupied
    }

    /// Legt eine Datei ab, die kein gültiger Film ist — der ungültige Kandidat.
    func stageInvalidPayload(_ attemptID: UUID, in harness: DownloadHarness) throws {
        let incoming = harness.root.appending(path: "invalid-\(UUID().uuidString)")
        try Data("<!doctype html><html>Fehler</html>".utf8).write(to: incoming)
        try harness.fileStore.stage(from: incoming, attemptID: attemptID)
    }

    /// Stellt Datei und Meldung so scharf, dass beide erst **hinter** der Abgleich-Grenze in den
    /// frischen Ereignisstrom fallen — der Fall „der Prozess starb, die Datei kam trotzdem an".
    func armLateStartupCompletion(
        attemptID: UUID, in harness: DownloadHarness
    ) async throws {
        let incoming = harness.root.appending(path: "late-\(UUID().uuidString)")
        try Data((0..<3_000).map { UInt8($0 % 251) }).write(to: incoming)
        let fileStore = harness.fileStore
        let transport = harness.transport
        await transport.setOnPrepared {
            try? fileStore.stage(from: incoming, attemptID: attemptID)
            transport.emit(.fileStaged(attemptID: attemptID, containerExtension: "mp4"))
        }
    }

    // MARK: - Späte Abschlüsse gewinnen

    @Test("Ein später Abschluss aus dem Startfenster gewinnt gegen seinen automatischen Ersatz")
    func lateCompletionFromPreparingWinsAfterRestart() async throws {
        let vorlauf = try DownloadHarness(persistentStore: true)
        let row = try await vorlauf.enqueue(streamID: "assurance-preparing")
        let attempt = UUID()
        try await vorlauf.registry.apply(.claimed(attemptID: attempt), to: row.id)

        let harness = try DownloadHarness(coldStartOf: vorlauf)
        await harness.coordinator.networkClassChanged(.unrestricted)
        try await armLateStartupCompletion(attemptID: attempt, in: harness)

        let runTask = Task { await harness.coordinator.run() }
        await waitUntil("der Abschluss wurde verarbeitet oder ein falscher Neustart begann") {
            let status = try? await harness.snapshot(row.id)?.status
            let begunAttempts = await harness.transport.begunAttempts
            return status == .completed || !begunAttempts.isEmpty
        }
        harness.transport.finish()
        await runTask.value

        let completed = try #require(try await harness.snapshot(row.id))
        #expect(completed.status == .completed)
        #expect(try storedByteCount(of: completed, in: harness) == 3_000)
        let begunAttempts = await harness.transport.begunAttempts
        let replacement = try #require(begunAttempts.first)
        #expect(begunAttempts == [replacement])
        #expect(replacement != attempt)
        #expect(await harness.transport.cancelledAttempts == [replacement])
    }

    @Test("Ein später Abschluss eines verdrängten Versuchs gewinnt gegen seinen Ersatz")
    func lateCompletionFromPreemptingWinsAfterRestart() async throws {
        let vorlauf = try DownloadHarness(persistentStore: true)
        let row = try await vorlauf.enqueue(streamID: "assurance-preempting")
        let attempt = UUID()
        try await vorlauf.registry.apply(.claimed(attemptID: attempt), to: row.id)
        try await vorlauf.registry.apply(
            .taskStarted(attemptID: attempt, expectedByteCount: nil), to: row.id
        )
        try await vorlauf.registry.apply(.preemptionRequested(attemptID: attempt), to: row.id)

        let harness = try DownloadHarness(coldStartOf: vorlauf)
        await harness.coordinator.networkClassChanged(.unrestricted)
        try await armLateStartupCompletion(attemptID: attempt, in: harness)

        let runTask = Task { await harness.coordinator.run() }
        await waitUntil("der Abschluss wurde verarbeitet oder ein falscher Neustart begann") {
            let status = try? await harness.snapshot(row.id)?.status
            let begunAttempts = await harness.transport.begunAttempts
            return status == .completed || !begunAttempts.isEmpty
        }
        harness.transport.finish()
        await runTask.value

        let completed = try #require(try await harness.snapshot(row.id))
        #expect(completed.status == .completed)
        #expect(try storedByteCount(of: completed, in: harness) == 3_000)
        let begunAttempts = await harness.transport.begunAttempts
        let replacement = try #require(begunAttempts.first)
        #expect(begunAttempts == [replacement])
        #expect(replacement != attempt)
        #expect(await harness.transport.cancelledAttempts == [replacement])
    }

    // MARK: - Ein ungültiger Kandidat zerstört keinen gültigen Rückfall

    @Test("Ein ungültiger aktueller Kandidat lässt die gültige Altdatei unangetastet")
    func anInvalidCurrentCandidateNeverDestroysAValidFallback() async throws {
        let harness = try DownloadHarness()
        let older = UUID()
        let row = try await rowWithSupersededAttempt(older, in: harness.registry)
        let current = try #require(
            try await harness.registry.claimNextRunnable(networkClass: .unrestricted)
                .claimedRow?.currentAttemptID
        )
        try harness.stage(older, byteCount: 2_800)
        try stageInvalidPayload(current, in: harness)

        await harness.coordinator.handleFileStaged(
            attemptID: current, containerExtension: "mp4"
        )

        #expect(await harness.coordinator.reconcile())
        let completed = try #require(try await harness.snapshot(row.id))
        #expect(completed.status == .completed)
        #expect(try storedByteCount(of: completed, in: harness) == 2_800)
    }

    @Test("Nach einem ungültigen Kandidaten probiert der Startabgleich den nächsten Versuch")
    func reconcileFallsThroughToTheNextValidFile() async throws {
        let harness = try DownloadHarness()
        let valid = UUID()
        let row = try await rowWithSupersededAttempt(valid, in: harness.registry)
        let invalid = try #require(
            try await harness.registry.claimNextRunnable(networkClass: .unrestricted)
                .claimedRow?.currentAttemptID
        )
        try stageInvalidPayload(invalid, in: harness)
        try harness.stage(valid, byteCount: 3_100)
        // Der ungültige Versuch ist der bereits gewählte aktuelle Kandidat. Damit muss der
        // Startabgleich ihn aus fachlichen Gründen zuerst prüfen — unabhängig davon, wie eine
        // spätere Architektur mehrere Rückfälle intern sortiert.
        try await harness.registry.apply(
            .fileStaged(attemptID: invalid, containerExtension: "mp4"), to: row.id
        )

        #expect(await harness.coordinator.reconcile())

        let completed = try #require(try await harness.snapshot(row.id))
        #expect(completed.status == .completed)
        #expect(try storedByteCount(of: completed, in: harness) == 3_100)
    }

    @Test("Eine Altdatei überlebt, während der aktuelle Kandidat noch geprüft wird")
    func anOlderCompletionSurvivesWhileTheCurrentCandidateIsChecked() async throws {
        let harness = try DownloadHarness()
        let older = UUID()
        let row = try await rowWithSupersededAttempt(older, in: harness.registry)
        let current = try #require(
            try await harness.registry.claimNextRunnable(networkClass: .unrestricted)
                .claimedRow?.currentAttemptID
        )
        try harness.stage(older, byteCount: 2_900)
        try stageInvalidPayload(current, in: harness)

        // Ausgangslage über die eine Schreibtür: Der aktuelle Kandidat ist gewählt, aber noch
        // nicht physisch entschieden. Welche internen Coordinator-Schritte daraus folgen, ist
        // ausdrücklich kein Teil des Vertrags.
        try await harness.registry.apply(
            .fileStaged(attemptID: current, containerExtension: "mp4"), to: row.id
        )

        // Die Meldung der Altdatei fällt genau in das Fenster, in dem der Kandidat geprüft wird.
        // Ob sie intern angenommen oder zurückgestellt wird, ist keine Zusage; entscheidend ist,
        // dass die gültige Datei nach dem fehlgeschlagenen Kandidaten gewinnt.
        await harness.coordinator.handleFileStaged(
            attemptID: older, containerExtension: "mp4"
        )
        #expect(await harness.coordinator.reconcile())

        let completed = try #require(try await harness.snapshot(row.id))
        #expect(completed.status == .completed)
        #expect(try storedByteCount(of: completed, in: harness) == 2_900)
    }

}
